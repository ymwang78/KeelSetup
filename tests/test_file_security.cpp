// installx.FilePathSecure: secureDirectory() in libsrc/InstallXpress/FileSecurity.h.
// Works in a scratch directory under %TEMP%, deleted afterwards. Run elevated: setting another
// owner and the protected DACL's Administrators owner need an administrator's token.
#include <gtest/gtest.h>
#include <filesystem>
#include <fstream>
#include <string>
#include "../libsrc/InstallXpress/FileSecurity.h"

namespace {

struct AceSummary {
    int total = 0;
    int explicitAces = 0;
    ACCESS_MASK users = 0, system = 0, administrators = 0, others = 0;
    bool isProtected = false;
    bool ownerIsAdministrators = false;
};

AceSummary summarize(const std::wstring& path)
{
    AceSummary summary;
    PSID owner = nullptr;
    PACL dacl = nullptr;
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    EXPECT_EQ(GetNamedSecurityInfoW(path.c_str(), SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
                                    &owner, nullptr, &dacl, nullptr, &descriptor), (DWORD)ERROR_SUCCESS);
    if (descriptor == nullptr)
        return summary;
    SECURITY_DESCRIPTOR_CONTROL control = 0;
    DWORD revision = 0;
    GetSecurityDescriptorControl(descriptor, &control, &revision);
    summary.isProtected = (control & SE_DACL_PROTECTED) != 0;
    summary.ownerIsAdministrators = IsWellKnownSid(owner, WinBuiltinAdministratorsSid) != FALSE;
    for (DWORD i = 0; dacl != nullptr && i < dacl->AceCount; ++i) {
        ACCESS_ALLOWED_ACE* ace = nullptr;
        if (!GetAce(dacl, i, reinterpret_cast<void**>(&ace)) || ace->Header.AceType != ACCESS_ALLOWED_ACE_TYPE)
            continue;
        if (ace->Header.AceFlags & INHERIT_ONLY_ACE) continue;
        ++summary.total;
        if (!(ace->Header.AceFlags & INHERITED_ACE) && !summary.isProtected)
            ++summary.explicitAces;
        PSID sid = &ace->SidStart;
        if (IsWellKnownSid(sid, WinBuiltinUsersSid)) summary.users |= ace->Mask;
        else if (IsWellKnownSid(sid, WinLocalSystemSid)) summary.system |= ace->Mask;
        else if (IsWellKnownSid(sid, WinBuiltinAdministratorsSid)) summary.administrators |= ace->Mask;
        else summary.others |= ace->Mask;
    }
    LocalFree(descriptor);
    return summary;
}

const ACCESS_MASK kWriteRights = FILE_WRITE_DATA | FILE_APPEND_DATA | FILE_WRITE_EA | FILE_WRITE_ATTRIBUTES
    | FILE_DELETE_CHILD | DELETE | WRITE_DAC | WRITE_OWNER | GENERIC_WRITE | GENERIC_ALL;

bool makeJunction(const std::wstring& link, const std::wstring& target)
{
    std::wstring command = L"cmd.exe /c mklink /J \"" + link + L"\" \"" + target + L"\" >nul";
    return _wsystem(command.c_str()) == 0;
}

void setSecurity(const std::wstring& path, const wchar_t* sddl, SECURITY_INFORMATION what)
{
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    ASSERT_TRUE(ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, SDDL_REVISION_1, &descriptor, nullptr));
    PSID owner = nullptr;
    PACL dacl = nullptr;
    BOOL present = FALSE, defaulted = FALSE;
    GetSecurityDescriptorOwner(descriptor, &owner, &defaulted);
    GetSecurityDescriptorDacl(descriptor, &present, &dacl, &defaulted);
    file_security::enablePrivilege(L"SeRestorePrivilege");
    EXPECT_EQ(SetNamedSecurityInfoW(const_cast<LPWSTR>(path.c_str()), SE_FILE_OBJECT, what, owner, nullptr, dacl, nullptr),
              (DWORD)ERROR_SUCCESS);
    LocalFree(descriptor);
}

}  // namespace

