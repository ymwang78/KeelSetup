#pragma once

// Runs a program and collects what it prints, as the Lua API (installx.ProcessCaptureOutput) does,
// e.g. `"<dir>\KeelHost.exe" version`, which prints the host version the module manifests'
// min_host is compared with and exits without starting anything.

#include <windows.h>
#include <string>
#include <vector>

struct ProcessOutputResult {
    bool started = false;    // the process was created
    bool finished = false;   // it exited before the deadline; exitCode is its exit code
    DWORD exitCode = 0;
    DWORD error = ERROR_SUCCESS;  // why it was not started, or WAIT_TIMEOUT when the deadline passed
    std::string output;      // what it wrote to stdout and stderr, at most maxBytes of it
    bool truncated = false;  // it wrote more than maxBytes
    // The deadline passed before the program had exited and the pipe had been read to its end
    // (also when a program it started held the pipe open), so the output may be incomplete.
    bool timedOut = false;
    // Reading the pipe failed with this error. ERROR_BROKEN_PIPE is not one: it only says every
    // write end is closed, i.e. that the output has been read to its end.
    DWORD readError = ERROR_SUCCESS;

    // The program exited, and all it printed was read and kept.
    bool complete() const { return finished && !timedOut && !truncated && readError == ERROR_SUCCESS; }
};

namespace installx_process {

struct ScopedHandle {
    HANDLE handle = nullptr;
    ScopedHandle() = default;
    explicit ScopedHandle(HANDLE h) : handle(h) {}
    ScopedHandle(const ScopedHandle&) = delete;
    ScopedHandle& operator=(const ScopedHandle&) = delete;
    ~ScopedHandle() { reset(); }
    void reset(HANDLE h = nullptr)
    {
        if (handle != nullptr && handle != INVALID_HANDLE_VALUE) CloseHandle(handle);
        handle = h;
    }
    bool valid() const { return handle != nullptr && handle != INVALID_HANDLE_VALUE; }
};

enum class DrainState {
    Pending,   // nothing more to read right now, or this call read its share (maxPerCall)
    Closed,    // every write end is closed and the pipe has been read to its end
    Failed,    // a read failed: result.readError
    Deadline,  // deadlineTick has passed: result.timedOut
};

// How much one drainPipe call reads at most before it lets its caller look at the clock and the
// process again.
constexpr size_t kDrainShare = 256 * 1024;

// Appends what the pipe holds right now without blocking. Every Peek/Read round first checks
// deadlineTick (a GetTickCount64 value), so a writer that never stops cannot keep it reading: it
// returns Deadline once the time is up, also while output beyond maxBytes is only being read and
// dropped, and Pending once it has read maxPerCall bytes.
inline DrainState drainPipe(HANDLE pipe, ProcessOutputResult& result, size_t maxBytes, ULONGLONG deadlineTick,
                            size_t maxPerCall = kDrainShare)
{
    size_t taken = 0;
    for (;;) {
        if (GetTickCount64() >= deadlineTick) {
            result.timedOut = true;
            return DrainState::Deadline;
        }
        if (taken >= maxPerCall) return DrainState::Pending;
        DWORD available = 0;
        if (!PeekNamedPipe(pipe, nullptr, 0, nullptr, &available, nullptr)) {
            const DWORD error = GetLastError();
            if (error == ERROR_BROKEN_PIPE) return DrainState::Closed;
            result.readError = error != ERROR_SUCCESS ? error : ERROR_GEN_FAILURE;
            return DrainState::Failed;
        }
        if (available == 0) return DrainState::Pending;
        char buffer[4096];
        size_t want = available < sizeof(buffer) ? available : sizeof(buffer);
        if (want > maxPerCall - taken) want = maxPerCall - taken;
        DWORD read = 0;
        if (!ReadFile(pipe, buffer, static_cast<DWORD>(want), &read, nullptr)) {
            const DWORD error = GetLastError();
            if (error == ERROR_BROKEN_PIPE) return DrainState::Closed;
            result.readError = error != ERROR_SUCCESS ? error : ERROR_GEN_FAILURE;
            return DrainState::Failed;
        }
        if (read == 0) return DrainState::Pending;
        taken += read;
        // Read on beyond maxBytes, so that a program printing more never blocks on a full pipe.
        const size_t room = result.output.size() < maxBytes ? maxBytes - result.output.size() : 0;
        if (read > room) result.truncated = true;
        result.output.append(buffer, read < room ? read : room);
    }
}

}  // namespace installx_process

