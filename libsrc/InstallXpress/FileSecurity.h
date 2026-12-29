#pragma once

// A directory an elevated installer puts a LocalSystem service into (installx.FilePathSecure).
//
// Below C:\ every user may create folders and files (BUILTIN\Users has "create folders" and
// "create files" there, inherited by every new folder). Left at the inherited DACL, any user could
// add a plugin or a config fragment to an installed service's directory and have it loaded as
// SYSTEM; could create the directory before the administrator installs and own it; or could put a
// junction where the installer extracts or an uninstaller deletes.

#include <windows.h>
#include <aclapi.h>
#include <sddl.h>
#include <string>
#include <vector>

#ifndef ERROR_REPARSE_POINT_ENCOUNTERED
#define ERROR_REPARSE_POINT_ENCOUNTERED 4395L
#endif

struct SecureDirectoryResult {
    bool ok = false;
    std::wstring problem;          // the path that made it refuse, empty when ok
    DWORD error = ERROR_SUCCESS;   // why: ERROR_REPARSE_POINT_ENCOUNTERED, ERROR_INVALID_OWNER, ...
};

namespace file_security {

// SYSTEM and Administrators full control, Users read & execute when usersCanRead; inherited by
// everything below, nothing inherited from above (P). Owner Administrators.
inline std::wstring securityDescriptorSddl(bool usersCanRead)
{
    std::wstring sddl = L"O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)";
    if (usersCanRead)
        sddl += L"(A;OICI;0x1200a9;;;BU)";  // FILE_GENERIC_READ | FILE_GENERIC_EXECUTE
    return sddl;
}

// Non-final staging SDDL used while locking and resetting an existing tree: adds a root-only
// non-inheritable READ_CONTROL ACE for Administrators (AceFlags == 0, no OI|CI). Children never
// inherit it, while isAclStrictlySecured() rejects any ACE lacking OI|CI, so an interrupted or
// failed run can NEVER be mistaken for a completed directory by the O(1) fast path on retry.
inline std::wstring stagingSecurityDescriptorSddl(bool usersCanRead)
{
    return securityDescriptorSddl(usersCanRead) + L"(A;;RC;;;BA)";
}

// Atomically commits the final protected DACL onto the single root directory object in O(1)
// without re-walking children (which already received the exact inherited ACEs from
// TreeResetNamedSecurityInfoW). Uses FILE_FLAG_OPEN_REPARSE_POINT so links are never followed.
inline DWORD commitRootDaclOnly(const std::wstring& path, PSECURITY_DESCRIPTOR finalDescriptor)
{
    HANDLE dir = CreateFileW(path.c_str(), WRITE_DAC,
                             FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
                             OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
                             nullptr);
    if (dir == INVALID_HANDLE_VALUE)
        return GetLastError();
    DWORD status = SetKernelObjectSecurity(dir, DACL_SECURITY_INFORMATION, finalDescriptor)
        ? ERROR_SUCCESS : GetLastError();
    CloseHandle(dir);
    return status;
}

// "C:\\a/b\\" -> "C:\\a\\b" and its prefixes {"C:\\a", "C:\\a\\b"}. Only an absolute path on a
// drive letter is accepted.
inline bool splitDrivePath(const std::wstring& path, std::wstring& normalized, std::vector<std::wstring>& prefixes)
{
    normalized = path;
    for (auto& ch : normalized)
        if (ch == L'/') ch = L'\\';
    while (normalized.size() > 3 && normalized.back() == L'\\')
        normalized.pop_back();
    if (normalized.size() < 4 || !iswalpha(normalized[0]) || normalized[1] != L':' || normalized[2] != L'\\')
        return false;
    if (normalized.find(L"\\\\", 2) != std::wstring::npos)
        return false;  // an empty component, "C:\\a\\\\b"
    prefixes.clear();
    for (size_t i = 4; i <= normalized.size(); ++i) {
        if (i == normalized.size() || normalized[i] == L'\\')
            prefixes.push_back(normalized.substr(0, i));
    }
    return true;
}

inline bool tokenUserIs(PSID sid)
{
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token))
        return false;
    BYTE buffer[sizeof(TOKEN_USER) + SECURITY_MAX_SID_SIZE];
    DWORD length = 0;
    bool same = GetTokenInformation(token, TokenUser, buffer, sizeof(buffer), &length)
        && EqualSid(sid, reinterpret_cast<TOKEN_USER*>(buffer)->User.Sid);
    CloseHandle(token);
    return same;
}

// SYSTEM, Administrators, TrustedInstaller, or the (elevated) user running the installer. A
// directory another user created is owned by that user.
inline bool isTrustedOwner(PSID owner)
{
    if (IsWellKnownSid(owner, WinLocalSystemSid) || IsWellKnownSid(owner, WinBuiltinAdministratorsSid))
        return true;
    PSID trustedInstaller = nullptr;
    if (ConvertStringSidToSidW(L"S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464", &trustedInstaller)) {
        bool same = EqualSid(owner, trustedInstaller) != FALSE;
        LocalFree(trustedInstaller);
        if (same)
            return true;
    }
    return tokenUserIs(owner);
}

inline DWORD ownerIsTrusted(const std::wstring& path, bool& trusted)
{
    PSID owner = nullptr;
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    DWORD status = GetNamedSecurityInfoW(path.c_str(), SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION,
                                         &owner, nullptr, nullptr, nullptr, &descriptor);
    if (status != ERROR_SUCCESS)
        return status;
    trusted = owner != nullptr && isTrustedOwner(owner);
    LocalFree(descriptor);
    return ERROR_SUCCESS;
}

