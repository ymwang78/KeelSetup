// installx.RegGetValue / RegSetValue: the value types and lengths they read and write.
// Uses a scratch key under HKEY_CURRENT_USER\Software, deleted afterwards.
#include <gtest/gtest.h>
#include <string>
#include <windows.h>
#include <sddl.h>
#include "../libsrc/InstallXpress/RegistryValue.h"

class RegistryValueFixture : public ::testing::Test {
protected:
    HKEY key = nullptr;
    std::wstring path;
    void SetUp() override {
        path = L"Software\\KeelSetupTest\\RegistryValue" + std::to_wstring(GetCurrentProcessId());
        ASSERT_EQ(RegCreateKeyExW(HKEY_CURRENT_USER, path.c_str(), 0, nullptr, 0, KEY_ALL_ACCESS, nullptr, &key, nullptr),
                  ERROR_SUCCESS);
    }
    void TearDown() override {
        RegCloseKey(key);
        RegDeleteTreeW(HKEY_CURRENT_USER, path.c_str());
        RegDeleteKeyW(HKEY_CURRENT_USER, L"Software\\KeelSetupTest");
    }
    void setRaw(const wchar_t* name, DWORD type, const std::wstring& text) {
        ASSERT_EQ(RegSetValueExW(key, name, 0, type, reinterpret_cast<const BYTE*>(text.c_str()),
                                 static_cast<DWORD>((text.size() + 1) * sizeof(wchar_t))), ERROR_SUCCESS);
    }
    DWORD typeOf(const wchar_t* name) {
        DWORD type = 0;
        EXPECT_EQ(RegQueryValueExW(key, name, nullptr, &type, nullptr, nullptr), ERROR_SUCCESS);
        return type;
    }
};

// A service's ImagePath is REG_EXPAND_SZ: the installer checks which executable a service runs.
TEST_F(RegistryValueFixture, ExpandStringIsReadUnexpanded) {
    setRaw(L"ImagePath", REG_EXPAND_SZ, L"\"%SystemRoot%\\HostVM\\HostVM.exe\" daemon HostVM");
    RegistryValue value = readRegistryValue(key, L"ImagePath");
    ASSERT_EQ(value.kind, RegistryValue::String);
    EXPECT_EQ(value.text, L"\"%SystemRoot%\\HostVM\\HostVM.exe\" daemon HostVM");
}

// The system PATH is often longer than the 1024 bytes the reader used to stop at.
TEST_F(RegistryValueFixture, LongStringIsReadWhole) {
    std::wstring text;
    for (int i = 0; i < 400; ++i) text += L"C:\\Dir" + std::to_wstring(i) + L";";
    ASSERT_GT(text.size() * sizeof(wchar_t), 4096u);
    setRaw(L"Path", REG_EXPAND_SZ, text);
    RegistryValue value = readRegistryValue(key, L"Path");
    ASSERT_EQ(value.kind, RegistryValue::String);
    EXPECT_EQ(value.text, text);
}

TEST_F(RegistryValueFixture, DwordAndMissingAndOtherTypes) {
    ASSERT_EQ(writeRegistryDword(key, L"Installed", 1), ERROR_SUCCESS);
    EXPECT_EQ(typeOf(L"Installed"), static_cast<DWORD>(REG_DWORD));
    RegistryValue value = readRegistryValue(key, L"Installed");
    ASSERT_EQ(value.kind, RegistryValue::Number);
    EXPECT_EQ(value.number, 1u);
    EXPECT_EQ(readRegistryValue(key, L"Absent").kind, RegistryValue::Missing);
    const BYTE blob[3] = {1, 2, 3};
    ASSERT_EQ(RegSetValueExW(key, L"Blob", 0, REG_BINARY, blob, sizeof(blob)), ERROR_SUCCESS);
    EXPECT_EQ(readRegistryValue(key, L"Blob").kind, RegistryValue::Unsupported);
}

// Rewriting PATH must keep it REG_EXPAND_SZ, or its %SystemRoot% entries stop working; a new
// value or a REG_SZ one is REG_SZ. The terminator is stored.
TEST_F(RegistryValueFixture, StringWriteKeepsExpandType) {
    setRaw(L"Path", REG_EXPAND_SZ, L"%SystemRoot%\\system32;C:\\Old");
    ASSERT_EQ(writeRegistryString(key, L"Path", L"%SystemRoot%\\system32"), ERROR_SUCCESS);
    EXPECT_EQ(typeOf(L"Path"), static_cast<DWORD>(REG_EXPAND_SZ));
    EXPECT_EQ(readRegistryValue(key, L"Path").text, L"%SystemRoot%\\system32");

    ASSERT_EQ(writeRegistryString(key, L"InstallPath", L"C:\\TaijiControl"), ERROR_SUCCESS);
    EXPECT_EQ(typeOf(L"InstallPath"), static_cast<DWORD>(REG_SZ));
    DWORD type = 0, size = 0;
    ASSERT_EQ(RegQueryValueExW(key, L"InstallPath", nullptr, &type, nullptr, &size), ERROR_SUCCESS);
    EXPECT_EQ(size, (wcslen(L"C:\\TaijiControl") + 1) * sizeof(wchar_t));
}

// A non-ASCII value comes back as written (the Lua side converts it to and from UTF-8).
TEST_F(RegistryValueFixture, UnicodeRoundTrip) {
    ASSERT_EQ(writeRegistryString(key, L"InstallPath", L"D:\\测试\\KeelBase"), ERROR_SUCCESS);
    EXPECT_EQ(readRegistryValue(key, L"InstallPath").text, L"D:\\测试\\KeelBase");
}