// Starts `commandLine` exactly as given (no environment expansion), without a window, with stdin
// on NUL and stdout and stderr on one pipe, in a job object so that the program and anything it
// starts end together. Everything happens within timeoutMs of the start: waiting for the program,
// reading the pipe, and reading what is left in it once the program has exited and the job (with
// anything the program left running) has been ended. When the time is up the program is ended and
// the result says timedOut and WAIT_TIMEOUT.
inline ProcessOutputResult runProcessCaptureOutput(const std::wstring& commandLine, DWORD timeoutMs,
                                                   size_t maxBytes = 64 * 1024)
{
    using installx_process::DrainState;
    using installx_process::ScopedHandle;
    using installx_process::drainPipe;
    ProcessOutputResult result;
    if (commandLine.empty()) {
        result.error = ERROR_INVALID_PARAMETER;
        return result;
    }

    SECURITY_ATTRIBUTES inherit = {sizeof(inherit), nullptr, TRUE};
    HANDLE readEnd = nullptr;
    HANDLE writeEnd = nullptr;
    if (!CreatePipe(&readEnd, &writeEnd, &inherit, 0)) {
        result.error = GetLastError();
        return result;
    }
    ScopedHandle reader(readEnd);
    ScopedHandle writer(writeEnd);
    if (!SetHandleInformation(reader.handle, HANDLE_FLAG_INHERIT, 0)) {
        result.error = GetLastError();
        return result;
    }
    ScopedHandle nul(CreateFileW(L"NUL", GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, &inherit,
                                 OPEN_EXISTING, 0, nullptr));
    if (!nul.valid()) {
        result.error = GetLastError();
        return result;
    }

    // Only the two handles meant for the child are inherited, not every inheritable handle the
    // installer happens to hold.
    HANDLE inherited[2] = {nul.handle, writer.handle};
    SIZE_T attrSize = 0;
    InitializeProcThreadAttributeList(nullptr, 1, 0, &attrSize);
    std::vector<BYTE> attrBuffer(attrSize);
    auto attrList = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(attrBuffer.data());
    if (!InitializeProcThreadAttributeList(attrList, 1, 0, &attrSize)) {
        result.error = GetLastError();
        return result;
    }
    struct AttrListGuard {
        LPPROC_THREAD_ATTRIBUTE_LIST list;
        ~AttrListGuard() { DeleteProcThreadAttributeList(list); }
    } attrGuard{attrList};
    if (!UpdateProcThreadAttribute(attrList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, inherited,
                                   sizeof(inherited), nullptr, nullptr)) {
        result.error = GetLastError();
        return result;
    }

    ScopedHandle job(CreateJobObjectW(nullptr, nullptr));
    if (!job.valid()) {
        result.error = GetLastError();
        return result;
    }
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits = {};
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    if (!SetInformationJobObject(job.handle, JobObjectExtendedLimitInformation, &limits, sizeof(limits))) {
        result.error = GetLastError();
        return result;
    }

    STARTUPINFOEXW si = {};
    si.StartupInfo.cb = sizeof(si);
    si.StartupInfo.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
    si.StartupInfo.wShowWindow = SW_HIDE;
    si.StartupInfo.hStdInput = nul.handle;
    si.StartupInfo.hStdOutput = writer.handle;
    si.StartupInfo.hStdError = writer.handle;
    si.lpAttributeList = attrList;
    PROCESS_INFORMATION pi = {};
    std::vector<wchar_t> mutableCommand(commandLine.begin(), commandLine.end());
    mutableCommand.push_back(L'\0');
    if (!CreateProcessW(nullptr, mutableCommand.data(), nullptr, nullptr, TRUE,
                        CREATE_SUSPENDED | CREATE_NO_WINDOW | EXTENDED_STARTUPINFO_PRESENT, nullptr,
                        nullptr, &si.StartupInfo, &pi)) {
        result.error = GetLastError();
        return result;
    }
    ScopedHandle process(pi.hProcess);
    ScopedHandle thread(pi.hThread);
    result.started = true;
    if (!AssignProcessToJobObject(job.handle, process.handle)) {
        result.error = GetLastError();
        TerminateProcess(process.handle, 1);
        WaitForSingleObject(process.handle, 5000);
        result.started = false;
        return result;
    }
    const ULONGLONG deadline = GetTickCount64() + timeoutMs;
    ResumeThread(thread.handle);
    // Our copy of the write end must go, or the pipe never reports that the child is done.
    writer.reset();
    nul.reset();

    DrainState pipe = DrainState::Pending;
    for (;;) {
        if (pipe == DrainState::Pending) pipe = drainPipe(reader.handle, result, maxBytes, deadline);
        const ULONGLONG now = GetTickCount64();
        if (pipe == DrainState::Deadline || now >= deadline) {
            result.timedOut = true;
            break;
        }
        const ULONGLONG left = deadline - now;
        const DWORD wait = WaitForSingleObject(process.handle, left < 20 ? static_cast<DWORD>(left) : 20);
        if (wait == WAIT_OBJECT_0) {
            GetExitCodeProcess(process.handle, &result.exitCode);
            result.finished = true;
            break;
        }
        if (wait != WAIT_TIMEOUT) {
            result.error = GetLastError();
            break;
        }
    }
    // Ends the program if it is still running, and anything it started: a program left behind
    // that still holds the write end of the pipe could otherwise keep it open, and keep writing.
    TerminateJobObject(job.handle, 1);
    if (!result.finished) WaitForSingleObject(process.handle, 5000);
    // What was written before that is still in the pipe: read it to its end, within the same
    // deadline (a write end held outside the job keeps the pipe open until then).
    while (pipe == DrainState::Pending) {
        pipe = drainPipe(reader.handle, result, maxBytes, deadline);
        if (pipe == DrainState::Pending) Sleep(1);
    }
    if (result.timedOut) result.error = WAIT_TIMEOUT;
    return result;
}