// True when `dacl` grants ONLY SYSTEM (full), Administrators (full), and when `usersCanRead` is
// true, BUILTIN\Users (read & execute only, with no write/delete/ACL rights), all as non-inherited
// propagating (OI|CI) ACEs. Any deny ACE, unexpected SID, or Users write right returns false.
inline bool isAclStrictlySecured(PACL dacl, bool usersCanRead)
{
    if (dacl == nullptr)
        return false;
    constexpr ACCESS_MASK kWriteRights = FILE_WRITE_DATA | FILE_APPEND_DATA | FILE_WRITE_EA
        | FILE_WRITE_ATTRIBUTES | FILE_DELETE_CHILD | DELETE | WRITE_DAC | WRITE_OWNER
        | GENERIC_WRITE | GENERIC_ALL;
    constexpr ACCESS_MASK kReadExec = FILE_GENERIC_READ | FILE_GENERIC_EXECUTE;
    constexpr BYTE kInheritFlags = OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE;

    bool hasSystem = false;
    bool hasAdmins = false;
    bool hasUsers = false;

    for (DWORD i = 0; i < dacl->AceCount; ++i) {
        ACE_HEADER* header = nullptr;
        if (!GetAce(dacl, i, reinterpret_cast<void**>(&header)) || header == nullptr)
            return false;
        if (header->AceType != ACCESS_ALLOWED_ACE_TYPE)
            return false;
        if ((header->AceFlags & INHERITED_ACE) != 0)
            return false;
        if ((header->AceFlags & INHERIT_ONLY_ACE) != 0)
            return false;
        if ((header->AceFlags & kInheritFlags) != kInheritFlags)
            return false;

        auto* ace = reinterpret_cast<ACCESS_ALLOWED_ACE*>(header);
        PSID sid = &ace->SidStart;
        if (IsWellKnownSid(sid, WinLocalSystemSid)) {
            if ((ace->Mask & FILE_ALL_ACCESS) != FILE_ALL_ACCESS)
                return false;
            hasSystem = true;
        } else if (IsWellKnownSid(sid, WinBuiltinAdministratorsSid)) {
            if ((ace->Mask & FILE_ALL_ACCESS) != FILE_ALL_ACCESS)
                return false;
            hasAdmins = true;
        } else if (IsWellKnownSid(sid, WinBuiltinUsersSid)) {
            if (!usersCanRead)
                return false;
            if ((ace->Mask & kWriteRights) != 0)
                return false;
            if ((ace->Mask & kReadExec) != kReadExec)
                return false;
            hasUsers = true;
        } else {
            return false;
        }
    }
    return hasSystem && hasAdmins && (!usersCanRead || hasUsers);
}

// An open directory. While one opened with WRITE_DAC is open nobody can rename or delete it or a
// directory above it.
struct PinnedDirectory {
    HANDLE handle = INVALID_HANDLE_VALUE;
    PinnedDirectory() = default;
    PinnedDirectory(const PinnedDirectory&) = delete;
    PinnedDirectory& operator=(const PinnedDirectory&) = delete;
    ~PinnedDirectory() { if (handle != INVALID_HANDLE_VALUE) CloseHandle(handle); }
};

// Owner and DACL as the file system stores them. For an object without SE_DACL_AUTO_INHERITED, which
// everything below C:\ of Windows Server 2025 is, GetSecurityInfo guesses what it inherits, and calls
// it protected when its parent passes on an entry it lacks.
struct StoredSecurity {
    std::vector<BYTE> descriptor;
    SECURITY_DESCRIPTOR_CONTROL control = 0;
    PSID owner = nullptr;
    PACL dacl = nullptr;  // nullptr: none, everybody may do everything
};

inline DWORD readStoredSecurity(HANDLE object, StoredSecurity& stored)
{
    DWORD size = 0, revision = 0;
    BOOL present = FALSE, defaulted = FALSE;
    while (!GetKernelObjectSecurity(object, OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
                                    stored.descriptor.data(), (DWORD)stored.descriptor.size(), &size)) {
        if (GetLastError() != ERROR_INSUFFICIENT_BUFFER || size <= stored.descriptor.size())
            return GetLastError();
        stored.descriptor.resize(size);
    }
    if (!GetSecurityDescriptorControl(stored.descriptor.data(), &stored.control, &revision)
        || !GetSecurityDescriptorOwner(stored.descriptor.data(), &stored.owner, &defaulted)
        || !GetSecurityDescriptorDacl(stored.descriptor.data(), &present, &stored.dacl, &defaulted))
        return GetLastError();
    if (!present)
        stored.dacl = nullptr;
    return ERROR_SUCCESS;
}

