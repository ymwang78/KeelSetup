#pragma once

#include <windows.h>
#include <process.h>
#include <atomic>
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

// One archive of a FilePathUnzip call: an INSTALLSOFT resource and the directory it extracts to.
struct InstallXpress_UnzipJob
{
    UINT resourceID = 0;
    std::wstring unzipDir;
    std::vector<std::wstring> skipPrefixes;
};

namespace installxpress {

// Single canonical payload for async abort completion (eliminates cross-type delete UB).
struct AbortResult {
    std::string stage;
    bool markFailed = false;
};

// Waits on one handle; tests substitute a function that fails.
using HandleWaitFn = std::function<DWORD(HANDLE)>;

inline DWORD WaitHandleInfinite(HANDLE handle) {
    return ::WaitForSingleObject(handle, INFINITE);
}

// Waits for every handle in `handles` regardless of count (Windows WaitForMultipleObjects
// silently fails when count > MAXIMUM_WAIT_OBJECTS == 64). Returns false when any wait did not
// end with the handle signaled; it still waits on all the others.
inline bool WaitAllHandles(const std::vector<HANDLE>& handles, const HandleWaitFn& wait = WaitHandleInfinite) {
    bool allOk = true;
    for (HANDLE h : handles) {
        if (h == NULL || h == INVALID_HANDLE_VALUE) {
            continue;
        }
        DWORD waitRes = wait ? wait(h) : WaitHandleInfinite(h);
        if (waitRes != WAIT_OBJECT_0) {
            allOk = false;
        }
    }
    return allOk;
}

// The state one RunParallelWorkers call shares with its worker threads: the failure flag, the
// count of workers that have not finished yet, the event set when that count reaches zero and the
// semaphore that limits how many run at once. The coordinator and every worker each hold it
// through std::shared_ptr, so it and its handles live until the last of them lets go, however the
// coordinator's waits turn out.
class ParallelWorkerGroup {
public:
    explicit ParallelWorkerGroup(LONG maxParallel)
        : m_slots(maxParallel > 0 ? ::CreateSemaphoreW(NULL, maxParallel, maxParallel, NULL) : NULL)
        , m_allDone(::CreateEventW(NULL, TRUE, FALSE, NULL)) {}

    ~ParallelWorkerGroup() {
        if (m_slots != NULL) ::CloseHandle(m_slots);
        if (m_allDone != NULL) ::CloseHandle(m_allDone);
    }

    ParallelWorkerGroup(const ParallelWorkerGroup&) = delete;
    ParallelWorkerGroup& operator=(const ParallelWorkerGroup&) = delete;

    // Counts a worker before its thread is created; WorkerExited() takes it off again, also when
    // the thread cannot be created.
    void AddWorker() { m_remaining.fetch_add(1); }

    // The last thing a worker does with the group.
    void WorkerExited() { Release(); }

    // Called once every worker has been counted. The count starts at one for the coordinator, so
    // it cannot reach zero, and the event cannot be set, while workers are still being added.
    void Seal() { Release(); }

    // Waits for a slot. Without a semaphore (CreateSemaphore failed) all workers run at once; a
    // slot that could not be taken (false) is not given back.
    bool AcquireSlot() { return m_slots != NULL && ::WaitForSingleObject(m_slots, INFINITE) == WAIT_OBJECT_0; }
    void ReleaseSlot() { ::ReleaseSemaphore(m_slots, 1, NULL); }

    void MarkFailed() { m_anyFailed.store(true); }
    bool AnyFailed() const { return m_anyFailed.load(); }
    LONG Remaining() const { return m_remaining.load(); }

    // Returns once every counted worker has called WorkerExited() (call after Seal()). It waits on
    // the event and then confirms the count is zero, polling while it is not, so a failed wait (or
    // no event) can delay it but never make it return while a worker still runs.
    void WaitAllExited(const HandleWaitFn& wait) {
        if (m_allDone != NULL) {
            if (wait) wait(m_allDone);
            else WaitHandleInfinite(m_allDone);
        }
        while (m_remaining.load() > 0) {
            ::Sleep(10);
        }
    }

private:
    void Release() {
        if (m_remaining.fetch_sub(1) == 1 && m_allDone != NULL) {
            ::SetEvent(m_allDone);
        }
    }