class SecureDirectoryFixture : public ::testing::Test {
protected:
    std::wstring base;
    void SetUp() override {
        wchar_t temp[MAX_PATH];
        ASSERT_NE(GetTempPathW(MAX_PATH, temp), 0u);
        base = std::wstring(temp) + L"KeelSetupFileSecurity" + std::to_wstring(GetCurrentProcessId());
        std::filesystem::remove_all(base);
        ASSERT_TRUE(CreateDirectoryW(base.c_str(), nullptr));
        base = std::filesystem::path(base).wstring();
        while (!base.empty() && base.back() == L'\\') base.pop_back();
    }
    void TearDown() override {
        // Junctions first, so that nothing is deleted through them.
        for (const wchar_t* link : {L"\\link", L"\\inside\\junction"})
            RemoveDirectoryW((base + link).c_str());
        std::error_code ignored;
        std::filesystem::remove_all(base, ignored);
    }
    void writeFile(const std::wstring& path) {
        std::filesystem::create_directories(std::filesystem::path(path).parent_path());
        std::ofstream(path) << "x";
    }
};

TEST_F(SecureDirectoryFixture, MissingDirectoriesAreCreatedProtected) {
    SecureDirectoryResult result = secureDirectory(base + L"\\a\\b", true);
    ASSERT_TRUE(result.ok) << result.error;
    for (const auto& path : {base + L"\\a", base + L"\\a\\b"}) {
        AceSummary summary = summarize(path);
        EXPECT_TRUE(summary.isProtected);
        EXPECT_TRUE(summary.ownerIsAdministrators);
        EXPECT_EQ(summary.system, (ACCESS_MASK)FILE_ALL_ACCESS);
        EXPECT_EQ(summary.administrators, (ACCESS_MASK)FILE_ALL_ACCESS);
        EXPECT_EQ(summary.users, (ACCESS_MASK)(FILE_GENERIC_READ | FILE_GENERIC_EXECUTE));
        EXPECT_EQ(summary.others, 0u);
    }
}

// A tree that existed with rights for everybody (a file someone planted keeps an explicit entry):
// afterwards Users can read, nobody but SYSTEM and Administrators can write, Administrators own it.
TEST_F(SecureDirectoryFixture, ExistingTreeLosesWriteRightsAndExplicitEntries) {
    std::wstring planted = base + L"\\tree\\keelhost.d\\900-planted.xml";
    writeFile(planted);
    setSecurity(base + L"\\tree", L"D:(A;OICI;FA;;;BU)", DACL_SECURITY_INFORMATION);
    setSecurity(planted, L"D:(A;;FA;;;WD)", DACL_SECURITY_INFORMATION);
    ASSERT_EQ(summarize(planted).others, (ACCESS_MASK)FILE_ALL_ACCESS);

    SecureDirectoryResult result = secureDirectory(base + L"\\tree", true);
    ASSERT_TRUE(result.ok) << result.error;
    for (const auto& path : {base + L"\\tree", base + L"\\tree\\keelhost.d", planted}) {
        AceSummary summary = summarize(path);
        EXPECT_TRUE(summary.ownerIsAdministrators) << path.c_str();
        EXPECT_EQ(summary.users & kWriteRights, 0u) << path.c_str();
        EXPECT_EQ(summary.others, 0u) << path.c_str();
        EXPECT_EQ(summary.explicitAces, 0) << path.c_str();
    }
}

// Data\: the instances' configs carry tokens, so not even readable by Users.
TEST_F(SecureDirectoryFixture, WithoutUsersNobodyElseHasAnEntry) {
    writeFile(base + L"\\data\\kbase01\\kbase_server.json");
    ASSERT_TRUE(secureDirectory(base + L"\\data", false).ok);
    AceSummary summary = summarize(base + L"\\data\\kbase01\\kbase_server.json");
    EXPECT_EQ(summary.users, 0u);
    EXPECT_EQ(summary.others, 0u);
    EXPECT_EQ(summary.system, (ACCESS_MASK)FILE_ALL_ACCESS);
}

