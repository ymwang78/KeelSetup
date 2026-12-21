// installx.ProcessCaptureOutput: how the TaijiMPC6 installer reads the host version of the
// KeelHost.exe it ships (`KeelHost.exe version` prints e.g. 3.26.12.2), which KeelHost compares the
// min_host of each module.xml with. Uses cmd.exe in place of KeelHost.exe.
#include <gtest/gtest.h>
#include <windows.h>
#include <string>
#include "../libsrc/InstallXpress/ProcessOutput.h"

static std::wstring cmd(const std::wstring& args) {
    wchar_t system[MAX_PATH] = {};
    GetSystemDirectoryW(system, MAX_PATH);
    return L"\"" + std::wstring(system) + L"\\cmd.exe\" /d /c " + args;
}

TEST(ProcessOutput, CapturesStdoutAndExitCode) {
    ProcessOutputResult r = runProcessCaptureOutput(cmd(L"echo 3.26.12.2"), 10000);
    ASSERT_TRUE(r.started);
    ASSERT_TRUE(r.finished);
    EXPECT_EQ(r.exitCode, 0u);
    EXPECT_EQ(r.output, "3.26.12.2\r\n");
    EXPECT_FALSE(r.truncated);

    ProcessOutputResult failed = runProcessCaptureOutput(cmd(L"exit 7"), 10000);
    ASSERT_TRUE(failed.finished);
    EXPECT_EQ(failed.exitCode, 7u);
    EXPECT_TRUE(failed.output.empty());
}

// stderr goes to the same pipe: a host that cannot start says why there.
TEST(ProcessOutput, CapturesStderrToo) {
    ProcessOutputResult r = runProcessCaptureOutput(cmd(L"echo oops 1>&2"), 10000);
    ASSERT_TRUE(r.finished);
    EXPECT_EQ(r.output, "oops \r\n");
}

TEST(ProcessOutput, MissingProgramIsNotStarted) {
    ProcessOutputResult r = runProcessCaptureOutput(L"\"C:\\KeelSetupNoSuchDir\\KeelHost.exe\" version", 10000);
    EXPECT_FALSE(r.started);
    EXPECT_FALSE(r.finished);
    EXPECT_TRUE(r.error == ERROR_FILE_NOT_FOUND || r.error == ERROR_PATH_NOT_FOUND) << r.error;
}

// A program that does not exit in time is ended, with what it started, and reported as WAIT_TIMEOUT.
TEST(ProcessOutput, TimeoutEndsTheProcessTree) {
    const ULONGLONG begin = GetTickCount64();
    ProcessOutputResult r = runProcessCaptureOutput(cmd(L"ping -n 30 127.0.0.1"), 700);
    const ULONGLONG elapsed = GetTickCount64() - begin;
    EXPECT_TRUE(r.started);
    EXPECT_FALSE(r.finished);
    EXPECT_EQ(r.error, static_cast<DWORD>(WAIT_TIMEOUT));
    EXPECT_LT(elapsed, 10000u);
}

// Output beyond the limit is read (the program never blocks on a full pipe) but not kept.
TEST(ProcessOutput, LongOutputIsTruncatedWithoutBlocking) {
    ProcessOutputResult r =
        runProcessCaptureOutput(cmd(L"for /l %i in (1,1,4000) do @echo 0123456789012345678901234567890123456789"),
                                60000, 1024);
    ASSERT_TRUE(r.finished);
    EXPECT_EQ(r.exitCode, 0u);
    EXPECT_TRUE(r.truncated);
    EXPECT_EQ(r.output.size(), 1024u);
}

#ifndef USE_GTEST_MAIN
int main(int argc, char** argv) {
    ::testing::InitGoogleTest(&argc, argv);
    return RUN_ALL_TESTS();
}
#endif
