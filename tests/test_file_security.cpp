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

namespace {

// What earlier installers gave TaiJiDataClient\log\datacollector and log\dataviewer.
const wchar_t* const kLogSinkSddl =
    L"D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;;0x1200ab;;;BU)(A;OIIO;0x1301bf;;;BU)";

std::wstring daclSddl(const std::wstring& path)
{
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    EXPECT_EQ(GetNamedSecurityInfoW(path.c_str(), SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, nullptr, nullptr,
                                    nullptr, nullptr, &descriptor), (DWORD)ERROR_SUCCESS);
    LPWSTR text = nullptr;
    EXPECT_TRUE(ConvertSecurityDescriptorToStringSecurityDescriptorW(descriptor, SDDL_REVISION_1,
                                                                    DACL_SECURITY_INFORMATION, &text, nullptr));
    std::wstring result = text ? text : L"";
    LocalFree(text);
    LocalFree(descriptor);
    return result;
}

}  // namespace

// The trees earlier installers hardened end up with exactly the permissions of a tree that was
// never touched, files and private subdirectories included.
TEST_F(SecureDirectoryFixture, RestoredTreesMatchUntouchedOnes) {
    // C:\ as Windows sets it up: Users read, and may add files and directories.
    // (Without CREATOR OWNER: the hardening made Administrators the owner, which stays.)
    setSecurity(base, L"D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)(A;CI;0x6;;;BU)",
                DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION);
    const std::vector<std::wstring> dirs = {L"", L"\\data", L"\\data\\base", L"\\log", L"\\log\\datacollector"};
    const std::vector<std::wstring> files = {L"\\config.ini", L"\\data\\base\\1", L"\\log\\datacollector\\a.log"};
    const auto plain = base + L"\\plain", client = base + L"\\client";
    for (const auto& root : {plain, client})
        for (const auto& file : files) writeFile(root + file);
    ASSERT_TRUE(secureDirectory(client, true, {L"private"}).ok);
    ASSERT_TRUE(secureDirectory(client + L"\\log", true).ok);
    ASSERT_TRUE(secureDirectory(client + L"\\log\\datacollector", true).ok);
    setSecurity(client + L"\\log\\datacollector", kLogSinkSddl,
                DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION);

    auto result = restoreInheritance(client + L"\\", {L"log", L"log\\datacollector", L"log\\missing"});
    EXPECT_EQ(result.error, (DWORD)ERROR_SUCCESS);
    EXPECT_EQ(result.restored, 3);
    for (const auto& list : {dirs, files})
        for (const auto& item : list) {
            EXPECT_FALSE(summarize(client + item).isProtected);
            EXPECT_EQ(daclSddl(client + item), daclSddl(plain + item)) << std::filesystem::path(item).string();
        }
    EXPECT_TRUE(summarize(client).users & FILE_ADD_FILE);
    EXPECT_EQ(restoreInheritance(client, {L"log", L"log\\datacollector"}).restored, 0);  // nothing left to do
}

// A run the installer did not finish left its staging DACL.
TEST_F(SecureDirectoryFixture, InterruptedHardeningIsRestored) {
    for (bool users : {true, false}) {
        const auto dir = base + (users ? L"\\staged1" : L"\\staged0");
        writeFile(dir + L"\\file");
        setSecurity(dir, (L"O:BA" + file_security::stagingSecurityDescriptorSddl(users).substr(4)).c_str(),
                    OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION);
        bool hardened = false;
        EXPECT_EQ(isHardenedDirectory(dir, hardened), (DWORD)ERROR_SUCCESS);
        EXPECT_EQ(hardened, users);
        // Without Users it may be all that hides a data directory: left closed.
        EXPECT_EQ(restoreInheritance(dir).restored, users ? 1 : 0);
        EXPECT_EQ(summarize(dir).isProtected, !users);
    }
}

// Permissions the site chose, protected or not, are not an installer's and stay as they are.
TEST_F(SecureDirectoryFixture, SitePermissionsAreNotRestored) {
    const auto custom = base + L"\\custom", granted = base + L"\\granted", missing = base + L"\\missing";
    writeFile(custom + L"\\file");
    writeFile(granted + L"\\file");
    setSecurity(custom, L"D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1301bf;;;BU)",
                DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION);
    setSecurity(granted, L"D:(A;OICI;0x1301bf;;;BU)", DACL_SECURITY_INFORMATION | UNPROTECTED_DACL_SECURITY_INFORMATION);
    for (const auto& dir : {custom, granted}) {
        const auto before = daclSddl(dir), file = daclSddl(dir + L"\\file");
        auto result = restoreInheritance(dir);
        EXPECT_EQ(result.restored, 0);
        EXPECT_EQ(result.error, (DWORD)ERROR_SUCCESS);
        EXPECT_EQ(daclSddl(dir), before);
        EXPECT_EQ(daclSddl(dir + L"\\file"), file);
    }
    EXPECT_EQ(restoreInheritance(missing).error, (DWORD)ERROR_SUCCESS);
    EXPECT_EQ(GetFileAttributesW(missing.c_str()), INVALID_FILE_ATTRIBUTES);
}