// Data\ below an install path that Users may read: it ends up protected without Users, the rest
// with them; a private name must be a plain name.
TEST_F(SecureDirectoryFixture, PrivateSubdirectoryGetsNoUsersWhileTheRestDoes) {
    writeFile(base + L"\\tree\\Data\\kbase01\\kbase_server.json");
    writeFile(base + L"\\tree\\Host\\KeelHost.exe");
    setSecurity(base + L"\\tree", L"D:(A;OICI;FA;;;BU)", DACL_SECURITY_INFORMATION);
    SecureDirectoryResult result = secureDirectory(base + L"\\tree", true, {L"Data"});
    ASSERT_TRUE(result.ok) << result.error;
    AceSummary data = summarize(base + L"\\tree\\Data");
    EXPECT_TRUE(data.isProtected);
    EXPECT_EQ(data.users, 0u);
    EXPECT_EQ(summarize(base + L"\\tree\\Data\\kbase01\\kbase_server.json").users, 0u);
    EXPECT_EQ(summarize(base + L"\\tree\\Host\\KeelHost.exe").users, (ACCESS_MASK)(FILE_GENERIC_READ | FILE_GENERIC_EXECUTE));
    EXPECT_EQ(summarize(base + L"\\tree").users, (ACCESS_MASK)(FILE_GENERIC_READ | FILE_GENERIC_EXECUTE));
    EXPECT_TRUE(summarize(base + L"\\tree\\Data\\kbase01\\kbase_server.json").ownerIsAdministrators);
    for (const wchar_t* name : {L"", L"..", L"Data\\kbase01", L"C:"}) {
        SecureDirectoryResult bad = secureDirectory(base + L"\\tree", true, {name});
        EXPECT_FALSE(bad.ok) << name;
        EXPECT_EQ(bad.error, (DWORD)ERROR_BAD_PATHNAME) << name;
    }
}

// A junction on the way would make the installer extract, and start a service, somewhere else.
TEST_F(SecureDirectoryFixture, JunctionInThePathIsRefusedAndNothingIsCreatedBehindIt) {
    ASSERT_TRUE(CreateDirectoryW((base + L"\\real").c_str(), nullptr));
    ASSERT_TRUE(makeJunction(base + L"\\link", base + L"\\real"));
    SecureDirectoryResult result = secureDirectory(base + L"\\link\\KeelBase", true);
    EXPECT_FALSE(result.ok);
    EXPECT_EQ(result.error, (DWORD)ERROR_REPARSE_POINT_ENCOUNTERED);
    EXPECT_EQ(result.problem, base + L"\\link");
    EXPECT_FALSE(std::filesystem::exists(base + L"\\real\\KeelBase"));
}

TEST_F(SecureDirectoryFixture, JunctionInsideIsRefusedAndTheTreeIsLeftAsItWas) {
    ASSERT_TRUE(CreateDirectoryW((base + L"\\inside").c_str(), nullptr));
    ASSERT_TRUE(CreateDirectoryW((base + L"\\real").c_str(), nullptr));
    ASSERT_TRUE(makeJunction(base + L"\\inside\\junction", base + L"\\real"));
    SecureDirectoryResult result = secureDirectory(base + L"\\inside", true);
    EXPECT_FALSE(result.ok);
    EXPECT_EQ(result.problem, base + L"\\inside\\junction");
    EXPECT_FALSE(summarize(base + L"\\inside").isProtected);
    EXPECT_FALSE(summarize(base + L"\\real").isProtected);
}

// A directory another user created before the administrator installs (its owner can change its
// DACL back, or delete and replace what is below it) is refused, as the target or as a parent.
TEST_F(SecureDirectoryFixture, DirectoryOwnedByAnotherUserIsRefused) {
    ASSERT_TRUE(CreateDirectoryW((base + L"\\foreign").c_str(), nullptr));
    setSecurity(base + L"\\foreign", L"O:BU", OWNER_SECURITY_INFORMATION);
    SecureDirectoryResult target = secureDirectory(base + L"\\foreign", true);
    EXPECT_FALSE(target.ok);
    EXPECT_EQ(target.error, (DWORD)ERROR_INVALID_OWNER);
    SecureDirectoryResult child = secureDirectory(base + L"\\foreign\\KeelBase", true);
    EXPECT_FALSE(child.ok);
    EXPECT_EQ(child.problem, base + L"\\foreign");
    EXPECT_FALSE(std::filesystem::exists(base + L"\\foreign\\KeelBase"));
}