// O(1) check that a single existing directory (not a reparse point) is already owned by
// Administrators with a protected DACL matching securityDescriptorSddl(usersCanRead).
inline bool isPathAlreadySecured(const std::wstring& path, bool usersCanRead)
{
    PinnedDirectory dir;
    dir.handle = CreateFileW(path.c_str(), READ_CONTROL | FILE_READ_ATTRIBUTES,
                             FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING,
                             FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
    BY_HANDLE_FILE_INFORMATION info{};
    if (dir.handle == INVALID_HANDLE_VALUE || !GetFileInformationByHandle(dir.handle, &info)
        || !(info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) || (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT))
        return false;
    StoredSecurity stored;
    return readStoredSecurity(dir.handle, stored) == ERROR_SUCCESS
        && (stored.control & SE_DACL_PROTECTED) != 0
        && stored.owner != nullptr
        && IsWellKnownSid(stored.owner, WinBuiltinAdministratorsSid) != FALSE
        && isAclStrictlySecured(stored.dacl, usersCanRead);
}

// O(1) check for an existing component directory and any existing private subdirectories.
// When true, no standard user can have written files or junctions under `target` since it was
// protected, so re-scanning tens of thousands of files and re-propagating ACLs is unnecessary.
inline bool isDirectoryAlreadySecured(const std::wstring& target, bool usersCanRead,
                                      const std::vector<std::wstring>& privateSubdirs)
{
    if (!isPathAlreadySecured(target, usersCanRead))
        return false;
    for (const auto& name : privateSubdirs) {
        std::wstring sub = target + L"\\" + name;
        DWORD flags = GetFileAttributesW(sub.c_str());
        if (flags == INVALID_FILE_ATTRIBUTES) {
            DWORD err = GetLastError();
            if (err == ERROR_FILE_NOT_FOUND || err == ERROR_PATH_NOT_FOUND)
                continue;
            return false;
        }
        if (!isPathAlreadySecured(sub, false))
            return false;
    }
    return true;
}

// The first entry inside dir that this installer must not take over: a reparse point (junction,
// symbolic link, mount point; ERROR_REPARSE_POINT_ENCOUNTERED), or a file or directory another
// user owns (ERROR_INVALID_OWNER). Under the inherited DACL of C:\ any user may create files in an
// existing tree, and such a file, a keelhost.d fragment say, is owned by its creator, which a
// standard user cannot change; files the installer, an administrator or the service wrote are
// not. Nothing is followed. Returns false with the entry and the error, true when there is none.
inline bool findUntrustedEntry(const std::wstring& dir, std::wstring& problem, DWORD& error)
{
    WIN32_FIND_DATAW data;
    HANDLE find = FindFirstFileW((dir + L"\\*").c_str(), &data);
    if (find == INVALID_HANDLE_VALUE) {
        error = GetLastError();
        if (error == ERROR_FILE_NOT_FOUND)
            return true;  // empty (FindFirstFile finds "." in any real directory)
        problem = dir;
        return false;
    }
    bool clean = true;
    do {
        if (wcscmp(data.cFileName, L".") == 0 || wcscmp(data.cFileName, L"..") == 0)
            continue;
        std::wstring path = dir + L"\\" + data.cFileName;
        if (data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) {
            problem = path;
            error = ERROR_REPARSE_POINT_ENCOUNTERED;
            clean = false;
            break;
        }
        bool trusted = false;
        DWORD status = ownerIsTrusted(path, trusted);
        if (status != ERROR_SUCCESS || !trusted) {
            problem = path;
            error = status != ERROR_SUCCESS ? status : ERROR_INVALID_OWNER;
            clean = false;
            break;
        }
        if (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)
            clean = findUntrustedEntry(path, problem, error);
    } while (clean && FindNextFileW(find, &data));
    FindClose(find);
    return clean;
}

inline void enablePrivilege(const wchar_t* name)
{
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &token))
        return;
    TOKEN_PRIVILEGES privileges{};
    privileges.PrivilegeCount = 1;
    privileges.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
    if (LookupPrivilegeValueW(nullptr, name, &privileges.Privileges[0].Luid))
        AdjustTokenPrivileges(token, FALSE, &privileges, 0, nullptr, nullptr);
    CloseHandle(token);
}

inline SecureDirectoryResult fail(const std::wstring& problem, DWORD error)
{
    SecureDirectoryResult result;
    result.problem = problem;
    result.error = error;
    return result;
}

}  // namespace file_security

// Deletes a directory and everything in it, read-only files included (installx.FilePathDelete).
// A reparse point (junction, directory or file symbolic link, mount point), at the top or inside,
// is removed itself and never followed: an elevated installer or uninstaller must not delete
// whatever a link someone put in its tree points at.
inline bool deleteDirectoryTree(const std::wstring& dir)
{
    DWORD flags = GetFileAttributesW(dir.c_str());
    if (flags == INVALID_FILE_ATTRIBUTES)
        return false;
    if (flags & FILE_ATTRIBUTE_REPARSE_POINT)
        return (flags & FILE_ATTRIBUTE_DIRECTORY) ? RemoveDirectoryW(dir.c_str()) != FALSE : DeleteFileW(dir.c_str()) != FALSE;
    WIN32_FIND_DATAW data;
    HANDLE find = FindFirstFileW((dir + L"\\*").c_str(), &data);
    if (find == INVALID_HANDLE_VALUE)
        return false;
    bool ok = true;
    do {
        if (wcscmp(data.cFileName, L".") == 0 || wcscmp(data.cFileName, L"..") == 0)
            continue;
        std::wstring path = dir + L"\\" + data.cFileName;
        if ((data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) && !(data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)) {
            ok = deleteDirectoryTree(path);
        } else if (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
            ok = RemoveDirectoryW(path.c_str()) != FALSE;  // a directory link: the link only
        } else {
            SetFileAttributesW(path.c_str(), FILE_ATTRIBUTE_NORMAL);
            ok = DeleteFileW(path.c_str()) != FALSE;       // a file, or a file link: the link only
        }
    } while (ok && FindNextFileW(find, &data));
    FindClose(find);
    if (!ok)
        return false;
    SetFileAttributesW(dir.c_str(), FILE_ATTRIBUTE_NORMAL);
    return RemoveDirectoryW(dir.c_str()) != FALSE;
}

