// installx.ServiceSetBinaryPath (libsrc/InstallXpress/ServiceConfig.h): how the TaijiMPC6 installer
// points the legacy HostVM service at KeelHost.exe. The command line is stored exactly as given:
// --module-dir "%SITE%\Mods" stays "%SITE%\Mods" even though this process has its own SITE, with
// blanks, which `sc.exe config` run through installx.ProcessExecute would have put in its place.
// The service cases register a temporary demand-start service (never started) and delete it
// afterwards; they need an elevated administrator and are skipped otherwise.
#include <gtest/gtest.h>
#include <windows.h>
#include <string>
#include "../libsrc/InstallXpress/ServiceConfig.h"

namespace {

const wchar_t kLegacyCommand[] = L"\"C:\\KeelSetupTest\\HostVM\\HostVM.exe\" --module-dir \"%SITE%\\Mods\" daemon HostVM";
// "C:\Test path\中文\KeelHost\KeelHost.exe": a path with blanks and non-ASCII characters.
const wchar_t kKeelHostCommand[] =
    L"\"C:\\Test path\\\u4e2d\u6587\\KeelHost\\KeelHost.exe\" --module-dir \"%SITE%\\Mods\" --module-dir=D:\\More daemon HostVM";

class ServiceConfigTest : public ::testing::Test {
protected:
    void SetUp() override
    {
        name_ = L"KeelSetupTestSvc" + std::to_wstring(GetCurrentProcessId());
        manager_ = OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT | SC_MANAGER_CREATE_SERVICE);
        if (manager_ == nullptr) GTEST_SKIP() << "cannot create services here (error " << GetLastError() << ")";
        service_ = CreateServiceW(manager_, name_.c_str(), name_.c_str(), SERVICE_ALL_ACCESS, SERVICE_WIN32_OWN_PROCESS,
                                  SERVICE_DEMAND_START, SERVICE_ERROR_IGNORE, kLegacyCommand, nullptr, nullptr, nullptr,
                                  nullptr, nullptr);
        if (service_ == nullptr) GTEST_SKIP() << "cannot create a service here (error " << GetLastError() << ")";
        // This process's own SITE: a value the service control manager does not have, with blanks.
        SetEnvironmentVariableW(L"SITE", L"D:\\Private Dir");
    }
    void TearDown() override
    {
        SetEnvironmentVariableW(L"SITE", nullptr);
        if (service_ != nullptr) {
            DeleteService(service_);
            CloseServiceHandle(service_);
        }
        if (manager_ != nullptr) CloseServiceHandle(manager_);
    }
    // ImagePath as the registry holds it, and its type.
    std::wstring imagePath(DWORD& type) const
    {
        std::wstring key = L"SYSTEM\\CurrentControlSet\\Services\\" + name_;
        wchar_t buffer[2048] = {};
        DWORD size = sizeof(buffer);
        type = REG_NONE;
        if (RegGetValueW(HKEY_LOCAL_MACHINE, key.c_str(), L"ImagePath", RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ | RRF_NOEXPAND,
                         &type, buffer, &size) != ERROR_SUCCESS)
            return L"<unreadable>";
        return buffer;
    }
    std::wstring name_;
    SC_HANDLE manager_ = nullptr;
    SC_HANDLE service_ = nullptr;
};

}  // namespace

