// Regression tests for DuiLib CMarkup XML parsing and TaijiMPC6 skin/PE resource loading
// across Chinese (zh-CN) and English (en-US) Windows UI language / locale combinations.
#include <gtest/gtest.h>
#include <windows.h>

#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <initializer_list>
#include <set>
#include <string>
#include <vector>

#ifndef UILIB_API
#define UILIB_API
#endif
#include "DuiLib/UIlib.h"

namespace {

using namespace DuiLib;

std::filesystem::path RepoRoot()
{
    return std::filesystem::path(__FILE__).parent_path().parent_path();
}

std::vector<BYTE> ReadBinaryFile(const std::filesystem::path& path)
{
    std::ifstream in(path, std::ios::binary | std::ios::ate);
    if (!in.is_open()) {
        return {};
    }
    const std::streamsize size = in.tellg();
    if (size <= 0) {
        return {};
    }
    in.seekg(0, std::ios::beg);
    std::vector<BYTE> data(static_cast<size_t>(size));
    if (!in.read(reinterpret_cast<char*>(data.data()), size)) {
        return {};
    }
    return data;
}

std::string WideToUtf8(const std::wstring& w)
{
    if (w.empty()) {
        return {};
    }
    const int needed = ::WideCharToMultiByte(CP_UTF8, 0, w.c_str(), -1, nullptr, 0, nullptr, nullptr);
    if (needed <= 1) {
        return {};
    }
    std::string out(static_cast<size_t>(needed - 1), '\0');
    ::WideCharToMultiByte(CP_UTF8, 0, w.c_str(), -1, &out[0], needed, nullptr, nullptr);
    return out;
}

void CollectControlNames(CMarkupNode node, std::set<std::wstring>& names)
{
    for (; node.IsValid(); node = node.GetSibling()) {
        LPCTSTR nameAttr = node.GetAttributeValue(_T("name"));
        if (nameAttr != nullptr && nameAttr[0] != _T('\0')) {
            names.insert(nameAttr);
        }
        if (node.HasChildren()) {
            CollectControlNames(node.GetChild(), names);
        }
    }
}

void ExpectMarkupLoads(const std::vector<BYTE>& raw, const std::string& label, CMarkup& markup)
{
    ASSERT_FALSE(raw.empty()) << "Empty XML buffer for " << label;
    // LoadFromMem accepts a non-const BYTE* (only mutates in UTF-16BE swap path).
    std::vector<BYTE> copy = raw;
    const bool ok = markup.LoadFromMem(copy.data(), static_cast<DWORD>(copy.size()));
    if (!ok) {
        TCHAR errMsg[256] = {};
        TCHAR errLoc[256] = {};
        markup.GetLastErrorMessage(errMsg, 255);
        markup.GetLastErrorLocation(errLoc, 255);
        ADD_FAILURE() << "CMarkup::LoadFromMem failed for " << label
                      << ": err=" << WideToUtf8(errMsg)
                      << " loc=" << WideToUtf8(errLoc);
        return;
    }
    CMarkupNode root = markup.GetRoot();
    ASSERT_TRUE(root.IsValid()) << "Root node invalid for " << label;
    EXPECT_STREQ(root.GetName(), _T("Window")) << "Unexpected root tag for " << label;
}

struct ScopedThreadLocale {
    LANGID savedUiLang;
    LCID savedLocale;

    ScopedThreadLocale(LANGID uiLang, LCID locale)
        : savedUiLang(::GetThreadUILanguage())
        , savedLocale(::GetThreadLocale())
    {
        ::SetThreadUILanguage(uiLang);
        ::SetThreadLocale(locale);
    }

    ~ScopedThreadLocale()
    {
        ::SetThreadUILanguage(savedUiLang);
        ::SetThreadLocale(savedLocale);
    }
};

struct ScopedDataModule {
    HMODULE handle = nullptr;

    explicit ScopedDataModule(const std::filesystem::path& path)
        : handle(::LoadLibraryExW(path.c_str(), nullptr, LOAD_LIBRARY_AS_DATAFILE))
    {
    }