// installx.RegQueryValue: a key or value that is not there is ERROR_FILE_NOT_FOUND, told apart by
// keyOpened (the scan of a service's environment treats only that as "not set").
TEST_F(RegistryValueFixture, QueryTellsMissingKeyFromMissingValue) {
    RegistryQuery noKey = queryRegistryValue(HKEY_CURRENT_USER, path + L"\\Absent", L"ImagePath");
    EXPECT_FALSE(noKey.keyOpened);
    EXPECT_EQ(noKey.status, ERROR_FILE_NOT_FOUND);
    RegistryQuery noValue = queryRegistryValue(HKEY_CURRENT_USER, path, L"Environment");
    EXPECT_TRUE(noValue.keyOpened);
    EXPECT_EQ(noValue.status, ERROR_FILE_NOT_FOUND);
}

// A service's Environment is REG_MULTI_SZ ("NAME=VALUE" strings); KEELHOST_MODULE_PATH in it
// reaches the service, the installer's own environment does not.
TEST_F(RegistryValueFixture, QueryReadsMultiStringAndKeepsTypes) {
    const wchar_t multi[] = L"KEELHOST_MODULE_PATH=D:\\Site Mods\0OTHER=1\0";
    ASSERT_EQ(RegSetValueExW(key, L"Environment", 0, REG_MULTI_SZ, reinterpret_cast<const BYTE*>(multi),
                             sizeof(multi)), ERROR_SUCCESS);
    RegistryQuery env = queryRegistryValue(HKEY_CURRENT_USER, path, L"Environment");
    ASSERT_EQ(env.status, ERROR_SUCCESS);
    EXPECT_EQ(env.type, static_cast<DWORD>(REG_MULTI_SZ));
    ASSERT_EQ(env.strings.size(), 2u);
    EXPECT_EQ(env.strings[0], L"KEELHOST_MODULE_PATH=D:\\Site Mods");
    EXPECT_EQ(env.strings[1], L"OTHER=1");

    // Written without the terminating empty string (by hand, or by another tool).
    const wchar_t bare[] = {L'A', L'=', L'1', L'\0', L'B', L'=', L'2'};
    ASSERT_EQ(RegSetValueExW(key, L"Bare", 0, REG_MULTI_SZ, reinterpret_cast<const BYTE*>(bare), sizeof(bare)),
              ERROR_SUCCESS);
    RegistryQuery bareEnv = queryRegistryValue(HKEY_CURRENT_USER, path, L"Bare");
    ASSERT_EQ(bareEnv.strings.size(), 2u);
    EXPECT_EQ(bareEnv.strings[1], L"B=2");

    setRaw(L"ImagePath", REG_EXPAND_SZ, L"\"%SystemRoot%\\KeelHost.exe\" daemon HostVM");
    RegistryQuery image = queryRegistryValue(HKEY_CURRENT_USER, path, L"ImagePath");
    EXPECT_EQ(image.type, static_cast<DWORD>(REG_EXPAND_SZ));
    EXPECT_EQ(image.text, L"\"%SystemRoot%\\KeelHost.exe\" daemon HostVM");
    ASSERT_EQ(writeRegistryDword(key, L"Start", 2), ERROR_SUCCESS);
    RegistryQuery start = queryRegistryValue(HKEY_CURRENT_USER, path, L"Start");
    EXPECT_EQ(start.type, static_cast<DWORD>(REG_DWORD));
    EXPECT_EQ(start.number, 2u);
}

// A key that cannot be opened for reading is not a missing key: the error comes back as it is.
TEST_F(RegistryValueFixture, QueryReportsAccessDeniedAsSuch) {
    HKEY locked = nullptr;
    const std::wstring lockedPath = path + L"\\Locked";
    ASSERT_EQ(RegCreateKeyExW(HKEY_CURRENT_USER, lockedPath.c_str(), 0, nullptr, 0, KEY_ALL_ACCESS, nullptr,
                              &locked, nullptr), ERROR_SUCCESS);
    PSECURITY_DESCRIPTOR deny = nullptr;
    // Everyone is refused reading values; the owner keeps READ_CONTROL and WRITE_DAC to undo it.
    ASSERT_TRUE(ConvertStringSecurityDescriptorToSecurityDescriptorW(L"D:P(D;;KR;;;WD)(A;;KA;;;SY)",
                                                                     SDDL_REVISION_1, &deny, nullptr));
    ASSERT_EQ(RegSetKeySecurity(locked, DACL_SECURITY_INFORMATION, deny), ERROR_SUCCESS);
    LocalFree(deny);
    RegistryQuery query = queryRegistryValue(HKEY_CURRENT_USER, lockedPath, L"Environment");
    EXPECT_FALSE(query.keyOpened);
    EXPECT_EQ(query.status, ERROR_ACCESS_DENIED);
    PSECURITY_DESCRIPTOR allow = nullptr;
    ASSERT_TRUE(ConvertStringSecurityDescriptorToSecurityDescriptorW(L"D:P(A;;KA;;;WD)", SDDL_REVISION_1, &allow,
                                                                     nullptr));
    EXPECT_EQ(RegSetKeySecurity(locked, DACL_SECURITY_INFORMATION, allow), ERROR_SUCCESS);
    LocalFree(allow);
    RegCloseKey(locked);
}

#ifndef USE_GTEST_MAIN
int main(int argc, char** argv) {
    ::testing::InitGoogleTest(&argc, argv);
    return RUN_ALL_TESTS();
}
#endif