// Makes path a directory only SYSTEM and Administrators can change, creating it (and missing
// parents, with the same protection) as needed. Refuses, changing nothing it did not create, when
// the path or one of its parents is a reparse point or not a directory, when one of them existed
// and another user owns it (the owner of a parent can delete or rename what is below it), or when
// the path existed and holds a reparse point or a file or directory another user owns (one planted
// while it had the inherited DACL of C:\; see findUntrustedEntry()). Otherwise Administrators
// becomes the owner of the whole tree, which gets the protected DACL of securityDescriptorSddl()
// (explicit entries removed). An existing tree is checked, then locked (a protected DACL without
// Users on its root, inherited by everything below, so no user can add or read anything), then
// checked again for what was created in between, and only then reset: a refusal of the second
// check leaves it locked. privateSubdirs (names directly below path, e.g. "Data") get the DACL
// without Users, protected, even when usersCanRead, and Users can read them at no point during the
// call.
inline SecureDirectoryResult secureDirectory(const std::wstring& path, bool usersCanRead,
                                             const std::vector<std::wstring>& privateSubdirs = {})
{
    using namespace file_security;
    std::wstring target;
    std::vector<std::wstring> prefixes;
    if (!splitDrivePath(path, target, prefixes))
        return fail(path, ERROR_BAD_PATHNAME);
    for (const auto& name : privateSubdirs) {
        if (name.empty() || name == L"." || name == L".." || name.find_first_of(L"\\/:") != std::wstring::npos)
            return fail(name, ERROR_BAD_PATHNAME);
    }

    PSECURITY_DESCRIPTOR descriptor = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(securityDescriptorSddl(usersCanRead).c_str(),
                                                             SDDL_REVISION_1, &descriptor, nullptr))
        return fail(target, GetLastError());
    struct Releaser {
        PSECURITY_DESCRIPTOR descriptor;
        ~Releaser() { LocalFree(descriptor); }
    } releaser{descriptor};

    bool existed = true;
    SECURITY_ATTRIBUTES attributes{sizeof(attributes), descriptor, FALSE};
    for (const auto& prefix : prefixes) {
        bool created = false;
        DWORD flags = GetFileAttributesW(prefix.c_str());
        if (flags == INVALID_FILE_ATTRIBUTES) {
            created = CreateDirectoryW(prefix.c_str(), &attributes) != FALSE;
            if (!created && GetLastError() != ERROR_ALREADY_EXISTS)
                return fail(prefix, GetLastError());
            flags = GetFileAttributesW(prefix.c_str());  // whatever is there now, ours or a racer's
            if (flags == INVALID_FILE_ATTRIBUTES)
                return fail(prefix, GetLastError());
        }
        if (flags & FILE_ATTRIBUTE_REPARSE_POINT)
            return fail(prefix, ERROR_REPARSE_POINT_ENCOUNTERED);
        if (!(flags & FILE_ATTRIBUTE_DIRECTORY))
            return fail(prefix, ERROR_DIRECTORY);
        if (!created) {
            bool trusted = false;
            DWORD status = ownerIsTrusted(prefix, trusted);
            if (status != ERROR_SUCCESS)
                return fail(prefix, status);
            if (!trusted)
                return fail(prefix, ERROR_INVALID_OWNER);
        }
        if (prefix == target)
            existed = !created;
    }

    if (existed && isDirectoryAlreadySecured(target, usersCanRead, privateSubdirs)) {
        SecureDirectoryResult result;
        result.ok = true;
        return result;
    }

    PSID owner = nullptr;
    PACL dacl = nullptr;
    BOOL present = FALSE, defaulted = FALSE;
    GetSecurityDescriptorOwner(descriptor, &owner, &defaulted);
    GetSecurityDescriptorDacl(descriptor, &present, &dacl, &defaulted);
    // The DACL without Users, for locking trees that hold private subdirectories.
    PSECURITY_DESCRIPTOR closedDescriptor = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(securityDescriptorSddl(false).c_str(),
                                                             SDDL_REVISION_1, &closedDescriptor, nullptr))
        return fail(target, GetLastError());
    Releaser closedReleaser{closedDescriptor};
    PACL closedDacl = nullptr;
    GetSecurityDescriptorDacl(closedDescriptor, &present, &closedDacl, &defaulted);
    auto protect = [](const std::wstring& object, PACL acl) {
        // Also propagated to every child whose DACL is not protected.
        return SetNamedSecurityInfoW(const_cast<LPWSTR>(object.c_str()), SE_FILE_OBJECT,
                                     DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
                                     nullptr, nullptr, acl, nullptr);
    };

    // Staging descriptor for locking and TreeResetNamedSecurityInfoW: carries a root-only
    // non-inheritable ACE so the root NEVER satisfies isDirectoryAlreadySecured() until the
    // entire tree reset and private-subdir protection finish cleanly and commit the final DACL.
    const bool hasPrivate = !privateSubdirs.empty();
    const bool treeAllowsUsers = usersCanRead && !hasPrivate;
    PSECURITY_DESCRIPTOR stagingDescriptor = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
            stagingSecurityDescriptorSddl(treeAllowsUsers).c_str(),
            SDDL_REVISION_1, &stagingDescriptor, nullptr))
        return fail(target, GetLastError());
    Releaser stagingReleaser{stagingDescriptor};
    PACL stagingDacl = nullptr;
    GetSecurityDescriptorDacl(stagingDescriptor, &present, &stagingDacl, &defaulted);

    if (existed) {
        std::wstring problem;
        DWORD error = ERROR_SUCCESS;
        if (!findUntrustedEntry(target, problem, error))
            return fail(problem, error);
        DWORD status = protect(target, stagingDacl);
        if (status != ERROR_SUCCESS)
            return fail(target, status);
        if (!findUntrustedEntry(target, problem, error))
            return fail(problem, error);
    }
    // Administrators may make themselves the owner of anything a member created; files the service
    // (SYSTEM) wrote need the restore privilege, which an elevated token holds.
    enablePrivilege(L"SeRestorePrivilege");        // SE_RESTORE_NAME, whatever UNICODE is
    enablePrivilege(L"SeTakeOwnershipPrivilege");  // SE_TAKE_OWNERSHIP_NAME
    // Reset ownership and strip explicit ACEs across the tree using stagingDacl (children receive
    // exact final inherited ACEs; root keeps the non-inheritable staging ACE until commit below).
    DWORD status = TreeResetNamedSecurityInfoW(const_cast<LPWSTR>(target.c_str()), SE_FILE_OBJECT,
                                               OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION
                                                   | PROTECTED_DACL_SECURITY_INFORMATION,
                                               owner, nullptr, stagingDacl, nullptr, FALSE, nullptr,
                                               ProgressInvokeNever, nullptr);
    if (status != ERROR_SUCCESS)
        return fail(target, status);
    for (const auto& name : privateSubdirs) {
        std::wstring sub = target + L"\\" + name;
        DWORD flags = GetFileAttributesW(sub.c_str());
        if (flags == INVALID_FILE_ATTRIBUTES)
            continue;  // created later below the protected root, then secured on its own
        if (!(flags & FILE_ATTRIBUTE_DIRECTORY) || (flags & FILE_ATTRIBUTE_REPARSE_POINT))
            return fail(sub, ERROR_DIRECTORY);
        status = protect(sub, closedDacl);
        if (status != ERROR_SUCCESS)
            return fail(sub, status);
    }
    if (usersCanRead && hasPrivate) {
        // Propagate Users read & execute to non-private subtrees while protected privateSubdirs
        // keep closedDacl, and simultaneously commit final `dacl` (without staging ACE) on root.
        status = protect(target, dacl);
        if (status != ERROR_SUCCESS)
            return fail(target, status);
    } else {
        // Atomically commit final `descriptor` (without staging ACE) onto root alone in O(1);
        // every child already received the exact final inherited ACEs above.
        status = commitRootDaclOnly(target, descriptor);
        if (status != ERROR_SUCCESS)
            return fail(target, status);
    }
    SecureDirectoryResult result;
    result.ok = true;
    return result;
}

