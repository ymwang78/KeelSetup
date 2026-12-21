// installx.FilePathProbe: tells a path that is not there from one whose attributes cannot be read.
// installx.FilePathExists answers false for both, which made the KeelHost module scan treat a
// module.xml it was refused access to as no module at all. Works in a scratch directory under
// %TEMP%, deleted afterwards.
#include <gtest/gtest.h>
#include <windows.h>
#include <sddl.h>
#include <aclapi.h>
#include <filesystem>
#include <fstream>
#include <string>
#include "../libsrc/InstallXpress/PathProbe.h"

namespace fs = std::filesystem;

class PathProbeFixture : public ::testing::Test {
protected:
    fs::path root;
    void SetUp() override {
        root = fs::temp_directory_path() / (L"KeelSetupPathProbe" + std::to_wstring(GetCurrentProcessId()));
        fs::remove_all(root);
        ASSERT_TRUE(fs::create_directories(root / L"modules" / L"Site"));
        std::ofstream(root / L"modules" / L"Site" / L"module.xml") << "<module name=\"Site\"/>";
    }
    void TearDown() override {
        // Undo any refusal set by a test so that the tree can be deleted.
        for (const auto& p : {root / L"modules" / L"Site" / L"module.xml", root / L"modules" / L"Site"}) {
            setDacl(p, L"D:P(A;OICI;FA;;;WD)");
        }
        std::error_code ec;
        fs::remove_all(root, ec);
    }
    static void setDacl(const fs::path& path, const wchar_t* sddl) {
        PSECURITY_DESCRIPTOR descriptor = nullptr;
        if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, SDDL_REVISION_1, &descriptor, nullptr)) return;
        BOOL present = FALSE, defaulted = FALSE;
        PACL dacl = nullptr;
        GetSecurityDescriptorDacl(descriptor, &present, &dacl, &defaulted);
        SetNamedSecurityInfoW(const_cast<LPWSTR>(path.c_str()), SE_FILE_OBJECT,
                              DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION, nullptr, nullptr,
                              dacl, nullptr);
        LocalFree(descriptor);
    }
};

TEST_F(PathProbeFixture, FilesAndDirectoriesAreTold) {
    EXPECT_EQ(probePath((root / L"modules").wstring()).kind, PathProbeResult::Directory);
    EXPECT_EQ(probePath((root / L"modules" / L"Site" / L"module.xml").wstring()).kind, PathProbeResult::File);
}

// The last component missing is ERROR_FILE_NOT_FOUND, a directory on the way ERROR_PATH_NOT_FOUND:
// both mean "not there".
TEST_F(PathProbeFixture, MissingFileAndMissingParentAreMissing) {
    PathProbeResult noFile = probePath((root / L"modules" / L"Old").wstring());
    EXPECT_EQ(noFile.kind, PathProbeResult::Missing);
    EXPECT_EQ(noFile.error, static_cast<DWORD>(ERROR_FILE_NOT_FOUND));
    PathProbeResult noParent = probePath((root / L"absent" / L"Site" / L"module.xml").wstring());
    EXPECT_EQ(noParent.kind, PathProbeResult::Missing);
    EXPECT_EQ(noParent.error, static_cast<DWORD>(ERROR_PATH_NOT_FOUND));
    EXPECT_EQ(probePath(L"").kind, PathProbeResult::Unknown);
}

// A module.xml the installer may not read the attributes of (its own DACL refuses them and so does
// its directory's, which would otherwise grant them) is Unknown with ERROR_ACCESS_DENIED: it may
// well be there, and the service, running as LocalSystem, may well be able to read it.
TEST_F(PathProbeFixture, AccessDeniedIsNotMissing) {
    const fs::path manifest = root / L"modules" / L"Site" / L"module.xml";
    setDacl(manifest, L"D:P(D;;FA;;;WD)");
    setDacl(root / L"modules" / L"Site", L"D:P(D;;0x1;;;WD)(A;OICI;FA;;;WD)");  // FILE_LIST_DIRECTORY denied
    PathProbeResult probe = probePath(manifest.wstring());
    EXPECT_EQ(probe.kind, PathProbeResult::Unknown);
    EXPECT_EQ(probe.error, static_cast<DWORD>(ERROR_ACCESS_DENIED));
}

// The classification alone, for errors a test cannot easily cause.
TEST(PathProbeClassify, OnlyNotFoundErrorsMeanMissing) {
    EXPECT_EQ(classifyPathAttributes(FILE_ATTRIBUTE_DIRECTORY, 0).kind, PathProbeResult::Directory);
    EXPECT_EQ(classifyPathAttributes(FILE_ATTRIBUTE_ARCHIVE, 0).kind, PathProbeResult::File);
    EXPECT_EQ(classifyPathAttributes(INVALID_FILE_ATTRIBUTES, ERROR_FILE_NOT_FOUND).kind, PathProbeResult::Missing);
    EXPECT_EQ(classifyPathAttributes(INVALID_FILE_ATTRIBUTES, ERROR_PATH_NOT_FOUND).kind, PathProbeResult::Missing);
    for (DWORD error : {ERROR_ACCESS_DENIED, ERROR_SHARING_VIOLATION, ERROR_NOT_READY, ERROR_BAD_NETPATH,
                        ERROR_BAD_NET_NAME, ERROR_INVALID_NAME, ERROR_NETWORK_UNREACHABLE}) {
        PathProbeResult r = classifyPathAttributes(INVALID_FILE_ATTRIBUTES, error);
        EXPECT_EQ(r.kind, PathProbeResult::Unknown) << error;
        EXPECT_EQ(r.error, error);
    }
}

#ifndef USE_GTEST_MAIN
int main(int argc, char** argv) {
    ::testing::InitGoogleTest(&argc, argv);
    return RUN_ALL_TESTS();
}
#endif
