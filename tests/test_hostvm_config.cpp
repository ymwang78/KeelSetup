#include <gtest/gtest.h>
#include <filesystem>
#include <fstream>
#include "../libsrc/InstallXpress/FileTextIO.h"
#include "../libsrc/InstallXpress/HostVMConfig.h"

class HostVMConfigTest : public ::testing::Test {
protected:
    std::filesystem::path path;
    void SetUp() override {
        wchar_t directory[MAX_PATH], filename[MAX_PATH];
        ASSERT_NE(GetTempPathW(MAX_PATH, directory), 0u);
        ASSERT_NE(GetTempFileNameW(directory, L"hvm", 0, filename), 0u);
        path = filename;
    }
    void TearDown() override { std::filesystem::remove(path); }
    bool parse(const char* xml, const wchar_t* root, std::vector<std::wstring>& names) {
        std::ofstream file(path, std::ios::binary);
        file << xml;
        file.close();
        return readHostVMSubvmNames(path.wstring(), root, names);
    }
    bool info(const char* xml, const wchar_t* name, std::wstring& value, bool& found) {
        std::ofstream file(path, std::ios::binary);
        file << xml;
        file.close();
        return readHostVMInfoAttribute(path.wstring(), name, value, found);
    }
};
TEST_F(HostVMConfigTest, InfoAttributeIsReadFromTheActiveElement) {
    std::wstring value;
    bool found = false;
    // UTF-8 with BOM, as the configs are saved; a commented-out hostvm_info does not count.
    ASSERT_TRUE(info("\xEF\xBB\xBF<hostvm_server><!-- <hostvm_info projects_dir='old'/> -->"
                     "<hostvm_info threadnum='2' projects_dir='../\xE5\xB7\xA5\xE7\xA8\x8B&amp;x'/>"
                     "<subvm_info vmname='a' projects_dir='no'/></hostvm_server>",
                     L"projects_dir", value, found));
    EXPECT_TRUE(found);
    EXPECT_EQ(value, L"../工程&x");
}
TEST_F(HostVMConfigTest, InfoAttributeMissingIsFoundFalse) {
    std::wstring value = L"stale";
    bool found = true;
    ASSERT_TRUE(info("<hostvm_server><hostvm_info threadnum='2'/></hostvm_server>", L"projects_dir", value, found));
    EXPECT_FALSE(found);
    EXPECT_TRUE(value.empty());
    ASSERT_TRUE(info("<hostvm_server><log projects_dir='x'/></hostvm_server>", L"projects_dir", value, found));
    EXPECT_FALSE(found);
}
TEST_F(HostVMConfigTest, InfoAttributeRejectsFragmentsMalformedAndMissingFiles) {
    std::wstring value;
    bool found = false;
    EXPECT_FALSE(info("<hostvm_fragment><hostvm_info projects_dir='x'/></hostvm_fragment>", L"projects_dir", value, found));
    EXPECT_FALSE(info("<hostvm_server><hostvm_info projects_dir='x'/>", L"projects_dir", value, found));
    EXPECT_FALSE(readHostVMInfoAttribute(path.wstring() + L".missing", L"projects_dir", value, found));
}
TEST_F(HostVMConfigTest, ReadsActiveNamesAndIgnoresComments) {
    std::vector<std::wstring> names;
    ASSERT_TRUE(parse("<hostvm_server><!-- <subvm_info vmname='ident'/> -->"
                      "<subvm_info vmname='host&#112;y'/></hostvm_server>", L"hostvm_server", names));
    ASSERT_EQ(names, std::vector<std::wstring>{L"hostpy"});
}
TEST_F(HostVMConfigTest, ReadsMultipleFragmentNames) {
    std::vector<std::wstring> names;
    ASSERT_TRUE(parse("<hostvm_fragment><subvm_info vmname='a'/><subvm_info vmname='b'/></hostvm_fragment>",
                      L"hostvm_fragment", names));
    ASSERT_EQ(names.size(), 2u);
}
TEST_F(HostVMConfigTest, RejectsMalformedWrongRootAndMissingNames) {
    for (const char* xml : {"<hostvm_server>", "<wrong/>",
                           "<hostvm_server><subvm_info/></hostvm_server>"}) {
        std::vector<std::wstring> names;
        EXPECT_FALSE(parse(xml, L"hostvm_server", names));
    }
}
TEST_F(HostVMConfigTest, RejectsDTD) {
    std::vector<std::wstring> names;
    EXPECT_FALSE(parse("<!DOCTYPE hostvm_server [<!ENTITY x 'hostpy'>]>"
                       "<hostvm_server><subvm_info vmname='&x;'/></hostvm_server>", L"hostvm_server", names));
}
TEST_F(HostVMConfigTest, ReadsPyVmPathsAndIgnoresCommentsAndNonPy) {
    std::ofstream file(path, std::ios::binary);
    file << "<hostvm_fragment>"
         << "<!-- <subvm_info vmtype='py' vmname='commented' vmpath='old.py'/> -->"
         << "<subvm_info vmtype='PY' vmname='main' vmpath='start_tjmpc5.py'/>"
         << "<subvm_info vmtype='ident' vmname='id' vmpath='ident'/>"
         << "<subvm_info vmtype='py' vmname='hostpy' vmpath='scripts/start_hostpy.py'/>"
         << "</hostvm_fragment>";
    file.close();
    std::vector<std::wstring> paths;
    ASSERT_TRUE(readHostVMPyVmPaths(path.wstring(), L"hostvm_fragment", paths));
    ASSERT_EQ(paths, (std::vector<std::wstring>{L"start_tjmpc5.py", L"scripts/start_hostpy.py"}));
}
TEST_F(HostVMConfigTest, ReadsSubvmTypesInOrderAndIgnoresComments) {
    std::ofstream file(path, std::ios::binary);
    file << "<hostvm_fragment>"
         << "<!-- <subvm_info vmtype='KeelBase' vmname='old'/> -->"
         << "<subvm_info vmtype='KeelBase' vmname='kbase01' vmpath='kbase'/>"
         << "<subvm_info vmname='notype'/>"
         << "<subvm_info vmtype='py' vmname='kbase02'/>"
         << "</hostvm_fragment>";
    file.close();
    std::vector<std::pair<std::wstring, std::wstring>> subvms;
    ASSERT_TRUE(readHostVMSubvmTypes(path.wstring(), L"hostvm_fragment", subvms));
    using Pair = std::pair<std::wstring, std::wstring>;
    ASSERT_EQ(subvms, (std::vector<Pair>{{L"kbase01", L"KeelBase"}, {L"notype", L""}, {L"kbase02", L"py"}}));
    // The wrong root, a subvm_info without vmname and a missing file fail the read.
    EXPECT_FALSE(readHostVMSubvmTypes(path.wstring(), L"hostvm_server", subvms));
    std::ofstream bad(path, std::ios::binary);
    bad << "<hostvm_fragment><subvm_info vmtype='KeelBase'/></hostvm_fragment>";
    bad.close();
    EXPECT_FALSE(readHostVMSubvmTypes(path.wstring(), L"hostvm_fragment", subvms));
    EXPECT_FALSE(readHostVMSubvmTypes(path.wstring() + L".missing", L"hostvm_fragment", subvms));
}
TEST_F(HostVMConfigTest, ReadsElementAttributeOnLogCollector) {
    std::ofstream file(path, std::ios::binary);
    file << "<hostvm_server><hostvm_info projects_dir='../P'/>"
         << "<logcollector_info log_path='custom_logs'/></hostvm_server>";
    file.close();
    std::wstring value;
    bool found = false;
    ASSERT_TRUE(readHostVMElementAttribute(path.wstring(), L"logcollector_info", L"log_path", value, found));
    EXPECT_TRUE(found);
    EXPECT_EQ(value, L"custom_logs");
}