// A hardened directory next to a restored one, and one behind a junction, keep their protection.
TEST_F(SecureDirectoryFixture, RestoreLeavesOwnComponentsAndLinkTargets) {
    const auto own = base + L"\\TaijiHost6", vendor = base + L"\\Tools", link = base + L"\\link";
    writeFile(own + L"\\TaijiHost.exe");
    writeFile(vendor + L"\\RUS_TJC.exe");
    ASSERT_TRUE(secureDirectory(own, true).ok);
    ASSERT_TRUE(secureDirectory(vendor, true).ok);
    ASSERT_TRUE(makeJunction(link, own));
    EXPECT_EQ(restoreInheritance(link).restored, 0);
    EXPECT_EQ(restoreInheritance(vendor).restored, 1);
    EXPECT_TRUE(file_security::isPathAlreadySecured(own, true));
    EXPECT_FALSE(summarize(vendor).isProtected);
    // The link as a subdirectory, and on the way to one.
    writeFile(own + L"\\sub\\file");
    ASSERT_TRUE(secureDirectory(own + L"\\sub", true).ok);
    EXPECT_EQ(restoreInheritance(base, {L"link"}).restored, 0);
    auto through = restoreInheritance(link + L"\\sub");
    EXPECT_EQ(through.restored, 0);
    EXPECT_EQ(through.error, (DWORD)ERROR_REPARSE_POINT_ENCOUNTERED);
    EXPECT_TRUE(file_security::isPathAlreadySecured(own + L"\\sub", true));
    // Names that lead out of the directory.
    for (const wchar_t* bad : {L"..\\TaijiHost6", L"a\\..\\..\\TaijiHost6", L"", L".", L"\\x", L"x\\", L"C:"}) {
        auto refused = restoreInheritance(vendor, {bad});
        EXPECT_EQ(refused.restored, 0);
        EXPECT_EQ(refused.error, (DWORD)ERROR_BAD_PATHNAME);
    }
    EXPECT_TRUE(file_security::isPathAlreadySecured(own, true));
}

// Opening a hardened root to its vendor directories leaves what is protected itself protected:
// our components, and the data directory Users cannot read. Explicit entries below stay.
TEST_F(SecureDirectoryFixture, RestoredRootKeepsProtectedDirectories) {
    setSecurity(base, L"D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)(A;CI;0x6;;;BU)",
                DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION);
    const auto root = base + L"\\root", own = root + L"\\Common", svc = root + L"\\TaiJiDataSvc";
    ASSERT_TRUE(secureDirectory(root, true).ok);
    writeFile(own + L"\\a.dll");
    writeFile(svc + L"\\bin\\pg_ctl.exe");
    writeFile(svc + L"\\data\\pg_hba.conf");
    writeFile(svc + L"\\site.txt");
    ASSERT_TRUE(secureDirectory(own, true).ok);
    ASSERT_TRUE(secureDirectory(svc, true, {L"data"}).ok);
    setSecurity(svc + L"\\site.txt", L"D:(A;;FA;;;WD)", DACL_SECURITY_INFORMATION | UNPROTECTED_DACL_SECURITY_INFORMATION);
    bool hardened = false;
    EXPECT_EQ(isHardenedDirectory(root, hardened), (DWORD)ERROR_SUCCESS);
    EXPECT_TRUE(hardened);
    EXPECT_EQ(isHardenedDirectory(svc + L"\\data", hardened), (DWORD)ERROR_SUCCESS);
    EXPECT_FALSE(hardened);
    const auto ownBefore = daclSddl(own + L"\\a.dll");
    EXPECT_EQ(restoreInheritance(root).restored, 1);
    EXPECT_EQ(restoreInheritance(svc).restored, 1);
    EXPECT_EQ(isHardenedDirectory(root, hardened), (DWORD)ERROR_SUCCESS);
    EXPECT_FALSE(hardened);
    EXPECT_TRUE(summarize(svc + L"\\bin").users & FILE_ADD_FILE);
    EXPECT_EQ(summarize(svc + L"\\site.txt").others, (ACCESS_MASK)FILE_ALL_ACCESS);
    EXPECT_TRUE(file_security::isPathAlreadySecured(own, true));
    EXPECT_EQ(daclSddl(own + L"\\a.dll"), ownBefore);
    EXPECT_TRUE(file_security::isPathAlreadySecured(svc + L"\\data", false));
    EXPECT_EQ(summarize(svc + L"\\data\\pg_hba.conf").users, 0u);
}

// What that means for an ordinary user: they can add files to a restored vendor directory, but
// neither read the data directory nor, as on Windows Server, change what the installer extracted.
HANDLE ordinaryUser()
{
    HANDLE original = nullptr, restricted = nullptr;
    EXPECT_TRUE(OpenProcessToken(GetCurrentProcess(), TOKEN_DUPLICATE | TOKEN_QUERY, &original));
    BYTE buffer[SECURITY_MAX_SID_SIZE];
    DWORD size = sizeof(buffer);
    EXPECT_TRUE(CreateWellKnownSid(WinBuiltinAdministratorsSid, nullptr, buffer, &size));
    SID_AND_ATTRIBUTES disable{buffer, 0};
    EXPECT_TRUE(CreateRestrictedToken(original, DISABLE_MAX_PRIVILEGE, 1, &disable, 0, nullptr, 0, nullptr, &restricted));
    CloseHandle(original);
    return restricted;
}