namespace file_security {

// ERROR_SUCCESS when path itself is a directory, not a link, that a trusted owner has. Everything is
// read from one handle, so nobody can put a link there between two checks; a trusted owner's
// directory is not theirs to replace afterwards.
inline DWORD checkTrustedDirectory(const std::wstring& path)
{
    HANDLE dir = CreateFileW(path.c_str(), READ_CONTROL, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
                             OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
    if (dir == INVALID_HANDLE_VALUE)
        return GetLastError();
    BY_HANDLE_FILE_INFORMATION info{};
    DWORD status = GetFileInformationByHandle(dir, &info) ? ERROR_SUCCESS : GetLastError();
    if (status == ERROR_SUCCESS && (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT))
        status = ERROR_REPARSE_POINT_ENCOUNTERED;
    else if (status == ERROR_SUCCESS && !(info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY))
        status = ERROR_DIRECTORY;
    if (status == ERROR_SUCCESS) {
        PSID owner = nullptr;
        PSECURITY_DESCRIPTOR descriptor = nullptr;
        status = GetSecurityInfo(dir, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION, &owner, nullptr, nullptr, nullptr, &descriptor);
        if (status == ERROR_SUCCESS) {
            if (owner == nullptr || !isTrustedOwner(owner))
                status = ERROR_INVALID_OWNER;
            LocalFree(descriptor);
        }
    }
    CloseHandle(dir);
    return status;
}

}  // namespace file_security

// Creates path, and missing parents, with the permissions Windows gives a new directory (inherited).
// Refuses the same existing directories on the way as secureDirectory(), before creating anything.
inline SecureDirectoryResult createInheritingDirectory(const std::wstring& path)
{
    using namespace file_security;
    std::wstring target;
    std::vector<std::wstring> prefixes;
    if (!splitDrivePath(path, target, prefixes))
        return fail(path, ERROR_BAD_PATHNAME);
    for (const auto& prefix : prefixes) {
        DWORD status = checkTrustedDirectory(prefix);
        if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) {
            if (CreateDirectoryW(prefix.c_str(), nullptr))
                continue;
            status = GetLastError();
            if (status == ERROR_ALREADY_EXISTS)
                status = checkTrustedDirectory(prefix);  // someone else was faster
        }
        if (status != ERROR_SUCCESS)
            return fail(prefix, status);
    }
    SecureDirectoryResult result;
    result.ok = true;
    return result;
}

struct RestoreInheritanceResult {
    int restored = 0;       // directories that inherit their permissions again
    std::wstring problem;   // the first directory that could not be restored
    DWORD error = ERROR_SUCCESS;
};