TEST_F(HostVMConfigTest, AtomicWriteReplacesFileAndLeavesNoTempArtifacts) {
    std::filesystem::path dir = path.parent_path() / (path.filename().wstring() + L"_io_\u4e2d\u6587");
    std::filesystem::create_directories(dir);
    struct Guard {
        std::filesystem::path d;
        ~Guard() { std::error_code ec; std::filesystem::remove_all(d, ec); }
    } cleanup{ dir };

    std::filesystem::path target = dir / L"keelhost.xml";
    DWORD err = ERROR_SUCCESS;
    const std::string v1 = "<hostvm_server><hostvm_info projects_dir='../P1'/></hostvm_server>";
    ASSERT_TRUE(installx_io::writeFileTextAtomic(target.wstring(), v1.data(), v1.size(), err));
    EXPECT_EQ(err, static_cast<DWORD>(ERROR_SUCCESS));

    std::string readBack;
    ASSERT_TRUE(installx_io::readFileTextUtf8(target.wstring(), readBack, err));
    EXPECT_EQ(err, static_cast<DWORD>(ERROR_SUCCESS));
    EXPECT_EQ(readBack, v1);

    const std::string v2 = "<hostvm_server><hostvm_info projects_dir='../HostVM/P2'/></hostvm_server>";
    ASSERT_TRUE(installx_io::writeFileTextAtomic(target.wstring(), v2.data(), v2.size(), err));
    EXPECT_EQ(err, static_cast<DWORD>(ERROR_SUCCESS));
    ASSERT_TRUE(installx_io::readFileTextUtf8(target.wstring(), readBack, err));
    EXPECT_EQ(readBack, v2);

    // No stray .tmp.* files left in the directory.
    int count = 0;
    for (const auto& entry : std::filesystem::directory_iterator(dir)) {
        (void)entry;
        ++count;
    }
    EXPECT_EQ(count, 1);

    // Replacing a directory fails cleanly and leaves no temp file behind.
    std::filesystem::path subdir = dir / L"existing_dir";
    std::filesystem::create_directory(subdir);
    EXPECT_FALSE(installx_io::writeFileTextAtomic(subdir.wstring(), v2.data(), v2.size(), err));
    EXPECT_NE(err, static_cast<DWORD>(ERROR_SUCCESS));
    count = 0;
    for (const auto& entry : std::filesystem::directory_iterator(dir)) {
        (void)entry;
        ++count;
    }
    EXPECT_EQ(count, 2);
}

