// installx.ProcessCaptureOutput: how the TaijiMPC6 installer reads the host version of the
// KeelHost.exe it ships (`KeelHost.exe version` prints e.g. 3.26.12.2), which KeelHost compares the
// min_host of each module.xml with. Uses cmd.exe in place of KeelHost.exe, and copies of this test
// program for programs that never stop writing.
#include <gtest/gtest.h>
#include <windows.h>
#include <string>
#include <vector>
#include "../libsrc/InstallXpress/ProcessOutput.h"

namespace {

// This program started with this argument writes to stdout as fast as it can until the pipe breaks.
const wchar_t kWriterArg[] = L"--keelsetup-test-writer";
// This program started with this argument starts a writer that inherits its stdout, prints
// "writer <pid>" and exits, leaving the writer behind with the write end of the pipe.
const wchar_t kSpawnWriterArg[] = L"--keelsetup-test-spawn-writer";
// This program started with this argument and a process id gives that process a copy of the write
// end of its stdout, prints "leaked <handle value>" and exits: the pipe stays open, held outside
// the job.
const wchar_t kLeakWriteEndArg[] = L"--keelsetup-test-leak-write-end";

std::wstring cmd(const std::wstring& args)
{
    wchar_t system[MAX_PATH] = {};
    GetSystemDirectoryW(system, MAX_PATH);
    return L"\"" + std::wstring(system) + L"\\cmd.exe\" /d /c " + args;
}

std::wstring self(const wchar_t* arg)
{
    wchar_t path[MAX_PATH] = {};
    GetModuleFileNameW(nullptr, path, MAX_PATH);
    return L"\"" + std::wstring(path) + L"\" " + arg;
}

DWORD WINAPI writeForever(LPVOID)
{
    HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE);
    std::vector<char> block(64 * 1024, 'x');
    for (;;) {
        DWORD written = 0;
        if (!WriteFile(out, block.data(), static_cast<DWORD>(block.size()), &written, nullptr)) ExitProcess(0);
    }
}

// Several threads, so that a write is always waiting and the pipe is never found empty.
int runWriter()
{
    for (int i = 0; i < 3; ++i) CreateThread(nullptr, 0, writeForever, nullptr, 0, nullptr);
    return static_cast<int>(writeForever(nullptr));
}

int runSpawnWriter()
{
    std::wstring command = self(kWriterArg);
    STARTUPINFOW si = {sizeof(si)};
    si.dwFlags = STARTF_USESTDHANDLES;
    si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
    si.hStdOutput = GetStdHandle(STD_OUTPUT_HANDLE);
    si.hStdError = GetStdHandle(STD_ERROR_HANDLE);
    PROCESS_INFORMATION pi = {};
    if (!CreateProcessW(nullptr, command.data(), nullptr, nullptr, TRUE, CREATE_SUSPENDED | CREATE_NO_WINDOW,
                        nullptr, nullptr, &si, &pi))
        return 2;
    char line[64];
    const int length = wsprintfA(line, "writer %lu\n", pi.dwProcessId);
    DWORD written = 0;
    WriteFile(si.hStdOutput, line, length, &written, nullptr);
    ResumeThread(pi.hThread);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    Sleep(300);  // the writer is writing by now
    return 0;
}

int runLeakWriteEnd(DWORD pid)
{
    HANDLE target = OpenProcess(PROCESS_DUP_HANDLE, FALSE, pid);
    if (target == nullptr) return 2;
    HANDLE copy = nullptr;
    if (!DuplicateHandle(GetCurrentProcess(), GetStdHandle(STD_OUTPUT_HANDLE), target, &copy, 0, FALSE,
                         DUPLICATE_SAME_ACCESS))
        return 3;
    char line[64];
    const int length = wsprintfA(line, "leaked %llu\n", static_cast<unsigned long long>(reinterpret_cast<ULONG_PTR>(copy)));
    DWORD written = 0;
    WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), line, length, &written, nullptr);
    return 0;
}

}  // namespace