    std::atomic<LONG> m_remaining{1};
    std::atomic<bool> m_anyFailed{false};
    HANDLE m_slots;
    HANDLE m_allDone;
};

using ParallelWorkFn = std::function<bool(size_t index)>;

struct ParallelWorkerStart {
    std::shared_ptr<ParallelWorkerGroup> group;
    std::shared_ptr<const ParallelWorkFn> work;
    size_t index = 0;
};

inline unsigned __stdcall ParallelWorkerThread(void* param) {
    std::unique_ptr<ParallelWorkerStart> start(static_cast<ParallelWorkerStart*>(param));
    std::shared_ptr<ParallelWorkerGroup> group = start->group;
    const bool slot = group->AcquireSlot();
    bool ok = false;
    try {
        ok = (*start->work)(start->index);
    } catch (...) {
        ok = false;
    }
    if (slot) group->ReleaseSlot();
    if (!ok) group->MarkFailed();
    // Drop the work function, and whatever it captured, before the coordinator may return.
    start.reset();
    group->WorkerExited();
    return 0u;
}

struct ParallelRunResult {
    bool ok = true;              // every worker started and returned true, and every wait succeeded
    size_t startFailures = 0;    // threads that could not be created
    bool threadWaitFailed = false;
};

// Runs work(0) .. work(count - 1), each on its own thread and at most `maxParallel` at once (all at
// once when the semaphore cannot be created). Returns only after every worker that started has
// finished its work and let go of the shared state: a wait on a thread handle that fails
// (WAIT_FAILED) makes the run fail but does not make it return early, since the coordinator then
// relies on the workers' own count. `wait` waits on a handle; tests pass one that fails.
inline ParallelRunResult RunParallelWorkers(size_t count, LONG maxParallel, ParallelWorkFn work,
                                            const HandleWaitFn& wait = WaitHandleInfinite) {
    ParallelRunResult result;
    auto group = std::make_shared<ParallelWorkerGroup>(maxParallel);
    auto sharedWork = std::make_shared<const ParallelWorkFn>(std::move(work));
    std::vector<HANDLE> threads;
    threads.reserve(count);
    for (size_t i = 0; i < count; ++i) {
        auto* start = new ParallelWorkerStart{ group, sharedWork, i };
        group->AddWorker();
        HANDLE h = (HANDLE)_beginthreadex(NULL, 0, &ParallelWorkerThread, start, 0, NULL);
        if (h == NULL) {
            delete start;
            ++result.startFailures;
            group->MarkFailed();
            group->WorkerExited();
            continue;
        }
        threads.push_back(h);
    }
    sharedWork.reset();
    group->Seal();
    if (!WaitAllHandles(threads, wait)) {
        result.threadWaitFailed = true;
        group->MarkFailed();
    }
    group->WaitAllExited(wait);
    for (HANDLE h : threads) {
        ::CloseHandle(h);
    }
    result.ok = !group->AnyFailed();
    return result;
}

// An extraction a script asked for with FilePathUnzip, in any of its forms.
struct UnzipRequest {
    std::vector<InstallXpress_UnzipJob> jobs;
    bool singleResource = false;   // FilePathUnzip(resourceID, dir[, notifyID])
    int notifyId = 0;              // its notifyID, reported with progress and completion
    bool archiveFile = false;      // FilePathUnzip(path, dir): extracting a file is not implemented
};

// Whether the framework can carry out `request`. Extracting an archive file has no implementation
// (its thread would end without reporting completion and hold up closing the window for good), so
// it is refused before anything starts.
inline bool UnzipRequestSupported(const UnzipRequest& request) {
    if (request.archiveFile || request.jobs.empty()) {
        return false;
    }
    return !request.singleResource || request.jobs.size() == 1;
}

enum class UnzipRequestRoute {
    StartNow,   // on the UI thread: start the extraction thread now
    Queue,      // on the PrepareInstall worker: start it on the UI thread once the worker returns
    Reject,
};

// Where a FilePathUnzip request goes. Every form made while PrepareInstall runs on its worker
// waits in the same queue: starting extraction from there would let OnUnzipProgress (and
// PostSetup) run in the Lua state the worker is still using. A request from any other worker
// thread, one while an extraction is queued or running, and an unsupported one are refused.
inline UnzipRequestRoute RouteUnzipRequest(const UnzipRequest& request, bool onUiThread,
                                           bool onPrepareWorker, bool extractionBusy) {
    if (!UnzipRequestSupported(request) || extractionBusy) {
        return UnzipRequestRoute::Reject;
    }
    if (onUiThread) {
        return UnzipRequestRoute::StartNow;
    }
    return onPrepareWorker ? UnzipRequestRoute::Queue : UnzipRequestRoute::Reject;
}

// The request PrepareInstall made on its worker, held for the UI thread.
class UnzipRequestQueue {
public:
    // False when a request is already queued: an install extracts once.
    bool Enqueue(const UnzipRequest& request) {
        std::lock_guard<std::mutex> lock(m_mutex);
        if (m_hasRequest) {
            return false;
        }
        m_request = request;
        m_hasRequest = true;
        return true;
    }