namespace file_security {

// ERROR_SUCCESS when handle is what path names without any link on the way.
inline DWORD checkFinalPath(HANDLE handle, const std::wstring& path)
{
    std::vector<wchar_t> actual(32768), expected(32768);
    DWORD length = GetFinalPathNameByHandleW(handle, actual.data(), (DWORD)actual.size(), FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
    if (length == 0 || length >= actual.size())
        return length == 0 ? GetLastError() : ERROR_FILENAME_EXCED_RANGE;
    length = GetLongPathNameW(path.c_str(), expected.data(), (DWORD)expected.size());
    if (length == 0 || length >= expected.size())
        return length == 0 ? GetLastError() : ERROR_FILENAME_EXCED_RANGE;
    if (_wcsicmp(actual.data(), (std::wstring(L"\\\\?\\") + expected.data()).c_str()) != 0)
        return ERROR_REPARSE_POINT_ENCOUNTERED;
    return ERROR_SUCCESS;
}

// Opens path itself, never what a link there or on the way points at. Leaves pin closed when there
// is no such directory, or a file or link instead. ERROR_REPARSE_POINT_ENCOUNTERED: a link above it,
// or a SUBST drive, whose directories Windows reports under their real path. Only a handle that may
// write the DACL keeps others from renaming; a mere look must not fail because someone else can.
inline DWORD pinDirectory(const std::wstring& path, DWORD access, PinnedDirectory& pin)
{
    // Without FILE_SHARE_DELETE; that counts only for a handle with a data access right.
    const bool exclusive = (access & WRITE_DAC) != 0;
    HANDLE handle = CreateFileW(path.c_str(), exclusive ? access | FILE_LIST_DIRECTORY : access,
                                FILE_SHARE_READ | FILE_SHARE_WRITE | (exclusive ? 0 : FILE_SHARE_DELETE), nullptr,
                                OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
    if (handle == INVALID_HANDLE_VALUE) {
        DWORD error = GetLastError();
        return error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND ? ERROR_SUCCESS : error;
    }
    PinnedDirectory opened;
    opened.handle = handle;
    BY_HANDLE_FILE_INFORMATION info{};
    if (!GetFileInformationByHandle(handle, &info))
        return GetLastError();
    if (!(info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) || (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT))
        return ERROR_SUCCESS;
    DWORD status = checkFinalPath(handle, path);
    if (status != ERROR_SUCCESS)
        return status;
    pin.handle = handle;
    opened.handle = INVALID_HANDLE_VALUE;
    return ERROR_SUCCESS;
}

// True when a trusted owner has the directory and its DACL is protected and, entry by entry, one of
// sddls. A user could give a directory of their own any DACL, hence the owner.
inline DWORD hasDacl(HANDLE dir, const std::vector<std::wstring>& sddls, bool& matches)
{
    matches = false;
    StoredSecurity stored;
    DWORD status = readStoredSecurity(dir, stored);
    if (status != ERROR_SUCCESS)
        return status;
    const PACL dacl = stored.dacl;
    if (dacl != nullptr && (stored.control & SE_DACL_PROTECTED) && stored.owner != nullptr && isTrustedOwner(stored.owner)) {
        for (const auto& sddl : sddls) {
            PSECURITY_DESCRIPTOR descriptor = nullptr;
            if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl.c_str(), SDDL_REVISION_1, &descriptor, nullptr)) {
                status = GetLastError();
                break;
            }
            PACL known = nullptr;
            BOOL present = FALSE, defaulted = FALSE;
            bool same = GetSecurityDescriptorDacl(descriptor, &present, &known, &defaulted) && present && known != nullptr
                && known->AceCount == dacl->AceCount;
            for (DWORD i = 0; same && i < known->AceCount; ++i) {
                ACE_HEADER *a = nullptr, *b = nullptr;
                same = GetAce(known, i, reinterpret_cast<void**>(&a)) && GetAce(dacl, i, reinterpret_cast<void**>(&b))
                    && a->AceSize == b->AceSize && memcmp(a, b, a->AceSize) == 0;
            }
            LocalFree(descriptor);
            if (same) {
                matches = true;
                break;
            }
        }
    }
    return status;
}

// What earlier installers gave the directories restoreInheritance() is for: secureDirectory()'s
// final DACL, its staging one (left by an interrupted run), and the one of the former log hardening
// of TaiJiDataClient (log\datacollector, log\dataviewer). Not the DACLs without Users: those protect
// TaiJiDataSvc\data, or, on an interrupted TaiJiDataSvc, a data directory that only inherits it.
inline std::vector<std::wstring> restorableSddls()
{
    return {securityDescriptorSddl(true), stagingSecurityDescriptorSddl(true),
            L"O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;;0x1200ab;;;BU)(A;OIIO;0x1301bf;;;BU)"};
}

// "log\\datacollector": names below a directory, never out of it.
inline bool isRelativeSubpath(const std::wstring& path)
{
    size_t start = 0;
    for (;;) {
        size_t end = path.find_first_of(L"\\/", start);
        std::wstring part = path.substr(start, end == std::wstring::npos ? end : end - start);
        if (part.empty() || part == L"." || part == L".." || part.find(L':') != std::wstring::npos)
            return false;
        if (end == std::wstring::npos)
            return true;
        start = end + 1;
    }
}

}  // namespace file_security

// True when path is a directory with exactly the DACL secureDirectory(path, true) gives, or gave
// before it was interrupted.
inline DWORD isHardenedDirectory(const std::wstring& path, bool& hardened)
{
    using namespace file_security;
    hardened = false;
    std::wstring target;
    std::vector<std::wstring> prefixes;
    if (!splitDrivePath(path, target, prefixes))
        return ERROR_BAD_PATHNAME;
    PinnedDirectory pin;
    DWORD status = pinDirectory(target, READ_CONTROL, pin);
    if (status != ERROR_SUCCESS || pin.handle == INVALID_HANDLE_VALUE)
        return status;
    return hasDacl(pin.handle, {securityDescriptorSddl(true), stagingSecurityDescriptorSddl(true)}, hardened);
}

