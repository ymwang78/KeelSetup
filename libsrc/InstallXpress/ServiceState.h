#pragma once

// installx.ServiceState: the current state of a Windows service as the Lua API reports it.

#include <windows.h>
#include <string>

struct ServiceStateResult {
    enum Kind { Known, Absent, Unknown };
    Kind kind = Unknown;
    const char* state = nullptr;   // Known: "running", "stopped", "start_pending", ...
    DWORD error = 0;               // Unknown: the Win32 error of the failed query
};

// The name of a SERVICE_STATUS dwCurrentState, nullptr for a value Windows does not define.
inline const char* serviceStateName(DWORD currentState)
{
    switch (currentState) {
    case SERVICE_RUNNING: return "running";
    case SERVICE_STOPPED: return "stopped";
    case SERVICE_START_PENDING: return "start_pending";
    case SERVICE_STOP_PENDING: return "stop_pending";
    case SERVICE_CONTINUE_PENDING: return "continue_pending";
    case SERVICE_PAUSE_PENDING: return "pause_pending";
    case SERVICE_PAUSED: return "paused";
    default: return nullptr;
    }
}

// A query that failed with `error`: Unknown, never stopped or absent. An error of 0 (a call that
// failed without saying why) still reads as a failure.
inline ServiceStateResult serviceStateFromError(DWORD error)
{
    ServiceStateResult result;
    result.kind = ServiceStateResult::Unknown;
    result.error = error != ERROR_SUCCESS ? error : ERROR_GEN_FAILURE;
    return result;
}

// OpenService failed with `error`. Only ERROR_SERVICE_DOES_NOT_EXIST means there is no such
// service; any other error (access denied, an invalid name, a service control manager that does
// not answer) leaves the state unknown.
inline ServiceStateResult serviceStateFromOpenError(DWORD error)
{
    if (error == ERROR_SERVICE_DOES_NOT_EXIST) {
        ServiceStateResult result;
        result.kind = ServiceStateResult::Absent;
        return result;
    }
    return serviceStateFromError(error);
}

// QueryServiceStatusEx reported `currentState`; a value Windows does not define is unknown.
inline ServiceStateResult serviceStateFromStatus(DWORD currentState)
{
    const char* name = serviceStateName(currentState);
    if (name == nullptr)
        return serviceStateFromError(ERROR_INVALID_DATA);
    ServiceStateResult result;
    result.kind = ServiceStateResult::Known;
    result.state = name;
    return result;
}

// Asks the service control manager for the state of service `name`.
inline ServiceStateResult queryServiceState(const std::wstring& name)
{
    SC_HANDLE manager = OpenSCManagerW(NULL, NULL, SC_MANAGER_CONNECT);
    if (manager == NULL)
        return serviceStateFromError(GetLastError());
    SC_HANDLE service = OpenServiceW(manager, name.c_str(), SERVICE_QUERY_STATUS);
    if (service == NULL) {
        DWORD error = GetLastError();
        CloseServiceHandle(manager);
        return serviceStateFromOpenError(error);
    }
    SERVICE_STATUS_PROCESS status{};
    DWORD needed = 0;
    ServiceStateResult result;
    if (QueryServiceStatusEx(service, SC_STATUS_PROCESS_INFO, reinterpret_cast<LPBYTE>(&status), sizeof(status), &needed))
        result = serviceStateFromStatus(status.dwCurrentState);
    else
        result = serviceStateFromError(GetLastError());
    CloseServiceHandle(service);
    CloseServiceHandle(manager);
    return result;
}