// An administrator's existing directory that kept the inherited DACL of C:\: a user added a
// keelhost.d fragment before the installer ran. Its owner is that user, so it is refused (named),
// and the tree is left as it was rather than taken over with the planted file in it.
TEST_F(SecureDirectoryFixture, FilePlantedByAnotherUserInsideIsRefused) {
    std::wstring planted = base + L"\\tree\\Host\\keelhost.d\\900-planted.xml";
    writeFile(planted);
    setSecurity(planted, L"O:BU", OWNER_SECURITY_INFORMATION);
    SecureDirectoryResult result = secureDirectory(base + L"\\tree", true);
    EXPECT_FALSE(result.ok);
    EXPECT_EQ(result.error, (DWORD)ERROR_INVALID_OWNER);
    EXPECT_EQ(result.problem, planted);
    EXPECT_FALSE(summarize(base + L"\\tree").isProtected);
    EXPECT_TRUE(std::filesystem::exists(planted));
    // A directory a user created is refused the same way.
    std::filesystem::remove(planted);
    ASSERT_TRUE(CreateDirectoryW((base + L"\\tree\\Host\\modules").c_str(), nullptr));
    setSecurity(base + L"\\tree\\Host\\modules", L"O:BU", OWNER_SECURITY_INFORMATION);
    result = secureDirectory(base + L"\\tree", true);
    EXPECT_FALSE(result.ok);
    EXPECT_EQ(result.problem, base + L"\\tree\\Host\\modules");
}

TEST_F(SecureDirectoryFixture, OnlyAbsoluteDrivePathsAreAccepted) {
    for (const wchar_t* path : {L"relative\\KeelBase", L"\\\\server\\share\\KeelBase", L"C:", L"C:\\", L"C:\\a\\\\b"}) {
        SecureDirectoryResult result = secureDirectory(path, true);
        EXPECT_FALSE(result.ok) << path;
        EXPECT_EQ(result.error, (DWORD)ERROR_BAD_PATHNAME) << path;
    }
}

// installx.FilePathDelete: a junction in the tree goes, what it points at stays.
TEST_F(SecureDirectoryFixture, DeleteRemovesJunctionsWithoutFollowingThem) {
    writeFile(base + L"\\real\\precious.txt");
    writeFile(base + L"\\inside\\program.exe");
    SetFileAttributesW((base + L"\\inside\\program.exe").c_str(), FILE_ATTRIBUTE_READONLY);
    ASSERT_TRUE(makeJunction(base + L"\\inside\\junction", base + L"\\real"));
    EXPECT_TRUE(deleteDirectoryTree(base + L"\\inside"));
    EXPECT_FALSE(std::filesystem::exists(base + L"\\inside"));
    EXPECT_TRUE(std::filesystem::exists(base + L"\\real\\precious.txt"));
    // A junction given as the directory itself is removed as a link too.
    ASSERT_TRUE(makeJunction(base + L"\\link", base + L"\\real"));
    EXPECT_TRUE(deleteDirectoryTree(base + L"\\link"));
    EXPECT_FALSE(std::filesystem::exists(base + L"\\link"));
    EXPECT_TRUE(std::filesystem::exists(base + L"\\real\\precious.txt"));
}

// An already-secured directory (Administrators owner, protected strict DACL, and protected private
// subdirs) hits the O(1) fast path without scanning or rewriting thousands of files inside.
TEST_F(SecureDirectoryFixture, AlreadySecuredDirectoryHitsO1FastPath) {
    writeFile(base + L"\\tree\\Data\\secret.json");
    writeFile(base + L"\\tree\\bin\\app.exe");
    ASSERT_TRUE(secureDirectory(base + L"\\tree", true, {L"Data"}).ok);
    EXPECT_TRUE(file_security::isDirectoryAlreadySecured(base + L"\\tree", true, {L"Data"}));
    EXPECT_FALSE(file_security::isDirectoryAlreadySecured(base + L"\\tree", false, {L"Data"}));

    // Second call succeeds via fast path and keeps all ACLs intact.
    SecureDirectoryResult second = secureDirectory(base + L"\\tree", true, {L"Data"});
    EXPECT_TRUE(second.ok) << second.error;
    EXPECT_EQ(summarize(base + L"\\tree\\Data").users, 0u);
    EXPECT_EQ(summarize(base + L"\\tree").users, (ACCESS_MASK)(FILE_GENERIC_READ | FILE_GENERIC_EXECUTE));
}

