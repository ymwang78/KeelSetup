#pragma once

// Runs a program and collects what it prints, as the Lua API (installx.ProcessCaptureOutput) does,
// e.g. `"<dir>\KeelHost.exe" version`, which prints the host version the module manifests'
// min_host is compared with and exits without starting anything.

#include <windows.h>
#include <string>
#include <vector>

struct ProcessOutputResult {
    bool started = false;    // the process was created
    bool finished = false;   // it exited within the time allowed; exitCode is its exit code
    DWORD exitCode = 0;
    DWORD error = ERROR_SUCCESS;  // why it was not started, or WAIT_TIMEOUT when it did not finish
    std::string output;      // what it wrote to stdout and stderr, at most maxBytes of it
    bool truncated = false;  // it wrote more than maxBytes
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

// Appends what the pipe holds right now without blocking; false once the writer has gone.
inline bool drainPipe(HANDLE pipe, ProcessOutputResult& result, size_t maxBytes)
{
    for (;;) {
        DWORD available = 0;
        if (!PeekNamedPipe(pipe, nullptr, 0, nullptr, &available, nullptr)) {
            return false;  // ERROR_BROKEN_PIPE: every write end is closed
        }
        if (available == 0) return true;
        char buffer[4096];
        DWORD read = 0;
        const DWORD want = available < sizeof(buffer) ? available : static_cast<DWORD>(sizeof(buffer));
        if (!ReadFile(pipe, buffer, want, &read, nullptr)) return false;
        if (read == 0) return true;
        // Read on beyond maxBytes, so that a program printing more never blocks on a full pipe.
        const size_t room = result.output.size() < maxBytes ? maxBytes - result.output.size() : 0;
        if (read > room) result.truncated = true;
        result.output.append(buffer, read < room ? read : room);
    }
}

}  // namespace installx_process

// Starts `commandLine` exactly as given (no environment expansion), without a window, with stdin
// on NUL and stdout and stderr on one pipe, in a job object so that the program and anything it
// starts end together. Waits at most timeoutMs for it to exit; past that it is terminated and the
// result says WAIT_TIMEOUT.
inline ProcessOutputResult runProcessCaptureOutput(const std::wstring& commandLine, DWORD timeoutMs,
                                                   size_t maxBytes = 64 * 1024)
{
    using installx_process::ScopedHandle;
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
    ResumeThread(thread.handle);
    // Our copy of the write end must go, or the pipe never reports that the child is done.
    writer.reset();
    nul.reset();

    const ULONGLONG deadline = GetTickCount64() + timeoutMs;
    bool open = true;
    for (;;) {
        if (open) open = installx_process::drainPipe(reader.handle, result, maxBytes);
        const DWORD wait = WaitForSingleObject(process.handle, 20);
        if (wait == WAIT_OBJECT_0) {
            if (open) installx_process::drainPipe(reader.handle, result, maxBytes);
            GetExitCodeProcess(process.handle, &result.exitCode);
            result.finished = true;
            break;
        }
        if (wait != WAIT_TIMEOUT) {
            result.error = GetLastError();
            break;
        }
        if (GetTickCount64() >= deadline) {
            result.error = WAIT_TIMEOUT;
            break;
        }
    }
    // Ends the program if it is still running and anything it started (also when it has exited).
    TerminateJobObject(job.handle, 1);
    if (!result.finished) WaitForSingleObject(process.handle, 5000);
    return result;
}