TEST(ProcessOutput, CapturesStdoutAndExitCode) {
    ProcessOutputResult r = runProcessCaptureOutput(cmd(L"echo 3.26.12.2"), 10000);
    ASSERT_TRUE(r.started);
    ASSERT_TRUE(r.finished);
    EXPECT_EQ(r.exitCode, 0u);
    EXPECT_EQ(r.output, "3.26.12.2\r\n");
    EXPECT_FALSE(r.truncated);
    EXPECT_FALSE(r.timedOut);
    EXPECT_EQ(r.readError, static_cast<DWORD>(ERROR_SUCCESS));
    EXPECT_TRUE(r.complete());

    ProcessOutputResult failed = runProcessCaptureOutput(cmd(L"exit 7"), 10000);
    ASSERT_TRUE(failed.finished);
    EXPECT_EQ(failed.exitCode, 7u);
    EXPECT_TRUE(failed.output.empty());
    EXPECT_TRUE(failed.complete());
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
    EXPECT_TRUE(r.timedOut);
    EXPECT_EQ(r.error, static_cast<DWORD>(WAIT_TIMEOUT));
    EXPECT_FALSE(r.complete());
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
    EXPECT_FALSE(r.timedOut);
    EXPECT_FALSE(r.complete());
    EXPECT_EQ(r.output.size(), 1024u);
}

// A program that writes without pause, faster than the pipe is read, and never exits: reading
// stops at the deadline, also while what it writes beyond maxBytes is only being dropped.
TEST(ProcessOutput, ContinuousWriterIsCutAtTheDeadline) {
    for (size_t maxBytes : {size_t(1024), size_t(64 * 1024)}) {
        const DWORD timeoutMs = 1500;
        const ULONGLONG begin = GetTickCount64();
        ProcessOutputResult r = runProcessCaptureOutput(self(kWriterArg), timeoutMs, maxBytes);
        const ULONGLONG elapsed = GetTickCount64() - begin;
        EXPECT_TRUE(r.started);
        EXPECT_FALSE(r.finished);
        EXPECT_TRUE(r.timedOut);
        EXPECT_EQ(r.error, static_cast<DWORD>(WAIT_TIMEOUT));
        EXPECT_TRUE(r.truncated);
        EXPECT_EQ(r.output.size(), maxBytes);
        EXPECT_FALSE(r.complete());
        EXPECT_GE(elapsed, timeoutMs - 50u);
        EXPECT_LT(elapsed, timeoutMs + 3000u) << elapsed;
    }
}

// The program exits at once but leaves behind a program that inherited the write end of the pipe
// and keeps writing: it is ended with the job, the rest of the pipe is read, and the call returns
// long before the deadline.
TEST(ProcessOutput, DescendantHoldingThePipeIsEndedWithTheJob) {
    const ULONGLONG begin = GetTickCount64();
    ProcessOutputResult r = runProcessCaptureOutput(self(kSpawnWriterArg), 30000, 4096);
    const ULONGLONG elapsed = GetTickCount64() - begin;
    ASSERT_TRUE(r.started);
    ASSERT_TRUE(r.finished);
    EXPECT_EQ(r.exitCode, 0u);
    EXPECT_FALSE(r.timedOut);
    EXPECT_EQ(r.readError, static_cast<DWORD>(ERROR_SUCCESS));
    EXPECT_TRUE(r.truncated);
    EXPECT_LT(elapsed, 10000u) << elapsed;
    ASSERT_EQ(r.output.compare(0, 7, "writer "), 0) << r.output.substr(0, 32);
    const DWORD writerPid = strtoul(r.output.c_str() + 7, nullptr, 10);
    ASSERT_NE(writerPid, 0u);
    HANDLE writer = OpenProcess(SYNCHRONIZE, FALSE, writerPid);
    if (writer != nullptr) {  // when it cannot be opened it is gone already
        EXPECT_EQ(WaitForSingleObject(writer, 5000), static_cast<DWORD>(WAIT_OBJECT_0));
        CloseHandle(writer);
    }
}