// TaiJiMPC5 of a hardened installation: its user may save the .ini and write logs, nothing else.
TEST_F(SecureDirectoryFixture, UsersModifyOnlyWhatIsAllowed) {
    const auto dir = base + L"\\TaiJiMPC5";
    writeFile(dir + L"\\TaiJiMPC.exe");
    writeFile(dir + L"\\TaiJiMPC.ini");
    writeFile(dir + L"\\log\\old.log");
    ASSERT_TRUE(secureDirectory(dir, true).ok);
    const auto before = daclSddl(dir);
    for (int run = 0; run < 2; ++run) {
        ASSERT_TRUE(allowUsersModify(dir + L"\\TaiJiMPC.ini", false).ok);
        ASSERT_TRUE(allowUsersModify(dir + L"\\log", true).ok);
    }
    EXPECT_EQ(daclSddl(dir), before);
    EXPECT_EQ(summarize(dir + L"\\TaiJiMPC.ini").total, 4);  // the second run adds nothing
    EXPECT_EQ(summarize(dir + L"\\log").total, 4);
    HANDLE user = ordinaryUser();
    auto canOpen = [&](const std::wstring& name, DWORD access, DWORD disposition) {
        if (!ImpersonateLoggedOnUser(user)) return false;
        HANDLE file = CreateFileW((dir + name).c_str(), access, FILE_SHARE_READ, nullptr, disposition, 0, nullptr);
        BOOL saved = TRUE;
        if (file != INVALID_HANDLE_VALUE) CloseHandle(file);
        if (name == L"\\TaiJiMPC.ini")
            saved = WritePrivateProfileStringW(L"Multi-Language", L"Language", L"CHINESE", (dir + name).c_str());
        RevertToSelf();
        return file != INVALID_HANDLE_VALUE && saved;
    };
    EXPECT_TRUE(canOpen(L"\\TaiJiMPC.ini", GENERIC_READ | GENERIC_WRITE, OPEN_EXISTING));
    EXPECT_TRUE(canOpen(L"\\log\\new.log", GENERIC_WRITE, CREATE_NEW));
    EXPECT_TRUE(canOpen(L"\\log\\old.log", GENERIC_WRITE | DELETE, OPEN_EXISTING));
    EXPECT_FALSE(canOpen(L"\\version.dll", GENERIC_WRITE, CREATE_NEW));
    EXPECT_FALSE(canOpen(L"\\TaiJiMPC.exe", GENERIC_WRITE, OPEN_EXISTING));
    CloseHandle(user);
    // Hardening again keeps it: the directory itself is unchanged.
    ASSERT_TRUE(secureDirectory(dir, true).ok);
    EXPECT_NE(summarize(dir + L"\\TaiJiMPC.ini").users & FILE_WRITE_DATA, 0u);
}

TEST_F(SecureDirectoryFixture, MissingWritableItemsAreCreated) {
    const auto dir = base + L"\\TaiJiMPC5";
    ASSERT_TRUE(secureDirectory(dir, true).ok);
    ASSERT_TRUE(allowUsersModify(dir + L"\\TaiJiMPC.ini", false).ok);
    ASSERT_TRUE(allowUsersModify(dir + L"\\log", true).ok);
    for (const wchar_t* name : {L"\\TaiJiMPC.ini", L"\\log"}) {
        AceSummary summary = summarize(dir + name);
        EXPECT_EQ(summary.users, file_security::kUsersModify);
        EXPECT_EQ(summary.system, (ACCESS_MASK)FILE_ALL_ACCESS);
        EXPECT_EQ(summary.others, 0u);
        EXPECT_FALSE(summary.isProtected);
    }
}

TEST_F(SecureDirectoryFixture, AllowingUsersRefusesOtherPaths) {
    const auto dir = base + L"\\TaiJiMPC5";
    writeFile(dir + L"\\TaiJiMPC.ini");
    ASSERT_TRUE(secureDirectory(dir, true).ok);
    const auto before = daclSddl(dir);
    EXPECT_EQ(allowUsersModify(dir, false).error, (DWORD)ERROR_DIRECTORY);
    EXPECT_EQ(allowUsersModify(dir + L"\\TaiJiMPC.ini", true).error, (DWORD)ERROR_DIRECTORY);
    for (const auto& path : {std::wstring(L"C:\\"), dir + L"\\.", dir + L"\\..\\TaiJiMPC5", dir + L"\\a:b"})
        EXPECT_EQ(allowUsersModify(path, true).error, (DWORD)ERROR_BAD_PATHNAME);
    EXPECT_EQ(daclSddl(dir), before);
    setSecurity(dir, L"O:BU", OWNER_SECURITY_INFORMATION);
    EXPECT_EQ(allowUsersModify(dir + L"\\TaiJiMPC.ini", false).error, (DWORD)ERROR_INVALID_OWNER);
}

// The directory goes on inheriting, and the new entry stands before the inherited ones.
TEST_F(SecureDirectoryFixture, AllowedDirectoryKeepsInheriting) {
    const auto dir = base + L"\\TaiJiMPC5", log = dir + L"\\log";
    ASSERT_TRUE(secureDirectory(dir, true).ok);
    ASSERT_TRUE(CreateDirectoryW(log.c_str(), nullptr));
    setSecurity(log, L"D:", DACL_SECURITY_INFORMATION | UNPROTECTED_DACL_SECURITY_INFORMATION);
    const auto inherited = daclSddl(log);
    ASSERT_EQ(inherited.find(L"D:AI("), 0u);
    ASSERT_TRUE(allowUsersModify(log, true).ok);
    EXPECT_EQ(daclSddl(log), L"D:AI(A;OICI;0x1301bf;;;BU)" + inherited.substr(4));
}