// Undoes the hardening earlier installers gave a directory that should not have it: path and each of
// subdirs (relative to it, parents before children) whose DACL is one of theirs inherits from its
// parent again, as does everything below it that is not protected itself. Every other directory
// keeps its permissions as they are, inherited or set by the site; so do explicit entries of the
// files and directories below. The owner stays Administrators. Links are never followed.
inline RestoreInheritanceResult restoreInheritance(const std::wstring& path, const std::vector<std::wstring>& subdirs = {})
{
    using namespace file_security;
    RestoreInheritanceResult result;
    std::wstring root;
    std::vector<std::wstring> prefixes;
    if (!splitDrivePath(path, root, prefixes)) {
        result.problem = path;
        result.error = ERROR_BAD_PATHNAME;
        return result;
    }
    std::vector<std::wstring> targets(subdirs.rbegin(), subdirs.rend());
    targets.push_back(L"");
    for (const auto& sub : targets) {
        const std::wstring candidate = sub.empty() ? root : root + L"\\" + sub;
        std::wstring target;
        const bool isRoot = &sub == &targets.back();
        DWORD status = (isRoot || isRelativeSubpath(sub)) && splitDrivePath(candidate, target, prefixes)
            ? ERROR_SUCCESS : ERROR_BAD_PATHNAME;
        PinnedDirectory pin;
        if (status == ERROR_SUCCESS)
            status = pinDirectory(target, READ_CONTROL | WRITE_DAC, pin);
        bool matches = false;
        if (status == ERROR_SUCCESS && pin.handle != INVALID_HANDLE_VALUE)
            status = hasDacl(pin.handle, restorableSddls(), matches);
        if (status == ERROR_SUCCESS && matches) {
            ACL empty{};  // no explicit entry; only what the parent passes on
            InitializeAcl(&empty, sizeof(empty), ACL_REVISION);
            status = SetSecurityInfo(pin.handle, SE_FILE_OBJECT,
                                     DACL_SECURITY_INFORMATION | UNPROTECTED_DACL_SECURITY_INFORMATION,
                                     nullptr, nullptr, &empty, nullptr);
            if (status == ERROR_SUCCESS)
                ++result.restored;
        }
        if (status != ERROR_SUCCESS && result.error == ERROR_SUCCESS) {
            result.problem = candidate;
            result.error = status;
        }
    }
    return result;
}

