#pragma once

#include <windows.h>
#include <atomic>
#include <string>

namespace installx_io {

constexpr LONGLONG kMaxTextFileBytes = 4 * 1024 * 1024;

// Reads a UTF-8 text file up to maxBytes using Win32 wide APIs so non-ASCII paths work reliably.
// On failure returns false and sets outError to the Win32 error code (ERROR_FILE_TOO_LARGE when
// the file exceeds maxBytes).
inline bool readFileTextUtf8(const std::wstring& path,
                             std::string& outContent,
                             DWORD& outError,
                             LONGLONG maxBytes = kMaxTextFileBytes)
{
    outContent.clear();
    outError = ERROR_SUCCESS;

    HANDLE file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE,
                              nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) {
        outError = GetLastError();
        return false;
    }

    LARGE_INTEGER size = {};
    if (!GetFileSizeEx(file, &size)) {
        outError = GetLastError();
        CloseHandle(file);
        return false;
    }
    if (size.QuadPart < 0 || size.QuadPart > maxBytes) {
        outError = ERROR_FILE_TOO_LARGE;
        CloseHandle(file);
        return false;
    }

    std::string content(static_cast<size_t>(size.QuadPart), '\0');
    size_t offset = 0;
    while (offset < content.size()) {
        DWORD chunk = 0;
        if (!ReadFile(file, &content[offset], static_cast<DWORD>(content.size() - offset), &chunk, nullptr)) {
            outError = GetLastError();
            CloseHandle(file);
            return false;
        }
        if (chunk == 0) break;
        offset += chunk;
    }
    CloseHandle(file);
    content.resize(offset);
    outContent.swap(content);
    return true;
}

// Atomically writes UTF-8 text to path by creating a unique temporary file in the same directory,
// flushing it to disk, closing it, and replacing path via MoveFileExW(MOVEFILE_REPLACE_EXISTING |
// MOVEFILE_WRITE_THROUGH). Cleans up the temporary file on any failure so path is never truncated
// or half-written.
inline bool writeFileTextAtomic(const std::wstring& path,
                                const char* data,
                                size_t length,
                                DWORD& outError)
{
    outError = ERROR_SUCCESS;
    if (path.empty()) {
        outError = ERROR_INVALID_PARAMETER;
        return false;
    }

    static std::atomic<unsigned long long> s_seq{ 0 };
    const DWORD pid = GetCurrentProcessId();

    std::wstring tmpPath;
    HANDLE file = INVALID_HANDLE_VALUE;
    for (int attempt = 0; attempt < 32; ++attempt) {
        unsigned long long seq = ++s_seq;
        tmpPath = path + L".tmp." + std::to_wstring(pid) + L"." + std::to_wstring(seq);
        file = CreateFileW(tmpPath.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW,
                           FILE_ATTRIBUTE_NORMAL, nullptr);
        if (file != INVALID_HANDLE_VALUE) {
            break;
        }
        DWORD err = GetLastError();
        if (err != ERROR_FILE_EXISTS) {
            outError = err;
            return false;
        }
    }
    if (file == INVALID_HANDLE_VALUE) {
        outError = ERROR_FILE_EXISTS;
        return false;
    }

    size_t offset = 0;
    while (offset < length) {
        const size_t remaining = length - offset;
        const DWORD toWrite = remaining > 0x40000000u ? 0x40000000u : static_cast<DWORD>(remaining);
        DWORD written = 0;
        if (!WriteFile(file, data + offset, toWrite, &written, nullptr) || written == 0) {
            outError = GetLastError();
            if (outError == ERROR_SUCCESS) outError = ERROR_WRITE_FAULT;
            CloseHandle(file);
            DeleteFileW(tmpPath.c_str());
            return false;
        }
        offset += written;
    }

    if (!FlushFileBuffers(file)) {
        outError = GetLastError();
        CloseHandle(file);
        DeleteFileW(tmpPath.c_str());
        return false;
    }

    if (!CloseHandle(file)) {
        outError = GetLastError();
        DeleteFileW(tmpPath.c_str());
        return false;
    }

    if (!MoveFileExW(tmpPath.c_str(), path.c_str(),
                     MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        outError = GetLastError();
        DeleteFileW(tmpPath.c_str());
        return false;
    }

    return true;
}

}  // namespace installx_io