// Users can put links into a directory they may modify; no permissions reach what those point at.
TEST_F(SecureDirectoryFixture, AllowingUsersNeverFollowsLinks) {
    const auto secret = base + L"\\secret", log = base + L"\\inside";
    writeFile(secret + L"\\file");
    ASSERT_TRUE(secureDirectory(secret, true).ok);
    const auto before = daclSddl(secret), fileBefore = daclSddl(secret + L"\\file");
    ASSERT_TRUE(CreateDirectoryW(log.c_str(), nullptr));
    ASSERT_TRUE(makeJunction(log + L"\\junction", secret));
    ASSERT_TRUE(CreateHardLinkW((log + L"\\hard").c_str(), (secret + L"\\file").c_str(), nullptr));
    EXPECT_TRUE(allowUsersModify(log, true).ok);
    EXPECT_EQ(allowUsersModify(log + L"\\hard", false).error, (DWORD)ERROR_TOO_MANY_LINKS);
    EXPECT_EQ(allowUsersModify(log + L"\\junction", true).error, (DWORD)ERROR_REPARSE_POINT_ENCOUNTERED);
    EXPECT_EQ(allowUsersModify(log + L"\\junction\\file", false).error, (DWORD)ERROR_REPARSE_POINT_ENCOUNTERED);
    EXPECT_EQ(allowUsersModify(secret + L"\\file", true).error, (DWORD)ERROR_DIRECTORY);
    EXPECT_EQ(daclSddl(secret), before);
    EXPECT_EQ(daclSddl(secret + L"\\file"), fileBefore);
}

// TaiJiMPC_Projects as an earlier installer hardened it, with projects an administrator made.
TEST_F(SecureDirectoryFixture, HardenedProjectsBecomeModifiable) {
    const auto dir = base + L"\\TaiJiMPC_Projects", secret = base + L"\\secret", site = dir + L"\\site";
    writeFile(dir + L"\\subvm.db");
    writeFile(dir + L"\\p1\\py\\main.py");
    writeFile(site + L"\\keep.txt");
    writeFile(secret + L"\\file");
    ASSERT_TRUE(secureDirectory(secret, true).ok);
    ASSERT_TRUE(secureDirectory(dir, true).ok);
    ASSERT_TRUE(secureDirectory(site, true).ok);  // protected itself: the site's own decision
    ASSERT_TRUE(makeJunction(dir + L"\\p1\\junction", secret));
    const auto siteBefore = daclSddl(site), keepBefore = daclSddl(site + L"\\keep.txt"), secretBefore = daclSddl(secret + L"\\file");
    EXPECT_EQ(restoreInheritance(dir).restored, 1);
    ASSERT_TRUE(CreateHardLinkW((dir + L"\\p1\\hard").c_str(), (secret + L"\\file").c_str(), nullptr));
    ASSERT_TRUE(allowUsersModify(dir, true).ok);
    const auto once = daclSddl(dir + L"\\p1") + daclSddl(dir + L"\\p1\\py\\main.py");
    ASSERT_TRUE(allowUsersModify(dir, true).ok);
    EXPECT_EQ(daclSddl(dir + L"\\p1") + daclSddl(dir + L"\\p1\\py\\main.py"), once);
    EXPECT_FALSE(summarize(dir).isProtected);
    HANDLE user = ordinaryUser();
    auto canOpen = [&](const std::wstring& path, DWORD access, DWORD disposition) {
        if (!ImpersonateLoggedOnUser(user)) return false;
        HANDLE file = CreateFileW(path.c_str(), access, FILE_SHARE_READ, nullptr, disposition, 0, nullptr);
        RevertToSelf();
        if (file == INVALID_HANDLE_VALUE) return false;
        CloseHandle(file);
        return true;
    };
    EXPECT_TRUE(canOpen(dir + L"\\new.tjp", GENERIC_WRITE, CREATE_NEW));
    EXPECT_TRUE(canOpen(dir + L"\\subvm.db", GENERIC_READ | GENERIC_WRITE | DELETE, OPEN_EXISTING));
    EXPECT_TRUE(canOpen(dir + L"\\p1\\py\\main.py", GENERIC_WRITE, OPEN_EXISTING));
    EXPECT_TRUE(canOpen(dir + L"\\p1\\py\\new.py", GENERIC_WRITE, CREATE_NEW));
    EXPECT_FALSE(canOpen(site + L"\\keep.txt", GENERIC_WRITE, OPEN_EXISTING));
    EXPECT_FALSE(canOpen(secret + L"\\file", GENERIC_WRITE, OPEN_EXISTING));
    CloseHandle(user);
    EXPECT_EQ(daclSddl(site), siteBefore);
    EXPECT_EQ(daclSddl(site + L"\\keep.txt"), keepBefore);
    EXPECT_EQ(daclSddl(secret + L"\\file"), secretBefore);
    // One an ordinary user made first is taken as it is.
    const auto theirs = base + L"\\theirs";
    ASSERT_TRUE(CreateDirectoryW(theirs.c_str(), nullptr));
    setSecurity(theirs, L"O:BU", OWNER_SECURITY_INFORMATION);
    EXPECT_TRUE(allowUsersModify(theirs, true).ok);
    EXPECT_EQ(summarize(theirs).users & file_security::kUsersModify, file_security::kUsersModify);
}

