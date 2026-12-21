#pragma once

#include <windows.h>
#include <atomic>
#include <cstdint>
#include <functional>
#include <mutex>
#include <string>
#include <vector>

namespace installxpress {

// Single canonical payload for async abort completion (eliminates cross-type delete UB).
struct AbortResult {
    std::string stage;
    bool markFailed = false;
};

// Waits for every handle in `handles` regardless of count (Windows WaitForMultipleObjects
// silently fails when count > MAXIMUM_WAIT_OBJECTS == 64).
inline bool WaitAllHandles(const std::vector<HANDLE>& handles) {
    bool allOk = true;
    for (HANDLE h : handles) {
        if (h == NULL || h == INVALID_HANDLE_VALUE) {
            continue;
        }
        DWORD waitRes = ::WaitForSingleObject(h, INFINITE);
        if (waitRes != WAIT_OBJECT_0) {
            allOk = false;
        }
    }
    return allOk;
}

// Coalesces high-frequency extraction progress updates into a single pending UI notification so
// archives with 50,000+ entries never flood the Windows 10,000-message queue limit.
struct CoalescedProgressSnapshot {
    int notifyId = 0;
    unsigned int totalFileNum = 0;
    unsigned int currentFileIndex = 0;
    unsigned long long totalSize = 0;
    unsigned long long accumulatedBytes = 0;
};

class CoalescedProgressQueue {
public:
    using PostFn = std::function<bool()>;

    // Records one file's extracted bytes and posts at most one pending UI notification at a time.
    // If `postFn` fails (returns false), resets the armed flag so a future update or poll timer
    // still flushes all accumulated bytes without losing progress or leaking memory.
    bool Enqueue(int notifyId,
                 unsigned int totalFileNum,
                 unsigned int currentFileIndex,
                 unsigned long long totalSize,
                 unsigned long long currentSizeDelta,
                 const PostFn& postFn) {
        bool shouldPost = false;
        {
            std::lock_guard<std::mutex> lock(m_mutex);
            m_snapshot.notifyId = notifyId;
            m_snapshot.totalFileNum = totalFileNum;
            m_snapshot.currentFileIndex = currentFileIndex;
            m_snapshot.totalSize = totalSize;
            m_snapshot.accumulatedBytes += currentSizeDelta;
            m_hasData = true;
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

    // Consumes all accumulated progress since the last drain and re-arms notification posting.
    bool Drain(CoalescedProgressSnapshot& out) {
        std::lock_guard<std::mutex> lock(m_mutex);
        m_notifyArmed = false;
        if (!m_hasData) {
            return false;
        }
        out = m_snapshot;
        m_snapshot.accumulatedBytes = 0;
        m_hasData = false;
        return true;
    }

    void Reset() {
        std::lock_guard<std::mutex> lock(m_mutex);
        m_snapshot = CoalescedProgressSnapshot{};
        m_hasData = false;
        m_notifyArmed = false;
    }

private:
    std::mutex m_mutex;
    CoalescedProgressSnapshot m_snapshot;
    bool m_hasData = false;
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