    ~ScopedDataModule()
    {
        if (handle != nullptr) {
            ::FreeLibrary(handle);
        }
    }
};

std::vector<BYTE> LoadPeResource(HMODULE mod, WORD id, LPCWSTR type)
{
    HRSRC hRes = ::FindResourceW(mod, MAKEINTRESOURCEW(id), type);
    if (hRes == nullptr) {
        return {};
    }
    const DWORD size = ::SizeofResource(mod, hRes);
    if (size == 0) {
        return {};
    }
    HGLOBAL hGlobal = ::LoadResource(mod, hRes);
    if (hGlobal == nullptr) {
        return {};
    }
    const BYTE* ptr = static_cast<const BYTE*>(::LockResource(hGlobal));
    if (ptr == nullptr) {
        return {};
    }
    return std::vector<BYTE>(ptr, ptr + size);
}

bool HasMagic(const std::vector<BYTE>& data, std::initializer_list<BYTE> magic)
{
    if (data.size() < magic.size()) {
        return false;
    }
    size_t i = 0;
    for (BYTE b : magic) {
        if (data[i++] != b) {
            return false;
        }
    }
    return true;
}

std::filesystem::path ResolveBinaryPath(const wchar_t* envVar, const std::filesystem::path& defaultRel)
{
    wchar_t buf[MAX_PATH * 2] = {};
    const DWORD len = ::GetEnvironmentVariableW(envVar, buf, static_cast<DWORD>(std::size(buf)));
    if (len > 0 && len < std::size(buf)) {
        return std::filesystem::path(buf);
    }
    return RepoRoot() / defaultRel;
}

// ---------------------------------------------------------------------------
// 1. DuiLib::CMarkup unit tests for self-closing elements
// ---------------------------------------------------------------------------

TEST(DuiLibMarkup, SelfClosingTagWithoutSpaceParsesAsEmptyLeaf)
{
    const char xml[] =
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>"
        "<Window size=\"600,380\">"
        "  <VerticalLayout name=\"page\">"
        "    <Label name=\"hint\" text=\"ok\"/>"
        "    <Control/>"
        "    <HorizontalLayout name=\"footer\" height=\"50\">"
        "      <Button name=\"starinstallbtn\" width=\"200\"/>"
        "    </HorizontalLayout>"
        "  </VerticalLayout>"
        "</Window>";

    CMarkup markup;
    std::vector<BYTE> buf(reinterpret_cast<const BYTE*>(xml),
                          reinterpret_cast<const BYTE*>(xml) + sizeof(xml) - 1);
    ExpectMarkupLoads(buf, "inline <Control/>", markup);

    CMarkupNode page = markup.GetRoot().GetChild(_T("VerticalLayout"));
    ASSERT_TRUE(page.IsValid());

    CMarkupNode label = page.GetChild();
    ASSERT_TRUE(label.IsValid());
    EXPECT_STREQ(label.GetName(), _T("Label"));

    CMarkupNode spacer = label.GetSibling();
    ASSERT_TRUE(spacer.IsValid());
    EXPECT_STREQ(spacer.GetName(), _T("Control"));
    EXPECT_FALSE(spacer.HasChildren());
    EXPECT_FALSE(spacer.HasAttributes());
    EXPECT_EQ(spacer.GetAttributeCount(), 0);
    EXPECT_STREQ(spacer.GetValue(), _T(""));

    // Sibling after <Control/> must remain a sibling, not be swallowed as its child.
    CMarkupNode footer = spacer.GetSibling();
    ASSERT_TRUE(footer.IsValid());
    EXPECT_STREQ(footer.GetName(), _T("HorizontalLayout"));
    EXPECT_STREQ(footer.GetAttributeValue(_T("name")), _T("footer"));
    CMarkupNode btn = footer.GetChild(_T("Button"));
    ASSERT_TRUE(btn.IsValid());
    EXPECT_STREQ(btn.GetAttributeValue(_T("name")), _T("starinstallbtn"));
}

TEST(DuiLibMarkup, SelfClosingTagVariantsAndBom)
{
    // UTF-8 BOM + single-quoted XML declaration + mixed spacing on self-closing tags
    const std::string xml =
        "\xEF\xBB\xBF<?xml version='1.0' encoding='utf-8'?>\r\n"
        "<Window size=\"600,380\">"
        "  <VerticalLayout>"
        "    <Control/>"
        "    <Control />"
        "    <Control width=\"6\"/>"
        "    <Control width=\"8\" />"
        "  </VerticalLayout>"
        "</Window>";

    CMarkup markup;
    std::vector<BYTE> buf(xml.begin(), xml.end());
    ExpectMarkupLoads(buf, "BOM + self-closing variants", markup);

    CMarkupNode layout = markup.GetRoot().GetChild(_T("VerticalLayout"));
    ASSERT_TRUE(layout.IsValid());
    int count = 0;
    for (CMarkupNode child = layout.GetChild(); child.IsValid(); child = child.GetSibling()) {
        EXPECT_STREQ(child.GetName(), _T("Control"));
        EXPECT_FALSE(child.HasChildren());
        ++count;
    }
    EXPECT_EQ(count, 4);
}

TEST(DuiLibMarkup, MalformedOrTruncatedSlashStillFailsCleanly)
{
    for (const char* badXml : {
             "<Window><Control/foo></Control></Window>",
             "<Window><Control/",
         }) {
        CMarkup markup;
        std::vector<BYTE> buf(reinterpret_cast<const BYTE*>(badXml),
                              reinterpret_cast<const BYTE*>(badXml) + std::strlen(badXml));
        EXPECT_FALSE(markup.LoadFromMem(buf.data(), static_cast<DWORD>(buf.size()))) << badXml;
    }
}

// ---------------------------------------------------------------------------
// 2. Real DuiLib::CMarkup::LoadFromMem verification of shipped XML skin files
// ---------------------------------------------------------------------------

TEST(SkinXmlFiles, AllInstallerAndUninstallerSkinsParseWithDuiLib)
{
    const std::filesystem::path root = RepoRoot();
    const char* skins[] = {
        "projects/TaijiMPC6/Install/res/InstallDialog.xml",
        "projects/TaijiMPC6/Install/res/InstallDialog_en.xml",
        "projects/TaijiMPC6/UnInstall/res/UnInstallDialog.xml",
        "projects/KeelBaseSetup/Install/res/InstallDialog.xml",
        "projects/KeelBaseSetup/Install/res/InstallDialog_en.xml",
        "projects/Rto/Install/res/InstallDialog.xml",
        "projects/Rto/Install/res/InstallDialog_en.xml",
    };

    for (const char* rel : skins) {
        const std::filesystem::path full = root / rel;
        ASSERT_TRUE(std::filesystem::exists(full)) << "Missing skin file: " << rel;
        CMarkup markup;
        ExpectMarkupLoads(ReadBinaryFile(full), rel, markup);
    }
}

TEST(SkinXmlFiles, TaijiMPC6ChineseAndEnglishSkinsContainExpectedControls)
{
    const std::filesystem::path root = RepoRoot();
    const std::vector<std::wstring> requiredControls = {
        L"mainlayout", L"logo", L"titletext", L"closebtn", L"installlayout",
        L"initlayout", L"nextbtn", L"installprogress", L"starusebtn", L"errortiplab",
        L"finishlayout", L"bootstartbtn", L"runbtn", L"pyenvbtn", L"showtxbtn",
        L"installprotlayout", L"portcontent", L"componentlayout", L"comphintlab",
        L"compspacelab", L"compbackbtn", L"starinstallbtn", L"sureportlayout",
        L"protcheckbtn", L"lookprotbtn", L"custombtn", L"customlayout",
        L"pathedit", L"browfilebtn",
    };

    for (const char* rel : {
             "projects/TaijiMPC6/Install/res/InstallDialog.xml",
             "projects/TaijiMPC6/Install/res/InstallDialog_en.xml",
         }) {
        CMarkup markup;
        ExpectMarkupLoads(ReadBinaryFile(root / rel), rel, markup);
        std::set<std::wstring> found;
        CollectControlNames(markup.GetRoot(), found);
        for (const std::wstring& ctrl : requiredControls) {
            EXPECT_TRUE(found.count(ctrl) == 1) << rel << " missing control: " << WideToUtf8(ctrl);
        }
    }
}

// ---------------------------------------------------------------------------
// 3. Real compiled PE resource loading across zh-CN and en-US UI/locale modes
// ---------------------------------------------------------------------------

TEST(CompiledPeResources, TaijiMPC6InstallExeLoadsAllResourcesInChineseAndEnglishModes)
{
    const std::filesystem::path exePath = ResolveBinaryPath(
        L"KEELSETUP_TEST_INSTALL_EXE",
        std::filesystem::path("projects") / "TaijiMPC6" / "bin" / "x64" / "Release" / "Install.exe");
    if (!std::filesystem::exists(exePath)) {
        GTEST_SKIP() << "Compiled Install.exe not found at " << exePath.string()
                     << " (set KEELSETUP_TEST_INSTALL_EXE to override)";
    }

    ScopedDataModule mod(exePath);
    ASSERT_NE(mod.handle, nullptr) << "LoadLibraryExW failed, err=" << ::GetLastError();

    struct LocaleCase {
        const char* name;
        LANGID uiLang;
        LCID locale;
    };
    const LocaleCase cases[] = {
        {"zh-CN UI + zh-CN locale", 0x0804, 0x0804},
        {"en-US UI + zh-CN locale (ACP=936)", 0x0409, 0x0804},
        {"en-US UI + en-US locale", 0x0409, 0x0409},
        {"zh-CN UI + en-US locale", 0x0804, 0x0409},
    };

    const WORD xmlIds[] = {131, 141};           // IDR_MAIN_XML (CN), IDR_MAIN_XML_EN (EN)
    const WORD pngIds[] = {130, 142, 138, 132}; // setup.png, setupEn.png, background.png, loginlogo.png
    const WORD licIds[] = {133, 143};           // License.txt (CN), UserLicense.txt (EN)
    const WORD pkgIds[] = {150, 151, 152, 160, 161, 170, 171, 181, 190};

    for (const LocaleCase& tc : cases) {
        SCOPED_TRACE(tc.name);
        ScopedThreadLocale guard(tc.uiLang, tc.locale);

        // Both CN and EN XML skins must resolve via DuiLib's exact resource type ("xml") and parse.
        for (WORD id : xmlIds) {
            std::vector<BYTE> data = LoadPeResource(mod.handle, id, L"xml");
            ASSERT_FALSE(data.empty()) << "FindResource failed for XML #" << id;
            CMarkup markup;
            ExpectMarkupLoads(data, std::string(tc.name) + " XML #" + std::to_string(id), markup);
        }

        // All PNG sprites/backgrounds/logo referenced by both skins must resolve and have valid PNG header.
        for (WORD id : pngIds) {
            std::vector<BYTE> data = LoadPeResource(mod.handle, id, L"png");
            ASSERT_FALSE(data.empty()) << "FindResource failed for PNG #" << id;
            EXPECT_TRUE(HasMagic(data, {0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A}))
                << "Invalid PNG signature for resource #" << id;
        }

        // Both CN and EN license agreements must resolve.
        for (WORD id : licIds) {
            std::vector<BYTE> data = LoadPeResource(mod.handle, id, L"REGCONTENT");
            ASSERT_FALSE(data.empty()) << "FindResource failed for REGCONTENT #" << id;
        }

        // Embedded Install.lua script must resolve.
        {
            std::vector<BYTE> data = LoadPeResource(mod.handle, 135, L"LUA_SCRIPT");
            ASSERT_FALSE(data.empty()) << "FindResource failed for LUA_SCRIPT #135";
        }

        // All 9 component 7z archives must resolve and start with the 7z signature.
        for (WORD id : pkgIds) {
            std::vector<BYTE> data = LoadPeResource(mod.handle, id, L"INSTALLSOFT");
            ASSERT_FALSE(data.empty()) << "FindResource failed for INSTALLSOFT #" << id;
            EXPECT_TRUE(HasMagic(data, {0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C}))
                << "Invalid 7z signature for INSTALLSOFT #" << id;
        }
    }
}

TEST(CompiledPeResources, TaijiMPC6UnInstallExeLoadsAllResourcesInChineseAndEnglishModes)
{
    const std::filesystem::path exePath = ResolveBinaryPath(
        L"KEELSETUP_TEST_UNINSTALL_EXE",
        std::filesystem::path("projects") / "TaijiMPC6" / "bin" / "x64" / "Release" / "UnInstall.exe");
    if (!std::filesystem::exists(exePath)) {
        GTEST_SKIP() << "Compiled UnInstall.exe not found at " << exePath.string()
                     << " (set KEELSETUP_TEST_UNINSTALL_EXE to override)";
    }

    ScopedDataModule mod(exePath);
    ASSERT_NE(mod.handle, nullptr) << "LoadLibraryExW failed, err=" << ::GetLastError();

    struct LocaleCase {
        const char* name;
        LANGID uiLang;
        LCID locale;
    };
    const LocaleCase cases[] = {
        {"zh-CN UI + zh-CN locale", 0x0804, 0x0804},
        {"en-US UI + zh-CN locale (ACP=936)", 0x0409, 0x0804},
        {"en-US UI + en-US locale", 0x0409, 0x0409},
    };

    for (const LocaleCase& tc : cases) {
        SCOPED_TRACE(tc.name);
        ScopedThreadLocale guard(tc.uiLang, tc.locale);

        std::vector<BYTE> xml = LoadPeResource(mod.handle, 109, L"xml");
        ASSERT_FALSE(xml.empty()) << "FindResource failed for UnInstall XML #109";
        CMarkup markup;
        ExpectMarkupLoads(xml, std::string(tc.name) + " UnInstall XML #109", markup);

        for (WORD id : {WORD(130), WORD(131)}) {
            std::vector<BYTE> png = LoadPeResource(mod.handle, id, L"png");
            ASSERT_FALSE(png.empty()) << "FindResource failed for UnInstall PNG #" << id;
            EXPECT_TRUE(HasMagic(png, {0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A}))
                << "Invalid PNG signature for UnInstall resource #" << id;
        }

        std::vector<BYTE> lua = LoadPeResource(mod.handle, 135, L"LUA_SCRIPT");
        ASSERT_FALSE(lua.empty()) << "FindResource failed for UnInstall LUA_SCRIPT #135";
    }
}

} // namespace

#ifndef USE_GTEST_MAIN
int main(int argc, char** argv)
{
    ::testing::InitGoogleTest(&argc, argv);
    return RUN_ALL_TESTS();
}
#endif