// C:\ of Windows Server 2025 comes without SE_DACL_AUTO_INHERITED, and so does everything made below
// it. GetSecurityInfo then guesses what is inherited, and calls a directory protected when its parent
// passes on something it lacks, as a grant on the parent alone does for the projects in it.
TEST_F(SecureDirectoryFixture, ProjectsBelowRootWithoutAutoInherit) {
    PSECURITY_DESCRIPTOR drive = nullptr;
    ASSERT_TRUE(ConvertStringSecurityDescriptorToSecurityDescriptorW(
        L"D:(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)(A;CI;LC;;;BU)(A;CI;DC;;;BU)(A;OICIIO;GA;;;CO)",
        SDDL_REVISION_1, &drive, nullptr));
    ASSERT_TRUE(SetFileSecurityW(base.c_str(), DACL_SECURITY_INFORMATION, drive));  // as it is: nothing added
    LocalFree(drive);
    const auto dir = base + L"\\TaiJiMPC_Projects", file = dir + L"\\p1\\py\\main.py", site = dir + L"\\site";
    writeFile(file);
    writeFile(site + L"\\keep.txt");
    ASSERT_TRUE(secureDirectory(site, true).ok);  // really protected: the site's own decision
    const auto siteBefore = daclSddl(site), keepBefore = daclSddl(site + L"\\keep.txt");
    auto control = [](const std::wstring& path) {
        BYTE buffer[4096];
        DWORD size = 0, revision = 0;
        SECURITY_DESCRIPTOR_CONTROL bits = SE_DACL_PROTECTED;
        if (GetFileSecurityW(path.c_str(), DACL_SECURITY_INFORMATION, buffer, sizeof(buffer), &size))
            GetSecurityDescriptorControl(buffer, &bits, &revision);
        return bits & (SE_DACL_PROTECTED | SE_DACL_AUTO_INHERITED);
    };
    ASSERT_EQ(control(dir + L"\\p1"), 0);
    std::wstring once;
    for (int run = 0; run < 2; ++run) {
        ASSERT_TRUE(allowUsersModify(dir, true).ok);
        std::wstring now;
        for (const auto& path : {dir, dir + L"\\p1", dir + L"\\p1\\py", file}) {
            const AceSummary summary = summarize(path);
            EXPECT_EQ(summary.users & file_security::kUsersModify, file_security::kUsersModify) << run;
            EXPECT_FALSE(summary.isProtected) << run;  // Windows still sees it inherit, too
            EXPECT_EQ(control(path), 0) << run;
            now += daclSddl(path);
        }
        if (run) EXPECT_EQ(now, once);
        once = now;
    }
    EXPECT_EQ(daclSddl(site), siteBefore);
    EXPECT_EQ(daclSddl(site + L"\\keep.txt"), keepBefore);
}

// The entries of our hardening without the protection, below a parent that passes on more: Windows
// guesses "protected" again, but nothing was hardened.
TEST_F(SecureDirectoryFixture, GuessedProtectionIsNotHardening) {
    auto store = [](const std::wstring& path, const wchar_t* sddl) {
        PSECURITY_DESCRIPTOR descriptor = nullptr;
        const bool ok = ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, SDDL_REVISION_1, &descriptor, nullptr)
            && SetFileSecurityW(path.c_str(), DACL_SECURITY_INFORMATION, descriptor);
        LocalFree(descriptor);
        return ok;
    };
    const auto dir = base + L"\\Common";
    ASSERT_TRUE(CreateDirectoryW(dir.c_str(), nullptr));
    setSecurity(dir, L"O:BA", OWNER_SECURITY_INFORMATION);
    ASSERT_TRUE(store(base, L"D:(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)(A;CI;LC;;;BU)(A;CI;DC;;;BU)"));
    ASSERT_TRUE(store(dir, L"D:(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)"));
    ASSERT_TRUE(summarize(dir).isProtected);  // the guess
    EXPECT_FALSE(file_security::isPathAlreadySecured(dir, true));
    bool hardened = true;
    EXPECT_EQ(isHardenedDirectory(dir, hardened), (DWORD)ERROR_SUCCESS);
    EXPECT_FALSE(hardened);
    EXPECT_EQ(restoreInheritance(dir).restored, 0);
    ASSERT_TRUE(secureDirectory(dir, true).ok);
    EXPECT_TRUE(file_security::isPathAlreadySecured(dir, true));
    EXPECT_EQ(isHardenedDirectory(dir, hardened), (DWORD)ERROR_SUCCESS);
    EXPECT_TRUE(hardened);
}

// What denies stays in front, conditional entries too.
TEST_F(SecureDirectoryFixture, GrantStandsBehindDenials) {
    const auto dir = base + L"\\TaiJiMPC_Projects";
    ASSERT_TRUE(CreateDirectoryW(dir.c_str(), nullptr));
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    const std::wstring deny = L"(D;OICI;DC;;;BU)(XD;OICI;SD;;;BU;(Member_of {SID(BG)}))", rest = L"(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)";
    ASSERT_TRUE(ConvertStringSecurityDescriptorToSecurityDescriptorW((L"D:P" + deny + rest).c_str(), SDDL_REVISION_1, &descriptor, nullptr));
    ASSERT_TRUE(SetFileSecurityW(dir.c_str(), DACL_SECURITY_INFORMATION, descriptor));
    LocalFree(descriptor);
    ASSERT_TRUE(allowUsersModify(dir, true).ok);
    EXPECT_EQ(daclSddl(dir), L"D:P" + deny + L"(A;OICI;0x1301bf;;;BU)" + rest);
}

