#include <gtest/gtest.h>
#include <windows.h>
#include <process.h>
#include <atomic>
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

    CoalescedProgressSnapshot snap;
    ASSERT_TRUE(queue.Drain(snap));
    EXPECT_EQ(snap.notifyId, 152);
    EXPECT_EQ(snap.totalFileNum, (unsigned int)kFiles);
    EXPECT_EQ(snap.currentFileIndex, (unsigned int)(kFiles - 1));
    EXPECT_EQ(snap.accumulatedBytes, 20000000ULL);
    EXPECT_FALSE(queue.Drain(snap));

    // Injected PostMessage failure must not lose bytes and allows fallback timer drain.
    int failedPosts = 0;
    EXPECT_FALSE(queue.Enqueue(152, kFiles, 10, 20000000ULL, 4096ULL, [&failedPosts]() {
        ++failedPosts;
        return false;
    }));
    EXPECT_EQ(failedPosts, 1);
    ASSERT_TRUE(queue.Drain(snap));
    EXPECT_EQ(snap.accumulatedBytes, 4096ULL);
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

}  // namespace

#ifndef USE_GTEST_MAIN
int main(int argc, char** argv) {
    ::testing::InitGoogleTest(&argc, argv);
    return RUN_ALL_TESTS();
}
#endif