namespace file_security {

// Users: Modify, "(M)" of icacls. On a directory for everything below it as well.
constexpr ACCESS_MASK kUsersModify = FILE_GENERIC_READ | FILE_GENERIC_WRITE | FILE_GENERIC_EXECUTE | DELETE;

// This object alone: SetSecurityInfo would walk what is below a directory, where users may have put
// links. The entry is added beside a weaker one for Users, not merged into it, so that what is
// inherited can still be recognized. skipProtected: leave one that inherits nothing as it is, and say
// ERROR_ACCESS_DENIED.
inline DWORD grantUsersModify(HANDLE object, bool directory, bool skipProtected = false)
{
    const BYTE inherit = directory ? OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE : 0;
    StoredSecurity stored;
    DWORD status = readStoredSecurity(object, stored);
    if (status != ERROR_SUCCESS)
        return status;
    const SECURITY_DESCRIPTOR_CONTROL control = stored.control;
    if (skipProtected && (control & SE_DACL_PROTECTED))
        return ERROR_ACCESS_DENIED;
    const PACL dacl = stored.dacl;
    if (dacl == nullptr)
        return ERROR_SUCCESS;  // everybody may do everything
    DWORD position = 0;  // behind the leading entries that deny, before everything else
    bool leading = true;
    for (DWORD i = 0; i < dacl->AceCount; ++i) {
        ACCESS_ALLOWED_ACE* ace = nullptr;
        if (!GetAce(dacl, i, reinterpret_cast<void**>(&ace)))
            return GetLastError();
        if (ace->Header.AceType == ACCESS_ALLOWED_ACE_TYPE
            && (ace->Header.AceFlags & ~INHERITED_ACE) == inherit && (ace->Mask & kUsersModify) == kUsersModify
            && IsWellKnownSid(&ace->SidStart, WinBuiltinUsersSid))
            return ERROR_SUCCESS;
        const BYTE type = ace->Header.AceType;
        leading = leading && !(ace->Header.AceFlags & INHERITED_ACE)
            && (type == ACCESS_DENIED_ACE_TYPE || type == ACCESS_DENIED_OBJECT_ACE_TYPE
                || type == ACCESS_DENIED_CALLBACK_ACE_TYPE || type == ACCESS_DENIED_CALLBACK_OBJECT_ACE_TYPE);
        if (leading)
            position = i + 1;
    }
    BYTE users[SECURITY_MAX_SID_SIZE];
    DWORD size = sizeof(users);
    if (!CreateWellKnownSid(WinBuiltinUsersSid, nullptr, users, &size))
        return GetLastError();
    ACL_SIZE_INFORMATION used{};
    if (!GetAclInformation(dacl, &used, sizeof(used), AclSizeInformation))
        return GetLastError();
    const size_t total = used.AclBytesInUse + FIELD_OFFSET(ACCESS_ALLOWED_ACE, SidStart) + size;
    if (total > MAXWORD)
        return ERROR_INVALID_ACL;
    std::vector<DWORD> buffer((total + sizeof(DWORD) - 1) / sizeof(DWORD));  // aligned
    PACL extended = reinterpret_cast<PACL>(buffer.data());
    if (!InitializeAcl(extended, (DWORD)(buffer.size() * sizeof(DWORD)), dacl->AclRevision))
        return GetLastError();
    for (DWORD i = 0; i <= dacl->AceCount; ++i) {
        ACE_HEADER* ace = nullptr;
        if (i == position && !AddAccessAllowedAceEx(extended, dacl->AclRevision, inherit, kUsersModify, users))
            return GetLastError();
        if (i < dacl->AceCount && (!GetAce(dacl, i, reinterpret_cast<void**>(&ace))
                                   || !AddAce(extended, dacl->AclRevision, MAXDWORD, ace, ace->AceSize)))
            return GetLastError();
    }
    SECURITY_DESCRIPTOR descriptor;
    const SECURITY_DESCRIPTOR_CONTROL kept = SE_DACL_PROTECTED | SE_DACL_AUTO_INHERITED;
    // Without the request the file system drops SE_DACL_AUTO_INHERITED.
    const SECURITY_DESCRIPTOR_CONTROL wanted = (control & kept)
        | (control & SE_DACL_AUTO_INHERITED ? SE_DACL_AUTO_INHERIT_REQ : 0);
    if (!InitializeSecurityDescriptor(&descriptor, SECURITY_DESCRIPTOR_REVISION)
        || !SetSecurityDescriptorDacl(&descriptor, TRUE, extended, FALSE)
        || !SetSecurityDescriptorControl(&descriptor, kept | SE_DACL_AUTO_INHERIT_REQ, wanted)
        || !SetKernelObjectSecurity(object, DACL_SECURITY_INFORMATION, &descriptor))
        return GetLastError();
    return ERROR_SUCCESS;
}

// Opens the file or directory itself to change its DACL. Refuses a link, and a file with a second
// name (hard link) elsewhere, which would get the permissions too. Reading is requested and deleting
// not shared, so that neither its name nor another link to it goes away between check and change.
inline DWORD openForGrant(const std::wstring& path, bool directory, bool create, PinnedDirectory& object)
{
    object.handle = CreateFileW(path.c_str(), READ_CONTROL | WRITE_DAC | FILE_READ_ATTRIBUTES | FILE_READ_DATA,
                                FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                                create ? OPEN_ALWAYS : OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
    if (object.handle == INVALID_HANDLE_VALUE)
        return GetLastError();
    BY_HANDLE_FILE_INFORMATION info{};
    if (!GetFileInformationByHandle(object.handle, &info))
        return GetLastError();
    if (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)
        return ERROR_REPARSE_POINT_ENCOUNTERED;
    if (((info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) != directory)
        return ERROR_DIRECTORY;
    if (!directory && info.nNumberOfLinks != 1)
        return ERROR_TOO_MANY_LINKS;
    return checkFinalPath(object.handle, path);
}

// What is already in directory (open and pinned, so its path stays what it is), with everything below.
// Left out: a link or hard link a user put there, what the site protected (inherits nothing), and
// what is in use or gone by now.
inline void grantContents(const std::wstring& directory)
{
    WIN32_FIND_DATAW data;
    HANDLE find = FindFirstFileW((directory + L"\\*").c_str(), &data);
    if (find == INVALID_HANDLE_VALUE)
        return;
    do {
        const std::wstring name = data.cFileName;
        if ((data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) || name == L"." || name == L"..")
            continue;
        const bool isDirectory = (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
        PinnedDirectory entry;
        if (openForGrant(directory + L"\\" + name, isDirectory, false, entry) == ERROR_SUCCESS
            && grantUsersModify(entry.handle, isDirectory, true) == ERROR_SUCCESS && isDirectory)
            grantContents(directory + L"\\" + name);
    } while (FindNextFileW(find, &data));
    FindClose(find);
}

// Returns false with the first reparse point (junction, symlink, mount point) or unreadable
// subdirectory inside dir, without following any reparse point. Unlike findUntrustedEntry(),
// ordinary-user ownership is accepted: this is for Users-writable directories (TaiJiOPCSim)
// before an elevated archive extraction writes into them.
inline bool findReparsePoint(const std::wstring& dir, std::wstring& problem, DWORD& error)
{
    WIN32_FIND_DATAW data;
    HANDLE find = FindFirstFileW((dir + L"\\*").c_str(), &data);
    if (find == INVALID_HANDLE_VALUE) {
        error = GetLastError();
        if (error == ERROR_FILE_NOT_FOUND)
            return true;
        problem = dir;
        return false;
    }
    bool clean = true;
    do {
        if (wcscmp(data.cFileName, L".") == 0 || wcscmp(data.cFileName, L"..") == 0)
            continue;
        std::wstring path = dir + L"\\" + data.cFileName;
        if (data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) {
            problem = path;
            error = ERROR_REPARSE_POINT_ENCOUNTERED;
            clean = false;
            break;
        }
        if (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)
            clean = findReparsePoint(path, problem, error);
    } while (clean && FindNextFileW(find, &data));
    FindClose(find);
    return clean;
}

}  // namespace file_security

// Adds an entry that lets Users modify one file (its directory stays as it is, so they cannot put
// another file beside it), or one directory with everything in it. A missing one is created. Every
// other entry stays. For what a program writes next to its executable. Refuses a link, a hard linked
// file, and a parent directory that is a link or that another user owns. When rejectNestedLinks is
// true on a directory, also refuses any reparse point (junction/symlink) or unreadable subdirectory
// inside the tree before changing its DACL.
inline SecureDirectoryResult allowUsersModify(const std::wstring& path, bool directory, bool rejectNestedLinks = false)
{
    using namespace file_security;
    std::wstring target;
    std::vector<std::wstring> prefixes;
    if (!splitDrivePath(path, target, prefixes) || !isRelativeSubpath(target.substr(3)))
        return fail(path, ERROR_BAD_PATHNAME);
    for (size_t i = 0; i + 1 < prefixes.size(); ++i) {
        DWORD status = checkTrustedDirectory(prefixes[i]);
        if (status != ERROR_SUCCESS)
            return fail(prefixes[i], status);
    }
    if (directory && !CreateDirectoryW(target.c_str(), nullptr) && GetLastError() != ERROR_ALREADY_EXISTS)
        return fail(target, GetLastError());
    PinnedDirectory object;
    DWORD status = openForGrant(target, directory, !directory, object);
    if (status == ERROR_SUCCESS && directory && rejectNestedLinks) {
        std::wstring nestedProblem;
        DWORD nestedError = ERROR_SUCCESS;
        if (!findReparsePoint(target, nestedProblem, nestedError))
            return fail(nestedProblem, nestedError);
    }
    if (status == ERROR_SUCCESS)
        status = grantUsersModify(object.handle, directory);
    if (status != ERROR_SUCCESS)
        return fail(target, status);
    SecureDirectoryResult result;
    result.ok = true;
    if (directory)
        grantContents(target);
    return result;
}