TEST_F(SecureDirectoryFixture, RestrictedUserAfterRestore) {
    setSecurity(base, L"D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)(A;CI;0x6;;;BU)",
                DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION);
    const auto svc = base + L"\\TaiJiDataSvc";
    writeFile(svc + L"\\config.ini");
    writeFile(svc + L"\\data\\pg_hba.conf");
    ASSERT_TRUE(secureDirectory(svc, true, {L"data"}).ok);
    HANDLE original = nullptr, restricted = nullptr;
    ASSERT_TRUE(OpenProcessToken(GetCurrentProcess(), TOKEN_DUPLICATE | TOKEN_QUERY, &original));
    BYTE buffer[SECURITY_MAX_SID_SIZE];
    DWORD size = sizeof(buffer);
    ASSERT_TRUE(CreateWellKnownSid(WinBuiltinAdministratorsSid, nullptr, buffer, &size));
    SID_AND_ATTRIBUTES disable{buffer, 0};
    BOOL created = CreateRestrictedToken(original, DISABLE_MAX_PRIVILEGE, 1, &disable, 0, nullptr, 0, nullptr, &restricted);
    CloseHandle(original);
    ASSERT_TRUE(created);
    auto canOpen = [&](const std::wstring& path, DWORD access, DWORD disposition) {
        if (!ImpersonateLoggedOnUser(restricted)) return false;
        HANDLE file = CreateFileW(path.c_str(), access, FILE_SHARE_READ, nullptr, disposition, 0, nullptr);
        RevertToSelf();
        if (file == INVALID_HANDLE_VALUE) return false;
        CloseHandle(file);
        return true;
    };
    EXPECT_FALSE(canOpen(svc + L"\\before.txt", GENERIC_WRITE, CREATE_NEW));
    EXPECT_EQ(restoreInheritance(svc).restored, 1);
    EXPECT_TRUE(canOpen(svc + L"\\after.txt", GENERIC_WRITE, CREATE_NEW));
    EXPECT_TRUE(canOpen(svc + L"\\config.ini", GENERIC_READ, OPEN_EXISTING));
    EXPECT_FALSE(canOpen(svc + L"\\config.ini", GENERIC_WRITE, OPEN_EXISTING));
    EXPECT_FALSE(canOpen(svc + L"\\data\\pg_hba.conf", GENERIC_READ, OPEN_EXISTING));
    CloseHandle(restricted);
}

// TaiJiDataClient\config.ini: the directory inherits from the root, as Windows made it or after
// earlier hardening was undone, and Users may change this one file and no other.
TEST_F(SecureDirectoryFixture, UsersModifyOneInheritingFile) {
    setSecurity(base, L"D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)(A;CI;0x6;;;BU)",
                DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION);
    HANDLE user = ordinaryUser();
    for (bool hardenedBefore : {false, true}) {
        const auto dir = base + (hardenedBefore ? L"\\upgraded" : L"\\fresh");
        const auto config = dir + L"\\config.ini", exe = dir + L"\\DataCollector.exe";
        writeFile(config);
        writeFile(exe);
        if (hardenedBefore) {
            ASSERT_TRUE(secureDirectory(dir, true).ok);
            ASSERT_EQ(restoreInheritance(dir).restored, 1);
        }
        auto canWrite = [&](const std::wstring& path) {
            if (!ImpersonateLoggedOnUser(user)) return false;
            HANDLE file = CreateFileW(path.c_str(), GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ, nullptr, CREATE_ALWAYS, 0, nullptr);
            RevertToSelf();
            if (file == INVALID_HANDLE_VALUE) return false;
            CloseHandle(file);
            return true;
        };
        EXPECT_FALSE(canWrite(config));
        const auto dirBefore = daclSddl(dir), exeBefore = daclSddl(exe), configBefore = daclSddl(config);
        const int entries = summarize(config).total;
        for (int run = 0; run < 2; ++run)
            ASSERT_TRUE(allowUsersModify(config, false).ok);
        EXPECT_EQ(summarize(config).total, entries + 1);  // the second run adds nothing
        // The same flags and inherited entries, behind the new one.
        const auto flags = configBefore.find(L'(');
        EXPECT_EQ(daclSddl(config), configBefore.substr(0, flags) + L"(A;;0x1301bf;;;BU)" + configBefore.substr(flags));
        EXPECT_EQ(daclSddl(dir), dirBefore);
        EXPECT_EQ(daclSddl(exe), exeBefore);
        EXPECT_TRUE(canWrite(config));
        EXPECT_FALSE(canWrite(exe));
    }
    CloseHandle(user);
}

// A user can copy the DACL onto a directory of their own, but not its owner.
TEST_F(SecureDirectoryFixture, HardenedLookalikeOfAnotherUserIsLeftAlone) {
    const auto dir = base + L"\\lookalike";
    ASSERT_TRUE(secureDirectory(dir, true).ok);
    setSecurity(dir, L"O:BU", OWNER_SECURITY_INFORMATION);
    EXPECT_EQ(restoreInheritance(dir).restored, 0);
    EXPECT_TRUE(summarize(dir).isProtected);
}

