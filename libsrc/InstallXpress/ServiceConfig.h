#pragma once

// installx.ServiceSetBinaryPath: points a Windows service at another command line through the
// service control manager, character for character. The TaijiMPC6 installer moves the legacy
// HostVM service to KeelHost.exe this way, keeping its --module-dir arguments as written, e.g.
// "%SITE%\Mods": unlike `sc.exe config` run through installx.ProcessExecute, which expands %VAR%
// in the installer's own environment before sc.exe even sees the command, nothing is expanded
// here, and the service control manager expands the value in its own environment when it starts
// the service, as it did for the old command line.

#include <windows.h>
#include <climits>
#include <cstring>
#include <string>
#include <vector>

// UTF-8 to UTF-16, refusing what cannot be converted exactly: invalid UTF-8 (including encoded
// surrogates) gives ERROR_NO_UNICODE_TRANSLATION, and an embedded NUL, which would silently cut a
// NUL-terminated binary path short, ERROR_INVALID_PARAMETER.
inline DWORD utf8ToWideStrict(const char* text, size_t length, std::wstring& out)
{
    out.clear();
    if (length == 0) return ERROR_SUCCESS;
    if (text == nullptr || length > static_cast<size_t>(INT_MAX) || std::memchr(text, 0, length) != nullptr)
        return ERROR_INVALID_PARAMETER;
    const int needed = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, static_cast<int>(length), nullptr, 0);
    if (needed <= 0) {
        const DWORD error = GetLastError();
        return error != ERROR_SUCCESS ? error : ERROR_NO_UNICODE_TRANSLATION;
    }
    out.resize(static_cast<size_t>(needed));
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, static_cast<int>(length), &out[0], needed) != needed) {
        out.clear();
        return ERROR_NO_UNICODE_TRANSLATION;
    }
    return ERROR_SUCCESS;
}

namespace installx_service {

struct ScopedServiceHandle {
    SC_HANDLE handle = nullptr;
    explicit ScopedServiceHandle(SC_HANDLE h) : handle(h) {}
    ScopedServiceHandle(const ScopedServiceHandle&) = delete;
    ScopedServiceHandle& operator=(const ScopedServiceHandle&) = delete;
    ~ScopedServiceHandle()
    {
        if (handle != nullptr) CloseServiceHandle(handle);
    }
};

inline DWORD lastErrorOr(DWORD fallback)
{
    const DWORD error = GetLastError();
    return error != ERROR_SUCCESS ? error : fallback;
}

// The binary path of an open service as the service control manager stores it (not expanded).
inline DWORD queryBinaryPath(SC_HANDLE service, std::wstring& binPath)
{
    binPath.clear();
    DWORD needed = 0;
    if (!QueryServiceConfigW(service, nullptr, 0, &needed)) {
        const DWORD error = GetLastError();
        if (error != ERROR_INSUFFICIENT_BUFFER) return error != ERROR_SUCCESS ? error : ERROR_GEN_FAILURE;
    }
    std::vector<BYTE> buffer(needed != 0 ? needed : sizeof(QUERY_SERVICE_CONFIGW));
    auto config = reinterpret_cast<LPQUERY_SERVICE_CONFIGW>(buffer.data());
    if (!QueryServiceConfigW(service, config, static_cast<DWORD>(buffer.size()), &needed))
        return lastErrorOr(ERROR_GEN_FAILURE);
    if (config->lpBinaryPathName != nullptr) binPath = config->lpBinaryPathName;
    return ERROR_SUCCESS;
}

}  // namespace installx_service

// The binary path (command line) the service control manager has for service `name`, as stored.
inline DWORD queryServiceBinaryPath(const std::wstring& name, std::wstring& binPath)
{
    using installx_service::ScopedServiceHandle;
    binPath.clear();
    if (name.empty() || name.find(L'\0') != std::wstring::npos) return ERROR_INVALID_PARAMETER;
    ScopedServiceHandle manager(OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT));
    if (manager.handle == nullptr) return installx_service::lastErrorOr(ERROR_GEN_FAILURE);
    ScopedServiceHandle service(OpenServiceW(manager.handle, name.c_str(), SERVICE_QUERY_CONFIG));
    if (service.handle == nullptr) return installx_service::lastErrorOr(ERROR_GEN_FAILURE);
    return installx_service::queryBinaryPath(service.handle, binPath);
}

// Sets the binary path of service `name` to exactly `binPath` with ChangeServiceConfigW, which
// stores it as the REG_EXPAND_SZ ImagePath without expanding or reparsing anything; every other
// setting (account, start type, recovery, description, dependencies) stays. Then reads it back.
// Returns ERROR_SUCCESS only when the service control manager now has exactly `binPath`;
// otherwise ERROR_INVALID_PARAMETER for an empty name or path or one holding a NUL, the Win32
// error of the step that failed (ERROR_SERVICE_DOES_NOT_EXIST, ERROR_ACCESS_DENIED,
// ERROR_SERVICE_MARKED_FOR_DELETE, ...), or ERROR_INVALID_DATA when it reads back differently.
inline DWORD setServiceBinaryPath(const std::wstring& name, const std::wstring& binPath)
{
    using installx_service::ScopedServiceHandle;
    if (name.empty() || name.find(L'\0') != std::wstring::npos || binPath.empty()
        || binPath.find(L'\0') != std::wstring::npos)
        return ERROR_INVALID_PARAMETER;
    ScopedServiceHandle manager(OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT));
    if (manager.handle == nullptr) return installx_service::lastErrorOr(ERROR_GEN_FAILURE);
    ScopedServiceHandle service(OpenServiceW(manager.handle, name.c_str(), SERVICE_CHANGE_CONFIG | SERVICE_QUERY_CONFIG));
    if (service.handle == nullptr) return installx_service::lastErrorOr(ERROR_GEN_FAILURE);
    if (!ChangeServiceConfigW(service.handle, SERVICE_NO_CHANGE, SERVICE_NO_CHANGE, SERVICE_NO_CHANGE, binPath.c_str(),
                              nullptr, nullptr, nullptr, nullptr, nullptr, nullptr))
        return installx_service::lastErrorOr(ERROR_GEN_FAILURE);
    std::wstring stored;
    const DWORD error = installx_service::queryBinaryPath(service.handle, stored);
    if (error != ERROR_SUCCESS) return error;
    return stored == binPath ? ERROR_SUCCESS : ERROR_INVALID_DATA;
}