TEST_F(HostVMConfigTest, ReadFileTextHandlesEmptyMissingAndSizeLimit) {
    DWORD err = ERROR_SUCCESS;
    std::string content = "stale";
    EXPECT_FALSE(installx_io::readFileTextUtf8(path.wstring() + L".missing", content, err));
    EXPECT_EQ(err, static_cast<DWORD>(ERROR_FILE_NOT_FOUND));
    EXPECT_TRUE(content.empty());

    // Empty file succeeds with empty content.
    ASSERT_TRUE(installx_io::writeFileTextAtomic(path.wstring(), "", 0, err));
    ASSERT_TRUE(installx_io::readFileTextUtf8(path.wstring(), content, err));
    EXPECT_EQ(err, static_cast<DWORD>(ERROR_SUCCESS));
    EXPECT_TRUE(content.empty());

    // Exceeding maxBytes returns ERROR_FILE_TOO_LARGE.
    const std::string payload(64, 'A');
    ASSERT_TRUE(installx_io::writeFileTextAtomic(path.wstring(), payload.data(), payload.size(), err));
    EXPECT_FALSE(installx_io::readFileTextUtf8(path.wstring(), content, err, 32));
    EXPECT_EQ(err, static_cast<DWORD>(ERROR_FILE_TOO_LARGE));
    EXPECT_TRUE(content.empty());

    // Exact boundary succeeds.
    ASSERT_TRUE(installx_io::readFileTextUtf8(path.wstring(), content, err, 64));
    EXPECT_EQ(err, static_cast<DWORD>(ERROR_SUCCESS));
    EXPECT_EQ(content, payload);
}
#ifndef USE_GTEST_MAIN
int main(int argc, char** argv) {
    ::testing::InitGoogleTest(&argc, argv);
    return RUN_ALL_TESTS();
}
#endif