    bool Take(UnzipRequest& out) {
        std::lock_guard<std::mutex> lock(m_mutex);
        if (!m_hasRequest) {
            return false;
        }
        out = std::move(m_request);
        m_request = UnzipRequest{};
        m_hasRequest = false;
        return true;
    }

    void Clear() {
        std::lock_guard<std::mutex> lock(m_mutex);
        m_request = UnzipRequest{};
        m_hasRequest = false;
    }

    bool HasPending() const {
        std::lock_guard<std::mutex> lock(m_mutex);
        return m_hasRequest;
    }

private:
    mutable std::mutex m_mutex;
    UnzipRequest m_request;
    bool m_hasRequest = false;
};

// Starts the extraction thread for `request` (UI thread only). `running` is set before `start`
// creates the thread and cleared again when it cannot; an unsupported request, or one while
// `running` is already set, changes nothing.
using UnzipStartFn = std::function<bool(const UnzipRequest&)>;

inline bool StartUnzipRequest(const UnzipRequest& request, std::atomic<bool>& running,
                              const UnzipStartFn& start) {
    if (!UnzipRequestSupported(request) || !start) {
        return false;
    }
    bool expected = false;
    if (!running.compare_exchange_strong(expected, true)) {
        return false;
    }
    if (!start(request)) {
        running.store(false);
        return false;
    }
    return true;
}

enum class UnzipSubmitResult {
    Started,
    Queued,
    Rejected,
};

// Where the caller of FilePathUnzip runs. `extractionThreadOpen`: the UI thread still holds the
// handle of an earlier extraction thread (only the UI thread reads it).
struct UnzipCaller {
    bool onUiThread = false;
    bool onPrepareWorker = false;
    bool extractionThreadOpen = false;
};

// FilePathUnzip in every form: routes `request` and queues or starts it. A refused request leaves
// `running`, the queue and the threads as they were.
inline UnzipSubmitResult SubmitUnzipRequest(const UnzipRequest& request, const UnzipCaller& caller,
                                            UnzipRequestQueue& queue, std::atomic<bool>& running,
                                            const UnzipStartFn& start) {
    const bool busy = running.load() || queue.HasPending() || caller.extractionThreadOpen;
    switch (RouteUnzipRequest(request, caller.onUiThread, caller.onPrepareWorker, busy)) {
    case UnzipRequestRoute::Queue:
        return queue.Enqueue(request) ? UnzipSubmitResult::Queued : UnzipSubmitResult::Rejected;
    case UnzipRequestRoute::StartNow:
        return StartUnzipRequest(request, running, start) ? UnzipSubmitResult::Started
                                                          : UnzipSubmitResult::Rejected;
    case UnzipRequestRoute::Reject:
    default:
        return UnzipSubmitResult::Rejected;
    }
}

// The progress one archive (its notifyId, the resource ID) reported since the last drain: the
// latest file index, file count and archive size it reported, and the bytes of every file it
// extracted in that time.
struct CoalescedProgressSnapshot {
    int notifyId = 0;
    unsigned int totalFileNum = 0;
    unsigned int currentFileIndex = 0;
    unsigned long long totalSize = 0;
    unsigned long long accumulatedBytes = 0;
};

// Coalesces high-frequency extraction progress updates into a single pending UI notification so
// archives with 50,000+ entries never flood the Windows 10,000-message queue limit. Archives
// extracted in parallel each keep their own entry: one never overwrites another's file index or
// size, and their bytes are never added together, so the UI receives the last progress of every
// archive even when several reported before it read them.
class CoalescedProgressQueue {
public:
    using PostFn = std::function<bool()>;

