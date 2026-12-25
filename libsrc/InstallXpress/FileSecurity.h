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

// O(1) check that a single existing directory (not a reparse point) is already owned by
// Administrators with a protected DACL matching securityDescriptorSddl(usersCanRead).
inline bool isPathAlreadySecured(const std::wstring& path, bool usersCanRead)
{
    DWORD flags = GetFileAttributesW(path.c_str());
    if (flags == INVALID_FILE_ATTRIBUTES || !(flags & FILE_ATTRIBUTE_DIRECTORY) || (flags & FILE_ATTRIBUTE_REPARSE_POINT))
        return false;
    PSID owner = nullptr;
    PACL dacl = nullptr;
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    DWORD status = GetNamedSecurityInfoW(path.c_str(), SE_FILE_OBJECT,
                                         OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
                                         &owner, nullptr, &dacl, nullptr, &descriptor);
    if (status != ERROR_SUCCESS || descriptor == nullptr)
        return false;
    SECURITY_DESCRIPTOR_CONTROL control = 0;
    DWORD revision = 0;
    bool ok = GetSecurityDescriptorControl(descriptor, &control, &revision) != FALSE
        && (control & SE_DACL_PROTECTED) != 0
        && owner != nullptr
        && IsWellKnownSid(owner, WinBuiltinAdministratorsSid) != FALSE
        && isAclStrictlySecured(dacl, usersCanRead);
    LocalFree(descriptor);
    return ok;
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

struct RestoreInheritanceResult {
    int restored = 0;       // directories that inherit their permissions again
    std::wstring problem;   // the first directory that could not be restored
    DWORD error = ERROR_SUCCESS;
};

namespace file_security {

// True when the directory's DACL is protected and is, entry by entry, one that an earlier installer
// wrote: secureDirectory()'s final or staging DACL (the latter left by an interrupted run), or the
// one the former log hardening of TaiJiDataClient gave log\datacollector and log\dataviewer.
inline DWORD hasInstallerDacl(const std::wstring& path, bool& matches)
{
    matches = false;
    PACL dacl = nullptr;
    PSECURITY_DESCRIPTOR current = nullptr;
    DWORD status = GetNamedSecurityInfoW(path.c_str(), SE_FILE_OBJECT, DACL_SECURITY_INFORMATION,
                                         nullptr, nullptr, &dacl, nullptr, &current);
    if (status != ERROR_SUCCESS)
        return status;
    SECURITY_DESCRIPTOR_CONTROL control = 0;
    DWORD revision = 0;
    if (dacl != nullptr && GetSecurityDescriptorControl(current, &control, &revision) && (control & SE_DACL_PROTECTED)) {
        for (const auto& sddl : {securityDescriptorSddl(true), securityDescriptorSddl(false),
                                 stagingSecurityDescriptorSddl(true), stagingSecurityDescriptorSddl(false),
                                 std::wstring(L"O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;;0x1200ab;;;BU)(A;OIIO;0x1301bf;;;BU)")}) {
            PSECURITY_DESCRIPTOR descriptor = nullptr;
            if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl.c_str(), SDDL_REVISION_1, &descriptor, nullptr)) {
                status = GetLastError();
                break;
            }
            PACL known = nullptr;
            BOOL present = FALSE, defaulted = FALSE;
            GetSecurityDescriptorDacl(descriptor, &present, &known, &defaulted);
            bool same = known->AceCount == dacl->AceCount;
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
    LocalFree(current);
    return status;
}

}  // namespace file_security

// Undoes, for a directory of a third-party component, the hardening earlier installers gave it: path
// and each of subdirs (paths relative to it, parents before children) whose DACL is one of theirs
// inherits from its parent again, as does everything below it that is not protected itself. Every
// other directory keeps its permissions as they are, inherited or set by the site; so do explicit
// entries of the files and directories below. The owner stays Administrators. A path that is, or
// leads through, a reparse point is left alone: secureDirectory() never accepted one.
inline RestoreInheritanceResult restoreInheritance(const std::wstring& path, const std::vector<std::wstring>& subdirs = {})
{
    using namespace file_security;
    RestoreInheritanceResult result;
    // Children first: while path itself is still protected, no user can put a link in the way.
    std::vector<std::wstring> targets(subdirs.rbegin(), subdirs.rend());
    for (auto& sub : targets)
        sub = path + L"\\" + sub;
    targets.push_back(path);
    for (const auto& candidate : targets) {
        std::wstring target;
        std::vector<std::wstring> prefixes;
        DWORD status = splitDrivePath(candidate, target, prefixes) ? ERROR_SUCCESS : ERROR_BAD_PATHNAME;
        bool matches = status == ERROR_SUCCESS;
        for (const auto& prefix : prefixes) {
            DWORD flags = GetFileAttributesW(prefix.c_str());
            if (flags == INVALID_FILE_ATTRIBUTES) {
                DWORD error = GetLastError();
                if (error != ERROR_FILE_NOT_FOUND && error != ERROR_PATH_NOT_FOUND)
                    status = error;
                matches = false;
                break;
            }
            if (!(flags & FILE_ATTRIBUTE_DIRECTORY) || (flags & FILE_ATTRIBUTE_REPARSE_POINT)) {
                matches = false;
                break;
            }
        }
        if (matches)
            status = hasInstallerDacl(target, matches);
        if (status == ERROR_SUCCESS && matches) {
            ACL empty{};  // no explicit entry; only what the parent passes on
            InitializeAcl(&empty, sizeof(empty), ACL_REVISION);
            status = SetNamedSecurityInfoW(const_cast<LPWSTR>(target.c_str()), SE_FILE_OBJECT,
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
