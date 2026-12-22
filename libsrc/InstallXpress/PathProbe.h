#pragma once

// Whether a path is there, as the Lua API (installx.FilePathProbe) reports it. Unlike
// installx.FilePathExists, which answers false whenever GetFileAttributes fails, it tells a path
// that is not there from one whose attributes cannot be read (access denied, a share that is
// offline, a device that is not ready, ...), which may well be there.

#include <windows.h>
#include <string>

struct PathProbeResult {
    enum Kind { Missing, File, Directory, Unknown };
    Kind kind = Unknown;
    DWORD attributes = INVALID_FILE_ATTRIBUTES;
    DWORD error = ERROR_SUCCESS;  // the GetFileAttributes error for Missing and Unknown
};

// ERROR_FILE_NOT_FOUND (the last component is not there) and ERROR_PATH_NOT_FOUND (a directory
// on the way is not there) are the only errors that say a path does not exist. Every other one,
// ERROR_ACCESS_DENIED first, leaves it open.
inline bool isPathNotFoundError(DWORD error)
{
    return error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND;
}

// The result for what GetFileAttributes returned (`attributes`) and, when that is
// INVALID_FILE_ATTRIBUTES, the error it left (`error`).
inline PathProbeResult classifyPathAttributes(DWORD attributes, DWORD error)
{
    PathProbeResult result;
    result.attributes = attributes;
    if (attributes != INVALID_FILE_ATTRIBUTES) {
        result.kind = (attributes & FILE_ATTRIBUTE_DIRECTORY) ? PathProbeResult::Directory : PathProbeResult::File;
        return result;
    }
    result.error = error;
    result.kind = isPathNotFoundError(error) ? PathProbeResult::Missing : PathProbeResult::Unknown;
    return result;
}

inline PathProbeResult probePath(const std::wstring& path)
{
    if (path.empty()) {
        return classifyPathAttributes(INVALID_FILE_ATTRIBUTES, ERROR_INVALID_NAME);
    }
    const DWORD attributes = GetFileAttributesW(path.c_str());
    return classifyPathAttributes(attributes, attributes == INVALID_FILE_ATTRIBUTES ? GetLastError() : ERROR_SUCCESS);
}