    // Records one file of archive `notifyId` (its index, the archive's file count and size, and the
    // file's extracted bytes) and posts at most one pending UI notification at a time, whichever
    // archives report. If `postFn` fails (returns false), resets the armed flag so a future update
    // or poll timer still flushes every archive's progress without losing any or leaking memory.
    bool Enqueue(int notifyId,
                 unsigned int totalFileNum,
                 unsigned int currentFileIndex,
                 unsigned long long totalSize,
                 unsigned long long currentSizeDelta,
                 const PostFn& postFn) {
        bool shouldPost = false;
        {
            std::lock_guard<std::mutex> lock(m_mutex);
            CoalescedProgressSnapshot& entry = m_pending[notifyId];
            entry.notifyId = notifyId;
            entry.totalFileNum = totalFileNum;
            entry.currentFileIndex = currentFileIndex;
            entry.totalSize = totalSize;
            entry.accumulatedBytes += currentSizeDelta;
            if (!m_notifyArmed) {
                m_notifyArmed = true;
                shouldPost = true;
            }
        }
        if (shouldPost && postFn) {
            if (!postFn()) {
                std::lock_guard<std::mutex> lock(m_mutex);
                m_notifyArmed = false;
                return false;
            }
        }
        return true;
    }

    // Takes the progress of every archive that reported since the last drain, one entry each in
    // ascending notifyId order (whatever order the extraction threads reported in), and re-arms
    // notification posting. Returns false, with `out` empty, when none reported.
    bool Drain(std::vector<CoalescedProgressSnapshot>& out) {
        std::lock_guard<std::mutex> lock(m_mutex);
        m_notifyArmed = false;
        out.clear();
        if (m_pending.empty()) {
            return false;
        }
        out.reserve(m_pending.size());
        for (const auto& pending : m_pending) {
            out.push_back(pending.second);
        }
        m_pending.clear();
        return true;
    }

    void Reset() {
        std::lock_guard<std::mutex> lock(m_mutex);
        m_pending.clear();
        m_notifyArmed = false;
    }

private:
    std::mutex m_mutex;
    std::map<int, CoalescedProgressSnapshot> m_pending;   // by notifyId
    bool m_notifyArmed = false;
};

// Thread-safe completion slots for async installation stages. Workers always record their terminal
// state BEFORE calling PostMessage; if PostMessage fails, the UI thread's fallback poll timer
// drains the exact same slots so worker handles are joined and deferred close never hangs.
struct AsyncCompletionSlots {
    bool prepareDone = false;
    bool prepareOk = false;

    bool unzipDone = false;
    bool unzipOk = false;
    int unzipNotifyId = 0;

    bool postSetupDone = false;
    bool postSetupOk = false;

    bool abortDone = false;
    AbortResult abortResult;
};

class AsyncStageState {
public:
    using PostFn = std::function<bool()>;

    bool PublishPrepareDone(bool ok, const PostFn& postFn) {
        {
            std::lock_guard<std::mutex> lock(m_mutex);
            m_slots.prepareDone = true;
            m_slots.prepareOk = ok;
        }
        return postFn ? postFn() : true;
    }

