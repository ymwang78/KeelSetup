#include <gtest/gtest.h>
#include <windows.h>
#include <process.h>
#include <atomic>
#include <chrono>
#include <thread>
#include <vector>

#include "InstallXpress/AsyncInstallState.h"

namespace {

using namespace installxpress;

TEST(AsyncInstallState, WaitAllHandlesExceedsMaximumWaitObjects) {
    constexpr int kWorkerCount = 65;  // > MAXIMUM_WAIT_OBJECTS (64)
    HANDLE slots = ::CreateSemaphoreW(NULL, 3, 3, NULL);
    ASSERT_NE(slots, nullptr);

    std::atomic<int> completed(0);
    std::atomic<int> inFlight(0);
    std::atomic<int> maxInFlight(0);

    struct Ctx {
        HANDLE slots;
        std::atomic<int>* completed;
        std::atomic<int>* inFlight;
        std::atomic<int>* maxInFlight;
        int index;
    };

    std::vector<HANDLE> threads;
    threads.reserve(kWorkerCount);

    for (int i = 0; i < kWorkerCount; ++i) {
        auto* ctx = new Ctx{ slots, &completed, &inFlight, &maxInFlight, i };
        HANDLE h = (HANDLE)_beginthreadex(NULL, 0, [](void* p) -> unsigned {
            auto* c = static_cast<Ctx*>(p);
            ::WaitForSingleObject(c->slots, INFINITE);
            int cur = c->inFlight->fetch_add(1) + 1;
            int prevMax = c->maxInFlight->load();
            while (cur > prevMax && !c->maxInFlight->compare_exchange_weak(prevMax, cur)) {
            }
            if ((c->index % 7) == 0) {
                ::Sleep(2);
            }
            c->inFlight->fetch_sub(1);
            c->completed->fetch_add(1);
            ::ReleaseSemaphore(c->slots, 1, NULL);
            delete c;
            return 0u;
        }, ctx, 0, NULL);
        ASSERT_NE(h, nullptr);
        threads.push_back(h);
    }

    EXPECT_TRUE(WaitAllHandles(threads));
    // Every one of the 65 workers must have completed BEFORE stack variables or semaphore are closed.
    EXPECT_EQ(completed.load(), kWorkerCount);
    EXPECT_EQ(inFlight.load(), 0);
    EXPECT_LE(maxInFlight.load(), 3);

    for (HANDLE h : threads) {
        ::CloseHandle(h);
    }
    ::CloseHandle(slots);
}

TEST(AsyncInstallState, CoalescedProgressQueueBoundsNotificationsAndPreservesBytes) {
    CoalescedProgressQueue queue;
    int postCount = 0;
    constexpr int kFiles = 20000;

    for (int i = 0; i < kFiles; ++i) {
        bool ok = queue.Enqueue(152, kFiles, (unsigned int)i, 20000000ULL, 1000ULL, [&postCount]() {
            ++postCount;
            return true;
        });
        EXPECT_TRUE(ok);
    }
    // 20,000 file updates must coalesce into exactly 1 pending UI notification.
    EXPECT_EQ(postCount, 1);

    std::vector<CoalescedProgressSnapshot> drained;
    ASSERT_TRUE(queue.Drain(drained));
    ASSERT_EQ(drained.size(), 1u);
    EXPECT_EQ(drained[0].notifyId, 152);
    EXPECT_EQ(drained[0].totalFileNum, (unsigned int)kFiles);
    EXPECT_EQ(drained[0].currentFileIndex, (unsigned int)(kFiles - 1));
    EXPECT_EQ(drained[0].accumulatedBytes, 20000000ULL);
    EXPECT_FALSE(queue.Drain(drained));
    EXPECT_TRUE(drained.empty());

    // Injected PostMessage failure must not lose bytes and allows fallback timer drain.
    int failedPosts = 0;
    EXPECT_FALSE(queue.Enqueue(152, kFiles, 10, 20000000ULL, 4096ULL, [&failedPosts]() {
        ++failedPosts;
        return false;
    }));
    EXPECT_EQ(failedPosts, 1);
    ASSERT_TRUE(queue.Drain(drained));
    ASSERT_EQ(drained.size(), 1u);
    EXPECT_EQ(drained[0].accumulatedBytes, 4096ULL);
}

// Round 8 P2: archives extracted in parallel report progress through the same queue. Updates of
// several archives interleaved before one read must each keep their own last file index, file
// count, archive size and bytes (Rto's Install.lua weighs progress per archive by its file index),
// still behind one UI notification, and come out in ascending notifyId order.
TEST(AsyncInstallState, CoalescedProgressQueueKeepsEachArchiveSeparately) {
    struct Archive {
        int notifyId;
        unsigned int files;
        unsigned long long totalSize;
        unsigned long long bytesPerFile;
    };
    // Reported first by the highest ID, so report order differs from notifyId order.
    const Archive archives[] = {
        { 153, 300, 300ULL * 1000ULL, 1000ULL },
        { 150, 200, 200ULL * 4096ULL, 4096ULL },
        { 151,  50,  50ULL * 7ULL,    7ULL },
    };

    CoalescedProgressQueue queue;
    int postCount = 0;
    auto post = [&postCount]() { ++postCount; return true; };
    for (unsigned int i = 0; i < 300; ++i) {
        for (const Archive& a : archives) {
            if (i < a.files) {
                EXPECT_TRUE(queue.Enqueue(a.notifyId, a.files, i, a.totalSize, a.bytesPerFile, post));
            }
        }
    }
    // Archive 150 reported its last file (index 199) and 153 reported files after it before the
    // read: one notification for all of them, and 150's last progress is not lost.
    EXPECT_EQ(postCount, 1);

    std::vector<CoalescedProgressSnapshot> drained;
    ASSERT_TRUE(queue.Drain(drained));
    ASSERT_EQ(drained.size(), 3u);
    const Archive* expected[] = { &archives[1], &archives[2], &archives[0] };   // 150, 151, 153
    for (size_t k = 0; k < 3; ++k) {
        const Archive& a = *expected[k];
        EXPECT_EQ(drained[k].notifyId, a.notifyId) << "entry " << k;
        EXPECT_EQ(drained[k].totalFileNum, a.files) << "archive " << a.notifyId;
        EXPECT_EQ(drained[k].currentFileIndex, a.files - 1) << "archive " << a.notifyId;
        EXPECT_EQ(drained[k].totalSize, a.totalSize) << "archive " << a.notifyId;
        EXPECT_EQ(drained[k].accumulatedBytes, a.files * a.bytesPerFile) << "archive " << a.notifyId;
    }
    EXPECT_FALSE(queue.Drain(drained));
    EXPECT_TRUE(drained.empty());

    // After a read, only the archives that report again come back, with only their new bytes; the
    // next update posts one notification again.
    EXPECT_TRUE(queue.Enqueue(153, 300, 299, 300000ULL, 1ULL, post));
    EXPECT_TRUE(queue.Enqueue(153, 300, 299, 300000ULL, 2ULL, post));
    EXPECT_EQ(postCount, 2);
    ASSERT_TRUE(queue.Drain(drained));
    ASSERT_EQ(drained.size(), 1u);
    EXPECT_EQ(drained[0].notifyId, 153);
    EXPECT_EQ(drained[0].accumulatedBytes, 3ULL);

    // PostMessage keeps failing while two archives interleave: every update tries to post again
    // (none is left armed without a message), and the poll timer's read gets both archives whole.
    int failedPosts = 0;
    auto failPost = [&failedPosts]() { ++failedPosts; return false; };
    for (unsigned int i = 0; i < 10; ++i) {
        EXPECT_FALSE(queue.Enqueue(160, 10, i, 10000ULL, 1000ULL, failPost));
        if (i < 4) {
            EXPECT_FALSE(queue.Enqueue(152, 4, i, 400ULL, 100ULL, failPost));
        }
    }
    EXPECT_EQ(failedPosts, 14);
    ASSERT_TRUE(queue.Drain(drained));
    ASSERT_EQ(drained.size(), 2u);
    EXPECT_EQ(drained[0].notifyId, 152);
    EXPECT_EQ(drained[0].currentFileIndex, 3u);
    EXPECT_EQ(drained[0].totalFileNum, 4u);
    EXPECT_EQ(drained[0].totalSize, 400ULL);
    EXPECT_EQ(drained[0].accumulatedBytes, 400ULL);
    EXPECT_EQ(drained[1].notifyId, 160);
    EXPECT_EQ(drained[1].currentFileIndex, 9u);
    EXPECT_EQ(drained[1].totalFileNum, 10u);
    EXPECT_EQ(drained[1].totalSize, 10000ULL);
    EXPECT_EQ(drained[1].accumulatedBytes, 10000ULL);

    // A failed post followed by one that works: one more notification, both archives in it.
    EXPECT_FALSE(queue.Enqueue(150, 2, 0, 20ULL, 10ULL, failPost));
    EXPECT_TRUE(queue.Enqueue(151, 2, 0, 20ULL, 10ULL, post));
    EXPECT_TRUE(queue.Enqueue(150, 2, 1, 20ULL, 10ULL, post));
    EXPECT_EQ(postCount, 3);
    ASSERT_TRUE(queue.Drain(drained));
    ASSERT_EQ(drained.size(), 2u);
    EXPECT_EQ(drained[0].notifyId, 150);
    EXPECT_EQ(drained[0].currentFileIndex, 1u);
    EXPECT_EQ(drained[0].accumulatedBytes, 20ULL);
    EXPECT_EQ(drained[1].notifyId, 151);
    EXPECT_EQ(drained[1].accumulatedBytes, 10ULL);

    // Reset (a new install) drops what is pending.
    EXPECT_TRUE(queue.Enqueue(150, 2, 0, 20ULL, 10ULL, post));
    queue.Reset();
    EXPECT_FALSE(queue.Drain(drained));
}

// Three extraction threads report at once while the UI thread reads: every archive's bytes add
// up to its size, each read's file index of an archive never goes back, the last read of each is
// its last file, and there is never more than one notification per read.
TEST(AsyncInstallState, CoalescedProgressQueueParallelArchivesWithConcurrentReads) {
    constexpr int kArchives = 3;
    constexpr unsigned int kFiles = 20000;
    CoalescedProgressQueue queue;
    std::atomic<int> posts(0);
    std::atomic<int> producersDone(0);
    std::vector<std::thread> producers;
    for (int a = 0; a < kArchives; ++a) {
        producers.emplace_back([&queue, &posts, &producersDone, a]() {
            for (unsigned int i = 0; i < kFiles; ++i) {
                queue.Enqueue(150 + a, kFiles, i, (unsigned long long)kFiles * (a + 1), (unsigned long long)(a + 1),
                              [&posts]() { posts.fetch_add(1); return true; });
            }
            producersDone.fetch_add(1);
        });
    }

    unsigned long long bytes[kArchives] = {};
    unsigned int lastIndex[kArchives] = {};
    bool seen[kArchives] = {};
    bool indexWentBack = false;
    bool badEntry = false;
    int drains = 0;
    std::vector<CoalescedProgressSnapshot> drained;
    auto read = [&]() {
        ++drains;
        if (!queue.Drain(drained)) return;
        for (size_t k = 0; k < drained.size(); ++k) {
            const CoalescedProgressSnapshot& s = drained[k];
            const int a = s.notifyId - 150;
            if (a < 0 || a >= kArchives || s.totalFileNum != kFiles
                || s.totalSize != (unsigned long long)kFiles * (a + 1)
                || (k > 0 && drained[k - 1].notifyId >= s.notifyId)) {
                badEntry = true;
                continue;
            }
            if (seen[a] && s.currentFileIndex < lastIndex[a]) indexWentBack = true;
            seen[a] = true;
            lastIndex[a] = s.currentFileIndex;
            bytes[a] += s.accumulatedBytes;
        }
    };
    while (producersDone.load() < kArchives) {
        read();
        std::this_thread::yield();
    }
    for (std::thread& t : producers) t.join();
    read();   // the poll timer's last read

    EXPECT_FALSE(badEntry);
    EXPECT_FALSE(indexWentBack);
    for (int a = 0; a < kArchives; ++a) {
        EXPECT_TRUE(seen[a]) << "archive " << (150 + a);
        EXPECT_EQ(lastIndex[a], kFiles - 1) << "archive " << (150 + a);
        EXPECT_EQ(bytes[a], (unsigned long long)kFiles * (a + 1)) << "archive " << (150 + a);
    }
    EXPECT_GE(posts.load(), 1);
    EXPECT_LE(posts.load(), drains + 1);
}

TEST(AsyncInstallState, FallbackDrainRecoversFromInjectedPostMessageFailure) {
    AsyncStageState state;

    // Simulate a background worker finishing while PostMessage fails (returns false).
    bool posted = state.PublishPrepareDone(true, []() { return false; });
    EXPECT_FALSE(posted);

    // Fallback UI poll timer drains the exact completion state without hanging.
    bool prepOk = false;
    ASSERT_TRUE(state.ConsumePrepareDone(prepOk));
    EXPECT_TRUE(prepOk);
    EXPECT_FALSE(state.ConsumePrepareDone(prepOk));

    // Unzip completion with injected PostMessage failure.
    EXPECT_FALSE(state.PublishUnzipDone(true, 160, []() { return false; }));
    bool unzipOk = false;
    int notifyId = 0;
    ASSERT_TRUE(state.ConsumeUnzipDone(unzipOk, notifyId));
    EXPECT_TRUE(unzipOk);
    EXPECT_EQ(notifyId, 160);

    // PostSetup completion with injected PostMessage failure.
    EXPECT_FALSE(state.PublishPostSetupDone(false, []() { return false; }));
    bool postOk = true;
    ASSERT_TRUE(state.ConsumePostSetupDone(postOk));
    EXPECT_FALSE(postOk);

    // Abort completion with canonical AbortResult by value and injected PostMessage failure.
    AbortResult expected{ "cancelled during extraction", true };
    EXPECT_FALSE(state.PublishAbortDone(expected, []() { return false; }));
    AbortResult actual;
    ASSERT_TRUE(state.ConsumeAbortDone(actual));
    EXPECT_EQ(actual.stage, expected.stage);
    EXPECT_TRUE(actual.markFailed);
    EXPECT_FALSE(state.ConsumeAbortDone(actual));
}

TEST(AsyncInstallState, CloseDuringPrepareOrUnzipAlwaysMarksFailed) {
    // P1 #3: Closing during PrepareInstall (even when PrepareInstall returned ok==true) MUST
    // markFailed=true and run abort cleanup so the process never exits 0 on an incomplete install.
    PrepareDecision d1 = DecideAfterPrepare(/*prepareOk=*/true, /*hasPendingJobs=*/true, /*closePending=*/true);
    EXPECT_EQ(d1.action, PrepareNextAction::AbortWithFailure);
    EXPECT_TRUE(d1.markFailed);

    // PrepareInstall failed normally.
    PrepareDecision d2 = DecideAfterPrepare(/*prepareOk=*/false, /*hasPendingJobs=*/false, /*closePending=*/false);
    EXPECT_EQ(d2.action, PrepareNextAction::AbortWithFailure);
    EXPECT_TRUE(d2.markFailed);

    // PrepareInstall returned true without queuing unzip jobs.
    PrepareDecision d3 = DecideAfterPrepare(/*prepareOk=*/true, /*hasPendingJobs=*/false, /*closePending=*/false);
    EXPECT_EQ(d3.action, PrepareNextAction::AbortWithFailure);
    EXPECT_TRUE(d3.markFailed);

    // Normal PrepareInstall success proceeds to extraction.
    PrepareDecision d4 = DecideAfterPrepare(/*prepareOk=*/true, /*hasPendingJobs=*/true, /*closePending=*/false);
    EXPECT_EQ(d4.action, PrepareNextAction::StartUnzip);
    EXPECT_FALSE(d4.markFailed);

    // P1 #3: Closing during extraction (files already written, PostSetup skipped) MUST markFailed=true.
    UnzipDecision u1 = DecideAfterUnzip(/*unzipOk=*/true, /*closePending=*/true);
    EXPECT_EQ(u1.action, UnzipNextAction::AbortWithFailure);
    EXPECT_TRUE(u1.markFailed);

    // Extraction error MUST markFailed=true.
    UnzipDecision u2 = DecideAfterUnzip(/*unzipOk=*/false, /*closePending=*/false);
    EXPECT_EQ(u2.action, UnzipNextAction::AbortWithFailure);
    EXPECT_TRUE(u2.markFailed);

    // Normal extraction success proceeds to PostSetup.
    UnzipDecision u3 = DecideAfterUnzip(/*unzipOk=*/true, /*closePending=*/false);
    EXPECT_EQ(u3.action, UnzipNextAction::StartPostSetup);
    EXPECT_FALSE(u3.markFailed);
}

// Round 3 P2 #1: every wait the coordinator makes fails (WAIT_FAILED) while a worker still runs.
// RunParallelWorkers must not return (and so must not free the shared state, the semaphore or what
// the work captured, nor let the caller publish completion) until that worker has finished.
TEST(AsyncInstallState, ParallelWorkersWaitForRunningWorkerWhenEveryWaitFails) {
    HANDLE release = ::CreateEventW(NULL, TRUE, FALSE, NULL);
    HANDLE blockedStarted = ::CreateEventW(NULL, TRUE, FALSE, NULL);
    ASSERT_NE(release, nullptr);
    ASSERT_NE(blockedStarted, nullptr);

    std::atomic<int> finished(0);
    std::atomic<bool> blockedFinished(false);
    std::atomic<int> failedWaits(0);
    std::atomic<bool> returned(false);
    ParallelRunResult result;

    std::thread coordinator([&]() {
        result = RunParallelWorkers(5, 3, [&](size_t index) {
            if (index == 0) {
                ::SetEvent(blockedStarted);
                ::WaitForSingleObject(release, INFINITE);
                blockedFinished.store(true);
            }
            finished.fetch_add(1);
            return true;
        }, [&](HANDLE) -> DWORD {
            failedWaits.fetch_add(1);
            return WAIT_FAILED;
        });
        returned.store(true);
    });

    ASSERT_EQ(::WaitForSingleObject(blockedStarted, 10000), (DWORD)WAIT_OBJECT_0);
    // Give the coordinator ample time to go through every (failing) wait.
    for (int i = 0; i < 50 && failedWaits.load() < 6; ++i) {
        ::Sleep(20);
    }
    ::Sleep(200);
    EXPECT_GE(failedWaits.load(), 6);  // 5 thread handles + the all-done event
    EXPECT_FALSE(returned.load()) << "coordinator returned while worker 0 was still running";
    EXPECT_FALSE(blockedFinished.load());

    ::SetEvent(release);
    coordinator.join();
    EXPECT_TRUE(returned.load());
    EXPECT_TRUE(blockedFinished.load());
    EXPECT_EQ(finished.load(), 5);
    EXPECT_FALSE(result.ok);               // a failed wait fails the extraction
    EXPECT_TRUE(result.threadWaitFailed);
    EXPECT_EQ(result.startFailures, 0u);

    ::CloseHandle(release);
    ::CloseHandle(blockedStarted);
}

// Only the wait on the thread handle of the still-running worker fails; the coordinator falls back
// on the workers' own count and the state they share outlives the coordinator's call.
TEST(AsyncInstallState, ParallelWorkersSharedStateOutlivesFailedThreadWait) {
    HANDLE release = ::CreateEventW(NULL, TRUE, FALSE, NULL);
    ASSERT_NE(release, nullptr);
    struct Captured {
        std::atomic<int> touched{0};
    };
    auto captured = std::make_shared<Captured>();
    std::weak_ptr<Captured> watch = captured;
    std::atomic<bool> returned(false);
    std::atomic<int> threadWaits(0);
    ParallelRunResult result;

    std::thread coordinator([&, captured]() mutable {
        result = RunParallelWorkers(4, 2, [captured, release](size_t index) {
            if (index == 0) {
                ::WaitForSingleObject(release, INFINITE);
            }
            captured->touched.fetch_add(1);
            return true;
        }, [&](HANDLE h) -> DWORD {
            // The first wait is on worker 0's thread handle.
            if (threadWaits.fetch_add(1) == 0) {
                return WAIT_FAILED;
            }
            return ::WaitForSingleObject(h, INFINITE);
        });
        captured.reset();
        returned.store(true);
    });
    captured.reset();

    ::Sleep(300);
    EXPECT_FALSE(returned.load()) << "coordinator returned while worker 0 was still running";
    EXPECT_FALSE(watch.expired());   // the work and what it captured are still alive for worker 0

    ::SetEvent(release);
    coordinator.join();
    EXPECT_TRUE(returned.load());
    EXPECT_FALSE(result.ok);
    EXPECT_TRUE(result.threadWaitFailed);
    // Every worker ran to the end and dropped the work before the coordinator returned.
    EXPECT_TRUE(watch.expired());
    ::CloseHandle(release);
}

TEST(AsyncInstallState, ParallelWorkersLimitConcurrencyAndReportFailures) {
    std::atomic<int> inFlight(0);
    std::atomic<int> maxInFlight(0);
    std::atomic<int> ran(0);
    ParallelRunResult result = RunParallelWorkers(12, 3, [&](size_t index) {
        int cur = inFlight.fetch_add(1) + 1;
        int prev = maxInFlight.load();
        while (cur > prev && !maxInFlight.compare_exchange_weak(prev, cur)) {
        }
        ::Sleep(5);
        inFlight.fetch_sub(1);
        ran.fetch_add(1);
        return index != 7;   // one archive fails
    });
    EXPECT_EQ(ran.load(), 12);
    EXPECT_LE(maxInFlight.load(), 3);
    EXPECT_FALSE(result.ok);
    EXPECT_FALSE(result.threadWaitFailed);

    ParallelRunResult allOk = RunParallelWorkers(3, 3, [](size_t) { return true; });
    EXPECT_TRUE(allOk.ok);
}

UnzipRequest ListRequest(std::vector<UINT> ids) {
    UnzipRequest request;
    for (UINT id : ids) {
        InstallXpress_UnzipJob job;
        job.resourceID = id;
        job.unzipDir = L"C:\\Test path";
        request.jobs.push_back(job);
    }
    return request;
}

UnzipRequest SingleRequest(UINT id, int notifyId) {
    UnzipRequest request = ListRequest({ id });
    request.singleResource = true;
    request.notifyId = notifyId;
    return request;
}

// Round 3 P2 #2: FilePathUnzip(path, dir) has no extractor: it is refused before anything starts,
// whichever thread asks, leaving no running flag (which would hold up WM_CLOSE for good), no queued
// request and no thread.
TEST(AsyncInstallState, ArchiveFileUnzipIsRefusedWithoutRunningFlag) {
    UnzipRequest request;
    request.archiveFile = true;
    request.notifyId = 7;
    EXPECT_FALSE(UnzipRequestSupported(request));

    for (int context = 0; context < 3; ++context) {
        UnzipCaller caller;
        caller.onUiThread = context == 0;
        caller.onPrepareWorker = context == 1;
        UnzipRequestQueue queue;
        std::atomic<bool> running(false);
        int starts = 0;
        UnzipSubmitResult result = SubmitUnzipRequest(request, caller, queue, running,
            [&starts](const UnzipRequest&) { ++starts; return true; });
        EXPECT_EQ(result, UnzipSubmitResult::Rejected) << "context " << context;
        EXPECT_FALSE(running.load()) << "context " << context;
        EXPECT_FALSE(queue.HasPending()) << "context " << context;
        EXPECT_EQ(starts, 0) << "context " << context;
    }

    // Even handed straight to the start path (as after PrepareInstall), nothing is started.
    std::atomic<bool> running(false);
    int starts = 0;
    EXPECT_FALSE(StartUnzipRequest(request, running, [&starts](const UnzipRequest&) { ++starts; return true; }));
    EXPECT_FALSE(running.load());
    EXPECT_EQ(starts, 0);
}

// Round 3 P2 #3: FilePathUnzip(resourceID, dir, notifyID) called from the PrepareInstall worker goes
// into the same queue as the list form: nothing starts (no thread that could call into the Lua state
// the worker still uses) until the UI thread takes it once PrepareInstall has returned, and then it
// starts exactly once, as a single-resource extraction with its own notifyID.
TEST(AsyncInstallState, SingleResourceUnzipDuringPrepareIsQueuedNotStarted) {
    UnzipRequestQueue queue;
    std::atomic<bool> running(false);
    std::vector<UnzipRequest> started;
    auto start = [&started](const UnzipRequest& r) { started.push_back(r); return true; };

    UnzipCaller prepareWorker;
    prepareWorker.onPrepareWorker = true;
    EXPECT_EQ(SubmitUnzipRequest(SingleRequest(161, 4242), prepareWorker, queue, running, start),
              UnzipSubmitResult::Queued);
    EXPECT_TRUE(queue.HasPending());
    EXPECT_FALSE(running.load());
    EXPECT_TRUE(started.empty());

    // A second request in the same PrepareInstall (any form) is refused; the first stays queued.
    EXPECT_EQ(SubmitUnzipRequest(ListRequest({ 150, 152 }), prepareWorker, queue, running, start),
              UnzipSubmitResult::Rejected);
    EXPECT_TRUE(started.empty());

    // The prepare decision sees the queued single-resource request ...
    UnzipRequest pending;
    ASSERT_TRUE(queue.Take(pending));
    EXPECT_FALSE(queue.HasPending());
    PrepareDecision decision = DecideAfterPrepare(/*prepareOk=*/true, /*hasPendingJobs=*/true, /*closePending=*/false);
    ASSERT_EQ(decision.action, PrepareNextAction::StartUnzip);

    // ... and the UI thread starts it once, keeping its form and notifyID.
    EXPECT_TRUE(StartUnzipRequest(pending, running, start));
    EXPECT_TRUE(running.load());
    ASSERT_EQ(started.size(), 1u);
    EXPECT_TRUE(started[0].singleResource);
    EXPECT_EQ(started[0].notifyId, 4242);
    ASSERT_EQ(started[0].jobs.size(), 1u);
    EXPECT_EQ(started[0].jobs[0].resourceID, 161u);

    // Nothing else may start while it runs.
    UnzipCaller ui;
    ui.onUiThread = true;
    EXPECT_EQ(SubmitUnzipRequest(SingleRequest(170, 1), ui, queue, running, start), UnzipSubmitResult::Rejected);
    EXPECT_EQ(started.size(), 1u);
}

TEST(AsyncInstallState, UnzipRequestRoutesByCallingThread) {
    // On the UI thread (no PrepareInstall worker: synchronous scripts) extraction starts at once.
    {
        UnzipRequestQueue queue;
        std::atomic<bool> running(false);
        int starts = 0;
        UnzipCaller ui;
        ui.onUiThread = true;
        EXPECT_EQ(SubmitUnzipRequest(SingleRequest(161, 3), ui, queue, running,
                                     [&starts](const UnzipRequest&) { ++starts; return true; }),
                  UnzipSubmitResult::Started);
        EXPECT_EQ(starts, 1);
        EXPECT_TRUE(running.load());
        EXPECT_FALSE(queue.HasPending());
    }
    // From a worker thread other than PrepareInstall's (PostSetup, abort cleanup) it is refused,
    // never left in a queue nobody drains.
    {
        UnzipRequestQueue queue;
        std::atomic<bool> running(false);
        int starts = 0;
        UnzipCaller other;
        EXPECT_EQ(SubmitUnzipRequest(ListRequest({ 150 }), other, queue, running,
                                     [&starts](const UnzipRequest&) { ++starts; return true; }),
                  UnzipSubmitResult::Rejected);
        EXPECT_EQ(starts, 0);
        EXPECT_FALSE(running.load());
        EXPECT_FALSE(queue.HasPending());
    }
    // The UI thread still holding an earlier extraction thread refuses a new one.
    {
        UnzipRequestQueue queue;
        std::atomic<bool> running(false);
        UnzipCaller ui;
        ui.onUiThread = true;
        ui.extractionThreadOpen = true;
        EXPECT_EQ(SubmitUnzipRequest(ListRequest({ 150 }), ui, queue, running,
                                     [](const UnzipRequest&) { return true; }),
                  UnzipSubmitResult::Rejected);
        EXPECT_FALSE(running.load());
    }
    // A thread that cannot be created clears the running flag again.
    {
        UnzipRequestQueue queue;
        std::atomic<bool> running(false);
        UnzipCaller ui;
        ui.onUiThread = true;
        EXPECT_EQ(SubmitUnzipRequest(ListRequest({ 150 }), ui, queue, running,
                                     [](const UnzipRequest&) { return false; }),
                  UnzipSubmitResult::Rejected);
        EXPECT_FALSE(running.load());
    }
    // A single-resource request must name exactly one resource.
    UnzipRequest twoSingles = ListRequest({ 150, 151 });
    twoSingles.singleResource = true;
    EXPECT_FALSE(UnzipRequestSupported(twoSingles));
    EXPECT_FALSE(UnzipRequestSupported(UnzipRequest{}));
}

}  // namespace

#ifndef USE_GTEST_MAIN
int main(int argc, char** argv) {
    ::testing::InitGoogleTest(&argc, argv);
    return RUN_ALL_TESTS();
}
#endif