TEST_F(ServiceConfigTest, StoresTheCommandLineAsGivenWithoutExpandingIt)
{
    std::wstring before;
    ASSERT_EQ(queryServiceBinaryPath(name_, before), static_cast<DWORD>(ERROR_SUCCESS));
    EXPECT_EQ(before, kLegacyCommand);

    ASSERT_EQ(setServiceBinaryPath(name_, kKeelHostCommand), static_cast<DWORD>(ERROR_SUCCESS));
    std::wstring after;
    ASSERT_EQ(queryServiceBinaryPath(name_, after), static_cast<DWORD>(ERROR_SUCCESS));
    EXPECT_EQ(after, kKeelHostCommand);
    DWORD type = REG_NONE;
    EXPECT_EQ(imagePath(type), kKeelHostCommand);
    EXPECT_EQ(type, static_cast<DWORD>(REG_EXPAND_SZ));  // the service control manager expands it when it starts
    EXPECT_EQ(after.find(L"Private"), std::wstring::npos);

    // The rollback the installer does when the new command line does not read back: the old one,
    // %SITE% included, is back as it was.
    ASSERT_EQ(setServiceBinaryPath(name_, kLegacyCommand), static_cast<DWORD>(ERROR_SUCCESS));
    EXPECT_EQ(imagePath(type), kLegacyCommand);
    EXPECT_EQ(type, static_cast<DWORD>(REG_EXPAND_SZ));

    // Nothing else of the service changed.
    DWORD needed = 0;
    QueryServiceConfigW(service_, nullptr, 0, &needed);
    std::vector<BYTE> buffer(needed);
    auto config = reinterpret_cast<LPQUERY_SERVICE_CONFIGW>(buffer.data());
    ASSERT_TRUE(QueryServiceConfigW(service_, config, needed, &needed));
    EXPECT_EQ(config->dwStartType, static_cast<DWORD>(SERVICE_DEMAND_START));
    EXPECT_EQ(config->dwErrorControl, static_cast<DWORD>(SERVICE_ERROR_IGNORE));
    EXPECT_STREQ(config->lpDisplayName, name_.c_str());
}

TEST_F(ServiceConfigTest, RefusesWhatItCannotStoreExactly)
{
    EXPECT_EQ(setServiceBinaryPath(name_, L""), static_cast<DWORD>(ERROR_INVALID_PARAMETER));
    std::wstring withNul = L"\"C:\\KeelHost.exe\" daemon HostVM";
    withNul.insert(withNul.begin() + 5, L'\0');
    EXPECT_EQ(setServiceBinaryPath(name_, withNul), static_cast<DWORD>(ERROR_INVALID_PARAMETER));
    EXPECT_EQ(setServiceBinaryPath(L"", kKeelHostCommand), static_cast<DWORD>(ERROR_INVALID_PARAMETER));
    // Nothing was written.
    DWORD type = REG_NONE;
    EXPECT_EQ(imagePath(type), kLegacyCommand);
}

TEST(ServiceConfig, MissingServiceReportsItsError)
{
    EXPECT_EQ(setServiceBinaryPath(L"KeelSetupNoSuchService_7f3c", kKeelHostCommand),
              static_cast<DWORD>(ERROR_SERVICE_DOES_NOT_EXIST));
    std::wstring binPath = L"left over";
    EXPECT_EQ(queryServiceBinaryPath(L"KeelSetupNoSuchService_7f3c", binPath),
              static_cast<DWORD>(ERROR_SERVICE_DOES_NOT_EXIST));
    EXPECT_TRUE(binPath.empty());
}

TEST(ServiceConfig, Utf8ToWideStrict)
{
    std::wstring out;
    const char path[] = "C:\\Test path\\\xe4\xb8\xad\xe6\x96\x87\\%SITE%\\Mods";
    ASSERT_EQ(utf8ToWideStrict(path, sizeof(path) - 1, out), static_cast<DWORD>(ERROR_SUCCESS));
    EXPECT_EQ(out, L"C:\\Test path\\\u4e2d\u6587\\%SITE%\\Mods");
    EXPECT_EQ(utf8ToWideStrict("", 0, out), static_cast<DWORD>(ERROR_SUCCESS));
    EXPECT_TRUE(out.empty());
    // Invalid UTF-8, an encoded surrogate (U+D800) and an embedded NUL are refused, not mangled.
    EXPECT_EQ(utf8ToWideStrict("C:\\\xff", 4, out), static_cast<DWORD>(ERROR_NO_UNICODE_TRANSLATION));
    EXPECT_EQ(utf8ToWideStrict("\xed\xa0\x80", 3, out), static_cast<DWORD>(ERROR_NO_UNICODE_TRANSLATION));
    EXPECT_EQ(utf8ToWideStrict("C:\\a\0b", 6, out), static_cast<DWORD>(ERROR_INVALID_PARAMETER));
    EXPECT_TRUE(out.empty());
}

#ifndef USE_GTEST_MAIN
int main(int argc, char** argv)
{
    ::testing::InitGoogleTest(&argc, argv);
    return RUN_ALL_TESTS();
}
#endif