// If either the root DACL or a private subdir DACL is weakened (extra SID, Users write, or
// missing protection), the O(1) fast path declines and full hardening runs.
TEST_F(SecureDirectoryFixture, WeakenedRootOrPrivateSubdirBypassesFastPathAndRehardens) {
    writeFile(base + L"\\tree\\Data\\secret.json");
    ASSERT_TRUE(secureDirectory(base + L"\\tree", true, {L"Data"}).ok);
    ASSERT_TRUE(file_security::isDirectoryAlreadySecured(base + L"\\tree", true, {L"Data"}));

    // Weaken private subdir by granting Users read access.
    setSecurity(base + L"\\tree\\Data", L"D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)",
                DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION);
    EXPECT_FALSE(file_security::isDirectoryAlreadySecured(base + L"\\tree", true, {L"Data"}));
    ASSERT_TRUE(secureDirectory(base + L"\\tree", true, {L"Data"}).ok);
    EXPECT_EQ(summarize(base + L"\\tree\\Data").users, 0u);
    EXPECT_TRUE(file_security::isDirectoryAlreadySecured(base + L"\\tree", true, {L"Data"}));

    // Weaken root by granting Everyone read access.
    setSecurity(base + L"\\tree", L"D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)(A;OICI;0x1200a9;;;WD)",
                DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION);
    EXPECT_FALSE(file_security::isDirectoryAlreadySecured(base + L"\\tree", true, {L"Data"}));
    ASSERT_TRUE(secureDirectory(base + L"\\tree", true, {L"Data"}).ok);
    EXPECT_EQ(summarize(base + L"\\tree").others, 0u);
    EXPECT_TRUE(file_security::isDirectoryAlreadySecured(base + L"\\tree", true, {L"Data"}));
}

// P1 #6: If a previous secureDirectory() call failed mid-way (after locking the root with the
// staging DACL, before TreeResetNamedSecurityInfoW completed and committed the root), retrying
// MUST NOT take the O(1) fast path — for both usersCanRead=true and usersCanRead=false.
TEST_F(SecureDirectoryFixture, MidHardeningFailureNeverTriggersFastPathOnRetry) {
    for (bool usersCanRead : {true, false}) {
        std::wstring dir = base + (usersCanRead ? L"\\interrupted_rx" : L"\\interrupted_priv");
        std::wstring child = dir + L"\\sub\\planted.xml";
        writeFile(child);
        // Simulate an interrupted prior run: root already has Administrators owner + staging DACL
        // (with non-inheritable root-only ACE), while a child still holds an explicit Everyone ACE.
        setSecurity(dir, file_security::stagingSecurityDescriptorSddl(usersCanRead).c_str(),
                    OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION);
        setSecurity(child, L"D:(A;;FA;;;WD)", DACL_SECURITY_INFORMATION);
        ASSERT_EQ(summarize(child).others, (ACCESS_MASK)FILE_ALL_ACCESS);

        EXPECT_FALSE(file_security::isDirectoryAlreadySecured(dir, usersCanRead, {}));
        SecureDirectoryResult retry = secureDirectory(dir, usersCanRead);
        ASSERT_TRUE(retry.ok) << retry.error;
        EXPECT_EQ(summarize(child).others, 0u);
        EXPECT_TRUE(summarize(child).ownerIsAdministrators);
        EXPECT_TRUE(file_security::isDirectoryAlreadySecured(dir, usersCanRead, {}));

        // Simulate an interrupted prior run where an untrusted user planted a file inside:
        // retry MUST still inspect the tree and refuse it instead of taking the fast path.
        std::wstring dir2 = base + (usersCanRead ? L"\\interrupted_owner_rx" : L"\\interrupted_owner_priv");
        std::wstring foreignFile = dir2 + L"\\sub\\foreign.xml";
        writeFile(foreignFile);
        setSecurity(dir2, file_security::stagingSecurityDescriptorSddl(usersCanRead).c_str(),
                    OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION);
        setSecurity(foreignFile, L"O:BU", OWNER_SECURITY_INFORMATION);
        EXPECT_FALSE(file_security::isDirectoryAlreadySecured(dir2, usersCanRead, {}));
        SecureDirectoryResult refused = secureDirectory(dir2, usersCanRead);
        EXPECT_FALSE(refused.ok);
        EXPECT_EQ(refused.error, (DWORD)ERROR_INVALID_OWNER);
        EXPECT_EQ(refused.problem, foreignFile);
    }
}