// The program exits, but a process outside the job (here this test) holds a write end, so the
// pipe never reports its end: reading what is left stops at the same deadline, and the output is
// reported as possibly incomplete.
TEST(ProcessOutput, WriteEndHeldOutsideTheJobStopsAtTheDeadline) {
    const DWORD timeoutMs = 1500;
    const ULONGLONG begin = GetTickCount64();
    ProcessOutputResult r = runProcessCaptureOutput(
        self(kLeakWriteEndArg) + L" " + std::to_wstring(GetCurrentProcessId()), timeoutMs, 4096);
    const ULONGLONG elapsed = GetTickCount64() - begin;
    ASSERT_TRUE(r.started);
    ASSERT_TRUE(r.finished);
    EXPECT_EQ(r.exitCode, 0u);
    EXPECT_TRUE(r.timedOut);
    EXPECT_EQ(r.error, static_cast<DWORD>(WAIT_TIMEOUT));
    EXPECT_FALSE(r.complete());
    EXPECT_GE(elapsed, timeoutMs - 50u);
    EXPECT_LT(elapsed, timeoutMs + 3000u) << elapsed;
    ASSERT_EQ(r.output.compare(0, 7, "leaked "), 0) << r.output;
    CloseHandle(reinterpret_cast<HANDLE>(static_cast<ULONG_PTR>(_strtoui64(r.output.c_str() + 7, nullptr, 10))));
}

// drainPipe itself: the deadline is checked before every read, a share per call is kept to, the
// end of the output is told from a failed read, and a failed read is reported.
TEST(ProcessOutput, DrainPipeDeadlineShareAndErrors) {
    using installx_process::DrainState;
    using installx_process::drainPipe;
    HANDLE readEnd = nullptr;
    HANDLE writeEnd = nullptr;
    ASSERT_TRUE(CreatePipe(&readEnd, &writeEnd, nullptr, 64 * 1024));
    std::string data(10000, 'v');
    DWORD written = 0;
    ASSERT_TRUE(WriteFile(writeEnd, data.data(), static_cast<DWORD>(data.size()), &written, nullptr));
    ASSERT_EQ(written, data.size());

    ProcessOutputResult late;
    EXPECT_EQ(drainPipe(readEnd, late, 1 << 20, GetTickCount64()), DrainState::Deadline);
    EXPECT_TRUE(late.timedOut);
    EXPECT_TRUE(late.output.empty());

    const ULONGLONG later = GetTickCount64() + 60000;
    ProcessOutputResult shared;
    EXPECT_EQ(drainPipe(readEnd, shared, 1 << 20, later, 4096), DrainState::Pending);
    EXPECT_EQ(shared.output.size(), 4096u);
    EXPECT_EQ(drainPipe(readEnd, shared, 1 << 20, later, 1 << 20), DrainState::Pending);
    EXPECT_EQ(shared.output, data);
    EXPECT_FALSE(shared.timedOut);
    EXPECT_FALSE(shared.truncated);

    CloseHandle(writeEnd);
    EXPECT_EQ(drainPipe(readEnd, shared, 1 << 20, later), DrainState::Closed);
    EXPECT_EQ(shared.readError, static_cast<DWORD>(ERROR_SUCCESS));
    CloseHandle(readEnd);

    // A handle that is not a pipe fails to read with an error other than ERROR_BROKEN_PIPE.
    wchar_t temp[MAX_PATH] = {};
    GetTempPathW(MAX_PATH, temp);
    const std::wstring file = std::wstring(temp) + L"keelsetup_drain_pipe_test.txt";
    HANDLE notPipe = CreateFileW(file.c_str(), GENERIC_READ | GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                                 FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE, nullptr);
    ASSERT_NE(notPipe, INVALID_HANDLE_VALUE);
    ProcessOutputResult failed;
    EXPECT_EQ(drainPipe(notPipe, failed, 1 << 20, later), DrainState::Failed);
    EXPECT_NE(failed.readError, static_cast<DWORD>(ERROR_SUCCESS));
    EXPECT_NE(failed.readError, static_cast<DWORD>(ERROR_BROKEN_PIPE));
    CloseHandle(notPipe);

    ProcessOutputResult incomplete;
    incomplete.started = incomplete.finished = true;
    EXPECT_TRUE(incomplete.complete());
    incomplete.readError = ERROR_ACCESS_DENIED;
    EXPECT_FALSE(incomplete.complete());
}

int wmain(int argc, wchar_t** argv)
{
    if (argc == 2 && wcscmp(argv[1], kWriterArg) == 0) return runWriter();
    if (argc == 2 && wcscmp(argv[1], kSpawnWriterArg) == 0) return runSpawnWriter();
    if (argc == 3 && wcscmp(argv[1], kLeakWriteEndArg) == 0) return runLeakWriteEnd(wcstoul(argv[2], nullptr, 10));
    ::testing::InitGoogleTest(&argc, argv);
    return RUN_ALL_TESTS();
}