TEST_F(SecureDirectoryFixture, InheritingDirectoryIsCreatedOnlyBelowTrustedOnes) {
    ASSERT_TRUE(createInheritingDirectory(base + L"\\new\\root").ok);
    EXPECT_FALSE(summarize(base + L"\\new").isProtected);
    EXPECT_FALSE(summarize(base + L"\\new\\root").isProtected);
    EXPECT_TRUE(createInheritingDirectory(base + L"\\new\\root").ok);
    ASSERT_TRUE(makeJunction(base + L"\\link", base + L"\\new"));
    EXPECT_EQ(createInheritingDirectory(base + L"\\link\\x").error, (DWORD)ERROR_REPARSE_POINT_ENCOUNTERED);
    EXPECT_EQ(GetFileAttributesW((base + L"\\new\\x").c_str()), INVALID_FILE_ATTRIBUTES);
    EXPECT_EQ(createInheritingDirectory(base + L"\\link").error, (DWORD)ERROR_REPARSE_POINT_ENCOUNTERED);
    writeFile(base + L"\\file");
    EXPECT_EQ(createInheritingDirectory(base + L"\\file").error, (DWORD)ERROR_DIRECTORY);
    setSecurity(base + L"\\new", L"O:BU", OWNER_SECURITY_INFORMATION);
    EXPECT_EQ(createInheritingDirectory(base + L"\\new\\x").error, (DWORD)ERROR_INVALID_OWNER);
    EXPECT_EQ(createInheritingDirectory(base + L"\\new").error, (DWORD)ERROR_INVALID_OWNER);
    EXPECT_EQ(createInheritingDirectory(L"relative").error, (DWORD)ERROR_BAD_PATHNAME);
}