// Fast path requires Administrators owner specifically; a SYSTEM-owned protected root falls back
// to the slow path and normalizes ownership to Administrators.
TEST_F(SecureDirectoryFixture, SystemOwnedRootBypassesFastPathAndNormalizesOwner) {
    std::wstring dir = base + L"\\sysowned";
    writeFile(dir + L"\\bin\\app.exe");
    ASSERT_TRUE(secureDirectory(dir, true).ok);
    setSecurity(dir, L"O:SY", OWNER_SECURITY_INFORMATION);
    EXPECT_FALSE(file_security::isDirectoryAlreadySecured(dir, true, {}));
    ASSERT_TRUE(secureDirectory(dir, true).ok);
    EXPECT_TRUE(summarize(dir).ownerIsAdministrators);
    EXPECT_TRUE(file_security::isDirectoryAlreadySecured(dir, true, {}));
}

TEST_F(SecureDirectoryFixture, CollectorCanRotateFilesButCannotReplaceDirectoriesOrCode) {
    const auto client = base + L"\\TaiJiDataClient";
    const auto log = client + L"\\log";
    const auto sink = log + L"\\datacollector";
    writeFile(client + L"\\config.ini");
    writeFile(sink + L"\\existing.log");
    for (int attempt = 0; attempt < 2; ++attempt) {
        auto result = prepareDataClientLogs(base);
        ASSERT_TRUE(result.ok) << result.error;
        EXPECT_TRUE(file_security::isPathAlreadySecured(client, true));
        EXPECT_TRUE(file_security::isPathAlreadySecured(log, true));
        for (const auto& dir : {sink, log + L"\\dataviewer"}) {
            const auto mask = summarize(dir).users;
            EXPECT_TRUE(mask & FILE_ADD_FILE);
            EXPECT_EQ(mask & (FILE_ADD_SUBDIRECTORY | DELETE | WRITE_DAC | WRITE_OWNER), 0u);
        }
        writeFile(sink + L"\\new.log");
        for (const auto* name : {L"\\existing.log", L"\\new.log"}) {
            auto mask = summarize(sink + name).users;
            EXPECT_TRUE(mask & FILE_WRITE_DATA);
            EXPECT_TRUE(mask & DELETE);
        }
    }
}

TEST_F(SecureDirectoryFixture, RestrictedUserCanWriteLogsOnlyAndSetupCanRunAgain) {
    const auto client = base + L"\\TaiJiDataClient";
    ASSERT_TRUE(prepareDataClientLogs(base).ok);
    HANDLE original = nullptr, restricted = nullptr;
    ASSERT_TRUE(OpenProcessToken(GetCurrentProcess(), TOKEN_DUPLICATE | TOKEN_QUERY, &original));
    BYTE buffer[SECURITY_MAX_SID_SIZE];
    DWORD size = sizeof(buffer);
    ASSERT_TRUE(CreateWellKnownSid(WinBuiltinAdministratorsSid, nullptr, buffer, &size));
    SID_AND_ATTRIBUTES disable{buffer, 0};
    BOOL created = CreateRestrictedToken(original, DISABLE_MAX_PRIVILEGE, 1, &disable, 0, nullptr,
                                         0, nullptr, &restricted);
    CloseHandle(original);
    ASSERT_TRUE(created);
    BOOL impersonated = ImpersonateLoggedOnUser(restricted);
    CloseHandle(restricted);
    ASSERT_TRUE(impersonated);
    for (const auto* name : {L"datacollector", L"dataviewer"}) {
        const auto file = client + L"\\log\\" + name + L"\\ordinary.log";
        std::ofstream output(file);
        EXPECT_TRUE(output.good()) << GetLastError();
        output << "test";
    }
    EXPECT_FALSE(std::ofstream(client + L"\\code.dll").good());
    EXPECT_FALSE(CreateDirectoryW((client + L"\\log\\datacollector\\other").c_str(), nullptr));
    ASSERT_TRUE(RevertToSelf());
    ASSERT_TRUE(prepareDataClientLogs(base).ok);
}

#ifndef USE_GTEST_MAIN
int main(int argc, char** argv) {
    ::testing::InitGoogleTest(&argc, argv);
    return RUN_ALL_TESTS();
}
#endif