    bool ConsumePrepareDone(bool& ok) {
        std::lock_guard<std::mutex> lock(m_mutex);
        if (!m_slots.prepareDone) return false;
        m_slots.prepareDone = false;
        ok = m_slots.prepareOk;
        return true;
    }

    bool PublishUnzipDone(bool ok, int notifyId, const PostFn& postFn) {
        {
            std::lock_guard<std::mutex> lock(m_mutex);
            m_slots.unzipDone = true;
            m_slots.unzipOk = ok;
            m_slots.unzipNotifyId = notifyId;
        }
        return postFn ? postFn() : true;
    }

    bool ConsumeUnzipDone(bool& ok, int& notifyId) {
        std::lock_guard<std::mutex> lock(m_mutex);
        if (!m_slots.unzipDone) return false;
        m_slots.unzipDone = false;
        ok = m_slots.unzipOk;
        notifyId = m_slots.unzipNotifyId;
        return true;
    }

    bool PublishPostSetupDone(bool ok, const PostFn& postFn) {
        {
            std::lock_guard<std::mutex> lock(m_mutex);
            m_slots.postSetupDone = true;
            m_slots.postSetupOk = ok;
        }
        return postFn ? postFn() : true;
    }

    bool ConsumePostSetupDone(bool& ok) {
        std::lock_guard<std::mutex> lock(m_mutex);
        if (!m_slots.postSetupDone) return false;
        m_slots.postSetupDone = false;
        ok = m_slots.postSetupOk;
        return true;
    }

    bool PublishAbortDone(const AbortResult& result, const PostFn& postFn) {
        {
            std::lock_guard<std::mutex> lock(m_mutex);
            m_slots.abortDone = true;
            m_slots.abortResult = result;
        }
        return postFn ? postFn() : true;
    }

    bool ConsumeAbortDone(AbortResult& out) {
        std::lock_guard<std::mutex> lock(m_mutex);
        if (!m_slots.abortDone) return false;
        m_slots.abortDone = false;
        out = m_slots.abortResult;
        return true;
    }

    void Reset() {
        std::lock_guard<std::mutex> lock(m_mutex);
        m_slots = AsyncCompletionSlots{};
    }

private:
    std::mutex m_mutex;
    AsyncCompletionSlots m_slots;
};

// Pure transition decision helpers for PrepareInstall and Unzip completion so close/cancellation
// semantics are enforced consistently in CMainFrame and directly verifiable by unit tests.
enum class PrepareNextAction {
    StartUnzip,
    AbortWithFailure,
};

struct PrepareDecision {
    PrepareNextAction action = PrepareNextAction::AbortWithFailure;
    std::string abortStage;
    bool markFailed = true;
};

inline PrepareDecision DecideAfterPrepare(bool prepareOk, bool hasPendingJobs, bool closePending) {
    if (closePending) {
        // Closing during preparation cancels an incomplete install: ALWAYS markFailed = true so
        // the installer never exits with code 0, and run abort cleanup to restore paused services.
        return { PrepareNextAction::AbortWithFailure, "cancelled during PrepareInstall", true };
    }
    if (!prepareOk) {
        return { PrepareNextAction::AbortWithFailure, "in PrepareInstall", true };
    }
    if (!hasPendingJobs) {
        return { PrepareNextAction::AbortWithFailure, "PrepareInstall queued no unzip jobs", true };
    }
    return { PrepareNextAction::StartUnzip, "", false };
}

enum class UnzipNextAction {
    StartPostSetup,
    AbortWithFailure,
};

struct UnzipDecision {
    UnzipNextAction action = UnzipNextAction::AbortWithFailure;
    std::string abortStage;
    bool markFailed = true;
};

inline UnzipDecision DecideAfterUnzip(bool unzipOk, bool closePending) {
    if (!unzipOk) {
        return { UnzipNextAction::AbortWithFailure, "during extraction", true };
    }
    if (closePending) {
        // Files were already extracted without PostSetup finishing: NEVER exit with code 0.
        return { UnzipNextAction::AbortWithFailure, "cancelled during extraction", true };
    }
    return { UnzipNextAction::StartPostSetup, "", false };
}

}  // namespace installxpress