// TaiJiOPCSim: fresh Windows Server (without SE_DACL_AUTO_INHERITED) and upgrade from old
// hardened 5.3.43.48 state, verifying ordinary-user read/write/modify of admin-created .ojp/.log
// and sibling .ojp.temp, symlink/hardlink/site-protected isolation, ordinary-user pre-created dir,
// clean delete without following junctions, and preservation of other hardened/private directories.
TEST_F(SecureDirectoryFixture, OpcSimFreshUpgradeSymlinkAndUninstall) {
    // Simulate Windows Server 2025 C:\TaijiControl (no SE_DACL_AUTO_INHERITED, Users can read &
    // create new files/folders, cannot modify admin-created files).
    PSECURITY_DESCRIPTOR rootSd = nullptr;
    ASSERT_TRUE(ConvertStringSecurityDescriptorToSecurityDescriptorW(
        L"D:(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)(A;CI;LC;;;BU)(A;CI;DC;;;BU)(A;OICIIO;GA;;;CO)",
        SDDL_REVISION_1, &rootSd, nullptr));
    ASSERT_TRUE(SetFileSecurityW(base.c_str(), DACL_SECURITY_INFORMATION, rootSd));
    LocalFree(rootSd);

    const auto secret = base + L"\\TaiJiDataSvc\\data";
    const auto mpc5 = base + L"\\TaiJiMPC5";
    writeFile(secret + L"\\pg_hba.conf");
    writeFile(mpc5 + L"\\TaiJiMPC.exe");
    ASSERT_TRUE(secureDirectory(secret, false).ok);
    ASSERT_TRUE(secureDirectory(mpc5, true).ok);
    const auto secretBefore = daclSddl(secret + L"\\pg_hba.conf");
    const auto mpc5Before = daclSddl(mpc5 + L"\\TaiJiMPC.exe");

    HANDLE user = ordinaryUser();
    auto canOpen = [&](const std::wstring& path, DWORD access, DWORD disposition) {
        if (!ImpersonateLoggedOnUser(user)) return false;
        HANDLE f = CreateFileW(path.c_str(), access, FILE_SHARE_READ, nullptr, disposition, 0, nullptr);
        RevertToSelf();
        if (f == INVALID_HANDLE_VALUE) return false;
        CloseHandle(f);
        return true;
    };

    for (bool hardenedBefore : {false, true}) {
        const auto dir = base + (hardenedBefore ? L"\\TaiJiOPCSim_upgrade" : L"\\TaiJiOPCSim_fresh");
        const auto ojp = dir + L"\\ojp\\Distillation.ojp";
        const auto log = dir + L"\\ojp\\Distillation.log";
        const auto ini = dir + L"\\bin\\TaiJiOPCSim.ini";
        const auto site = dir + L"\\site_locked";
        writeFile(ojp);
        writeFile(log);
        writeFile(ini);
        writeFile(site + L"\\keep.txt");
        if (hardenedBefore) {
            ASSERT_TRUE(secureDirectory(dir, true).ok);
            // Before recovery, ordinary user cannot modify .ojp or create .ojp.temp.
            EXPECT_FALSE(canOpen(ojp, GENERIC_READ | GENERIC_WRITE, OPEN_EXISTING));
            EXPECT_FALSE(canOpen(ojp + L".temp", GENERIC_WRITE, CREATE_NEW));
        } else {
            // Even on unhardened Windows Server, admin-created .ojp is not writable by Users yet.
            EXPECT_FALSE(canOpen(ojp, GENERIC_READ | GENERIC_WRITE, OPEN_EXISTING));
        }
        ASSERT_TRUE(secureDirectory(site, true).ok);
        ASSERT_TRUE(makeJunction(dir + L"\\ojp\\link_to_mpc5", mpc5));
        ASSERT_TRUE(CreateHardLinkW((dir + L"\\ojp\\hard_to_mpc5").c_str(), (mpc5 + L"\\TaiJiMPC.exe").c_str(), nullptr));
        const auto siteBefore = daclSddl(site + L"\\keep.txt");

        const auto restored = restoreInheritance(dir);
        EXPECT_EQ(restored.restored, hardenedBefore ? 1 : 0);
        // With rejectNestedLinks=true (MPC5 pre-extraction), nested junction inside TaiJiOPCSim is refused!
        const auto strictRes = allowUsersModify(dir, true, true);
        EXPECT_FALSE(strictRes.ok);
        EXPECT_EQ(strictRes.error, (DWORD)ERROR_REPARSE_POINT_ENCOUNTERED);
        EXPECT_EQ(strictRes.problem, dir + L"\\ojp\\link_to_mpc5");
        // With default rejectNestedLinks=false (MPC6 / post-extraction), nested link is skipped safely.
        ASSERT_TRUE(allowUsersModify(dir, true).ok);
        const auto snap = daclSddl(dir) + daclSddl(dir + L"\\ojp") + daclSddl(ojp);
        ASSERT_TRUE(allowUsersModify(dir, true).ok);  // idempotent
        EXPECT_EQ(daclSddl(dir) + daclSddl(dir + L"\\ojp") + daclSddl(ojp), snap);
        EXPECT_FALSE(summarize(dir).isProtected);

        // Ordinary user can read/write/modify admin-created .ojp, .log, .ini, and create/delete .ojp.temp.
        EXPECT_TRUE(canOpen(ojp, GENERIC_READ | GENERIC_WRITE | DELETE, OPEN_EXISTING));
        EXPECT_TRUE(canOpen(log, GENERIC_READ | GENERIC_WRITE, OPEN_EXISTING));
        EXPECT_TRUE(canOpen(ini, GENERIC_READ | GENERIC_WRITE, OPEN_EXISTING));
        EXPECT_TRUE(canOpen(ojp + L".temp", GENERIC_READ | GENERIC_WRITE, CREATE_NEW));
        EXPECT_TRUE(canOpen(dir + L"\\ojp\\user_new.ojp", GENERIC_WRITE, CREATE_NEW));

        // Isolation: site-protected subtree, junction target, hardlink target, and private dirs untouched.
        EXPECT_FALSE(canOpen(site + L"\\keep.txt", GENERIC_WRITE, OPEN_EXISTING));
        EXPECT_FALSE(canOpen(mpc5 + L"\\TaiJiMPC.exe", GENERIC_WRITE, OPEN_EXISTING));
        EXPECT_FALSE(canOpen(secret + L"\\pg_hba.conf", GENERIC_READ, OPEN_EXISTING));
        EXPECT_EQ(daclSddl(site + L"\\keep.txt"), siteBefore);
        EXPECT_EQ(daclSddl(mpc5 + L"\\TaiJiMPC.exe"), mpc5Before);
        EXPECT_EQ(daclSddl(secret + L"\\pg_hba.conf"), secretBefore);

        // Clean uninstall deletes user-created files and removes junction itself without touching mpc5.
        ASSERT_TRUE(deleteDirectoryTree(dir));
        EXPECT_EQ(GetFileAttributesW(dir.c_str()), INVALID_FILE_ATTRIBUTES);
        EXPECT_NE(GetFileAttributesW((mpc5 + L"\\TaiJiMPC.exe").c_str()), INVALID_FILE_ATTRIBUTES);
    }

    // Top-level junction at TaiJiOPCSim is refused without touching its target.
    const auto topLink = base + L"\\TaiJiOPCSim_link";
    ASSERT_TRUE(makeJunction(topLink, mpc5));
    EXPECT_EQ(restoreInheritance(topLink).restored, 0);
    EXPECT_EQ(allowUsersModify(topLink, true).error, (DWORD)ERROR_REPARSE_POINT_ENCOUNTERED);
    EXPECT_EQ(daclSddl(mpc5 + L"\\TaiJiMPC.exe"), mpc5Before);

    // Ordinary user pre-created TaiJiOPCSim directory (without links) is accepted even with rejectNestedLinks=true.
    const auto userPre = base + L"\\TaiJiOPCSim_user";
    ASSERT_TRUE(CreateDirectoryW(userPre.c_str(), nullptr));
    writeFile(userPre + L"\\custom.ojp");
    setSecurity(userPre, L"O:BU", OWNER_SECURITY_INFORMATION);
    EXPECT_TRUE(allowUsersModify(userPre, true, true).ok);
    EXPECT_TRUE(canOpen(userPre + L"\\custom.ojp", GENERIC_READ | GENERIC_WRITE, OPEN_EXISTING));
    ASSERT_TRUE(deleteDirectoryTree(userPre));
    EXPECT_EQ(GetFileAttributesW(userPre.c_str()), INVALID_FILE_ATTRIBUTES);

    CloseHandle(user);
}

#ifndef USE_GTEST_MAIN
int main(int argc, char** argv) {
    ::testing::InitGoogleTest(&argc, argv);
    return RUN_ALL_TESTS();
}
#endif
