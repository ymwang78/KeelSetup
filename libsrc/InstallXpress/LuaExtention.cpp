#include "stdafx.h"
#include <windows.h>
#include <wininet.h>
#pragma comment(lib, "Wininet.lib")
#include "Utility/TypeConvertUtil.h"
#include "LuaExtention.h"
#include "FileTextIO.h"
#include "HostVMConfig.h"
#include "RegistryValue.h"
#include "FileSecurity.h"
#include "PathProbe.h"
#include "ProcessOutput.h"
#include "ProcessPath.h"
#include "ServiceState.h"
#include "ServiceConfig.h"
#include <ShlObj_core.h>
#include <sstream>
#include <iostream>
#include <string>
#include <filesystem>
#include <sys/stat.h>
#include <sys/types.h>
#ifdef _WIN32
#include <direct.h>
#endif
#include <atlbase.h>

#include <shellapi.h>
#include "InstallXpress.h"
#include "MainFrame.h"
#include "UnZip7z.h"
#include "Utility/log.h"

#define DEBUG_LUAEXT

static DuiLib::CPaintManagerUI* _pPaintManager = NULL;

static void RunOnUiThread(const std::function<void()>& fn)
{
    CMainFrame* frame = CMainFrame::GetInstance();
    if (frame != nullptr) {
        frame->InvokeOnUiThread(fn);
    }
    else if (fn) {
        fn();
    }
}

static std::string _strVersion;

// Path to the per-installer state INI file (set during InstallLua construction)
static std::wstring _strStateFile;

static std::string luas_dumpstack(lua_State* L, const char* fname)
{
    int i, top;
    std::stringstream ss;
    ss << "dumpstack: 0x" << std::hex << L << " " << fname << std::endl;
    top = lua_gettop(L);
    for (i = top; i > 0; --i) {
        ss << "\t[" << i << "][" << luaL_typename(L, i) << "]: " << luaL_tolstring(L, i, NULL) << std::endl;
        lua_pop(L, 1);
    }
    return ss.str();
}

const HKEY _hRootKeyID[] = {
    HKEY_CLASSES_ROOT,
    HKEY_CURRENT_USER,
    HKEY_LOCAL_MACHINE,
    HKEY_USERS,
    HKEY_CURRENT_CONFIG
};

// 跨平台mkdir函数
inline int portable_mkdir(const TCHAR* path) {
#ifdef _WIN32
    return _wmkdir(path);
#else 
    return mkdir(path, 0755); // 使用Unix/Linux权限模式
#endif
}

bool mkdir_p(const std::wstring& path) {
    if (path.empty()) {
        return false;
    }

    std::error_code ec;
    if (std::filesystem::is_directory(path, ec)) {
        return true;
    }

    ec.clear();
    return std::filesystem::create_directories(path, ec) && !ec;
}

static INT CALLBACK BrowseCallbackProc(HWND hwnd, UINT uMsg, LPARAM lp, LPARAM pData)
{
    if (uMsg == BFFM_INITIALIZED) SendMessage(hwnd, BFFM_SETSELECTION, TRUE, pData);
    return 0;
}

CDuiString BrowseForFolder(HWND hwnd, CDuiString title, CDuiString folder)
{
    CDuiString ret;

    BROWSEINFO br;
    ZeroMemory(&br, sizeof(BROWSEINFO));
    br.lpfn = BrowseCallbackProc;
    br.ulFlags = BIF_RETURNONLYFSDIRS | BIF_NEWDIALOGSTYLE;
    br.hwndOwner = hwnd;
    br.lpszTitle = title;
    br.lParam = (LPARAM)(LPCTSTR)folder;

    LPITEMIDLIST pidl = NULL;
    if ((pidl = SHBrowseForFolder(&br)) != NULL) {
        wchar_t buffer[MAX_PATH];
        if (SHGetPathFromIDList(pidl, buffer)) ret = buffer;
    }

    return ret;
}



extern "C"
static int l_DiskFreeSpace(lua_State * L)
{
    const char* path = luaL_checkstring(L, 1);
    if (path == nullptr) {
        lua_pushnil(L);
        return 1;
    }
    ULARGE_INTEGER freeBytesAvailable;
    ULARGE_INTEGER totalNumberOfBytes;
    ULARGE_INTEGER totalNumberOfFreeBytes;

    if (path[0] == 0) {
        TCHAR str[MAX_PATH] = { 0 };
        GetSystemDirectory(str, MAX_PATH);
        if (GetDiskFreeSpaceEx(str, &freeBytesAvailable, &totalNumberOfBytes, &totalNumberOfFreeBytes)) {
            lua_pushinteger(L, freeBytesAvailable.QuadPart);
            return 1;
        }
    }
    else {
        if (GetDiskFreeSpaceEx(Utf82Unicode(path).c_str(), &freeBytesAvailable, &totalNumberOfBytes, &totalNumberOfFreeBytes)) {
            lua_pushinteger(L, freeBytesAvailable.QuadPart);
            return 1;
        }
    }
    lua_pushnil(L);
    return 1;

}

extern "C"
static int l_DuiEnable(lua_State * L)
{
    const char* ctrlName = luaL_checkstring(L, 1);
    if (ctrlName == nullptr || _pPaintManager == 0) {
        lua_pushboolean(L, false);
        return 1;
    }
    std::wstring wName = Utf82Unicode(ctrlName);
    const bool hasBool = lua_isboolean(L, 2);
    const bool setVal = hasBool ? (lua_toboolean(L, 2) != 0) : false;
    bool result = false;
    RunOnUiThread([&]() {
        DuiLib::CControlUI* pControl = dynamic_cast<DuiLib::CControlUI*>(_pPaintManager->FindControl(wName.c_str()));
        if (pControl == 0) {
            result = false;
            return;
        }
        if (hasBool) {
            pControl->SetEnabled(setVal);
            result = true;
        }
        else {
            result = pControl->IsEnabled();
        }
    });
    lua_pushboolean(L, result);
    return 1;
}

extern "C"
static int l_DuiMessage(lua_State* L)
{
    lua_Integer message_id = lua_tointeger(L, 1);
    lua_Integer message_wparam = lua_tointeger(L, 2);
    lua_Integer message_lparam = lua_tointeger(L, 3);
    if (_pPaintManager == 0) {
        lua_pushboolean(L, false);
        return 1;
    }
    ::PostMessage(_pPaintManager->GetPaintWindow(), (UINT)message_id, (WPARAM)message_wparam, (LPARAM)message_lparam);
    return 0;
}

extern "C"
static int l_DuiOptionSelect(lua_State* L)
{
    const char* btnName = luaL_checkstring(L, 1);
    if (btnName == nullptr || _pPaintManager == 0) {
        lua_pushboolean(L, false);
        return 1;
    }
    std::wstring wName = Utf82Unicode(btnName);
    const bool hasBool = lua_isboolean(L, 2);
    const bool setVal = hasBool ? (lua_toboolean(L, 2) != 0) : false;
    const bool notify = !lua_isboolean(L, 3) || (lua_toboolean(L, 3) != 0);
    bool result = false;
    RunOnUiThread([&]() {
        DuiLib::COptionUI* pOptionUI = dynamic_cast<DuiLib::COptionUI*>(_pPaintManager->FindControl(wName.c_str()));
        if (pOptionUI == 0) {
            result = false;
            return;
        }
        if (hasBool) {
            // DuiOptionSelect(name, selected, false) changes the option without sending
            // selectchanged, so a script that syncs related options from OnSelChanged is not
            // re-entered for every option it sets.
            pOptionUI->Selected(setVal, notify);
            result = true;
        }
        else {
            result = pOptionUI->IsSelected();
        }
    });
    lua_pushboolean(L, result);
    return 1;
}

// DuiAttribute(name, attribute, value): sets any skin XML attribute of a control at run time,
// e.g. an option's foreimage. Returns false when the control does not exist.
extern "C"
static int l_DuiAttribute(lua_State* L)
{
    const char* ctrlName = luaL_checkstring(L, 1);
    const char* attrName = luaL_checkstring(L, 2);
    const char* attrValue = luaL_checkstring(L, 3);
    if (ctrlName == nullptr || attrName == nullptr || attrValue == nullptr || _pPaintManager == 0) {
        lua_pushboolean(L, false);
        return 1;
    }
    std::wstring wName = Utf82Unicode(ctrlName);
    std::wstring wAttr = Utf82Unicode(attrName);
    std::wstring wVal = Utf82Unicode(attrValue);
    bool ok = false;
    RunOnUiThread([&]() {
        DuiLib::CControlUI* pControl = _pPaintManager->FindControl(wName.c_str());
        if (pControl == 0) {
            ok = false;
            return;
        }
        pControl->SetAttribute(wAttr.c_str(), wVal.c_str());
        pControl->Invalidate();
        ok = true;
    });
    lua_pushboolean(L, ok);
    return 1;
}

extern "C"
static int l_DuiProgress(lua_State * L)
{
    const char* ctrlName = luaL_checkstring(L, 1);
    if (ctrlName == nullptr || _pPaintManager == 0) {
        lua_pushnil(L);
        return 1;
    }
    std::wstring wName = Utf82Unicode(ctrlName);
    const bool isGet = lua_isnone(L, 2);
    const bool isSetInt = !isGet && lua_isinteger(L, 2);
    const int setVal = isSetInt ? (int)lua_tointeger(L, 2) : 0;
    const bool hasText = isSetInt && lua_isstring(L, 3);
    std::wstring wText = hasText ? Utf82Unicode(luaL_checkstring(L, 3)) : std::wstring();
    bool found = false;
    int gotVal = 0;
    RunOnUiThread([&]() {
        DuiLib::CProgressUI* pControl = dynamic_cast<DuiLib::CProgressUI*>(_pPaintManager->FindControl(wName.c_str()));
        if (pControl == 0) {
            found = false;
            return;
        }
        found = true;
        if (isGet) {
            gotVal = pControl->GetValue();
        }
        else if (isSetInt) {
            pControl->SetValue(setVal);
            if (hasText) {
                pControl->SetText(wText.c_str());
            }
        }
    });
    if (!found) {
        if (isGet) lua_pushinteger(L, 0);
        else lua_pushboolean(L, false);
        return 1;
    }
    if (isGet) {
        lua_pushinteger(L, gotVal);
        return 1;
    }
    lua_pushboolean(L, isSetInt);
    return 1;
}

extern "C"
static int l_DuiSetBkImage(lua_State * L)
{
    const char* ctrlName = luaL_checkstring(L, 1);
    const char* imgDesc = luaL_checkstring(L, 2);
    if (ctrlName == nullptr || imgDesc == nullptr || _pPaintManager == 0) {
        lua_pushboolean(L, false);
        return 1;
    }
    std::wstring wName = Utf82Unicode(ctrlName);
    std::wstring wImg = Utf82Unicode(imgDesc);
    bool ok = false;
    RunOnUiThread([&]() {
        DuiLib::CControlUI* pControl = dynamic_cast<DuiLib::CControlUI*>(_pPaintManager->FindControl(wName.c_str()));
        if (pControl) {
            pControl->SetBkImage(wImg.c_str());
            ok = true;
        }
    });
    lua_pushboolean(L, ok);
    return 1;
}

extern "C"
static int l_DuiText(lua_State * L)
{
    const char* ctrlName = luaL_checkstring(L, 1);
    if (ctrlName == nullptr || _pPaintManager == 0) {
        lua_pushboolean(L, false);
        return 1;
    }
    std::wstring wName = Utf82Unicode(ctrlName);
    if (lua_isnoneornil(L, 2)) {
        std::string utf8Text;
        RunOnUiThread([&]() {
            DuiLib::CControlUI* pControl = dynamic_cast<DuiLib::CControlUI*>(_pPaintManager->FindControl(wName.c_str()));
            if (pControl != 0) {
                CDuiString text = pControl->GetText();
                utf8Text = UnicodeToUtf8(std::wstring(text));
            }
        });
        lua_pushstring(L, utf8Text.c_str());
        return 1;
    }
    else if (lua_isinteger(L, 2)) {
        int nID = (int)lua_tointeger(L, 2);
        std::wstring rcType = lua_isstring(L, 3) ? Utf82Unicode(lua_tostring(L, 3)) : L"REGCONTENT";
        bool ok = false;
        RunOnUiThread([&]() {
            DuiLib::CControlUI* pControl = dynamic_cast<DuiLib::CControlUI*>(_pPaintManager->FindControl(wName.c_str()));
            if (pControl == 0) return;
            HRSRC hResource = ::FindResource(_pPaintManager->GetResourceDll(), MAKEINTRESOURCE(nID), rcType.c_str());
            if (hResource == NULL) return;
            HGLOBAL hGlobal = ::LoadResource(_pPaintManager->GetResourceDll(), hResource);
            if (hGlobal == NULL) {
#if defined(WIN32) && !defined(UNDER_CE)
                ::FreeResource(hResource);
#endif
                return;
            }
            DWORD dwSize = ::SizeofResource(_pPaintManager->GetResourceDll(), hResource);
            if (dwSize == 0) return;
            std::unique_ptr<char[]> pRegContent(new char[dwSize + 1]);
            memset(pRegContent.get(), 0, dwSize + 1);
            ::CopyMemory(pRegContent.get(), (char*)::LockResource(hGlobal), dwSize);
#if defined(WIN32) && !defined(UNDER_CE)
            ::FreeResource(hResource);
#endif
            std::string strText(pRegContent.get());
            std::wstring wstrContent = CTypeConvertUtil::StringToWstring(strText);
            pControl->SetText(wstrContent.c_str());
            ok = true;
        });
        lua_pushboolean(L, ok);
        return 1;
    }
    else if (lua_isstring(L, 2)) {
        std::wstring wText = Utf82Unicode(luaL_checkstring(L, 2));
        bool ok = false;
        RunOnUiThread([&]() {
            DuiLib::CControlUI* pControl = dynamic_cast<DuiLib::CControlUI*>(_pPaintManager->FindControl(wName.c_str()));
            if (pControl != 0) {
                pControl->SetText(wText.c_str());
                ok = true;
            }
        });
        lua_pushboolean(L, ok);
        return 1;
    }
    lua_pushboolean(L, false);
    return 1;
}

extern "C"
static int l_DuiTextColor(lua_State * L)
{
    const char* ctrlName = luaL_checkstring(L, 1);
    if (ctrlName == nullptr || _pPaintManager == 0) {
        lua_pushboolean(L, false);
        return 1;
    }
    std::wstring wName = Utf82Unicode(ctrlName);
    const bool isGet = lua_isnone(L, 2);
    const bool isSetInt = !isGet && lua_isinteger(L, 2);
    const DWORD colorVal = isSetInt ? (DWORD)lua_tointeger(L, 2) : 0;
    bool found = false;
    DWORD gotColor = 0;
    RunOnUiThread([&]() {
        DuiLib::CControlUI* pControl = dynamic_cast<DuiLib::CControlUI*>(_pPaintManager->FindControl(wName.c_str()));
        if (pControl == 0) {
            found = false;
            return;
        }
        found = true;
        if (isGet) {
            gotColor = pControl->GetTextColor();
        }
        else if (isSetInt) {
            pControl->SetTextColor(colorVal);
        }
    });
    if (!found) {
        if (isGet) lua_pushinteger(L, 0);
        else lua_pushboolean(L, false);
        return 1;
    }
    if (isGet) {
        lua_pushinteger(L, gotColor);
        return 1;
    }
    lua_pushboolean(L, isSetInt);
    return 1;
}

extern "C"
static int l_DuiVisible(lua_State * L)
{
    const char* ctrlName = luaL_checkstring(L, 1);
    if (ctrlName == nullptr || _pPaintManager == 0) {
        lua_pushboolean(L, false);
        return 1;
    }
    std::wstring wName = Utf82Unicode(ctrlName);
    const bool hasBool = lua_isboolean(L, 2);
    const bool setVal = hasBool ? (lua_toboolean(L, 2) != 0) : false;
    bool result = false;
    RunOnUiThread([&]() {
        DuiLib::CControlUI* pControl = dynamic_cast<DuiLib::CControlUI*>(_pPaintManager->FindControl(wName.c_str()));
        if (pControl == 0) {
            result = false;
            return;
        }
        if (hasBool) {
            pControl->SetVisible(setVal);
            result = true;
        }
        else {
            result = pControl->IsVisible();
        }
    });
    lua_pushboolean(L, result);
    return 1;
}

extern "C"
static int l_DuiTabSelect(lua_State * L)
{
    const char* ctrlName = luaL_checkstring(L, 1);
    if (ctrlName == nullptr || _pPaintManager == 0) {
        lua_pushboolean(L, false);
        return 1;
    }
    std::wstring wName = Utf82Unicode(ctrlName);
    const bool isSetInt = lua_isinteger(L, 2);
    const int tabIdx = isSetInt ? (int)lua_tointeger(L, 2) : 0;
    bool found = false;
    bool setOk = false;
    int curSel = 0;
    RunOnUiThread([&]() {
        DuiLib::CTabLayoutUI* pControl = dynamic_cast<DuiLib::CTabLayoutUI*>(_pPaintManager->FindControl(wName.c_str()));
        if (pControl == 0) {
            found = false;
            return;
        }
        found = true;
        if (isSetInt) {
            setOk = pControl->SelectItem(tabIdx);
        }
        else {
            curSel = pControl->GetCurSel();
        }
    });
    if (!found) {
        lua_pushboolean(L, false);
        return 1;
    }
    if (isSetInt) {
        lua_pushboolean(L, setOk);
        return 1;
    }
    lua_pushinteger(L, curSel);
    return 1;
}

extern "C"
static int l_DuiWindowPos(lua_State * L)
{
    const char* ctrlName = luaL_checkstring(L, 1);
    if (ctrlName == nullptr || _pPaintManager == 0) {
        lua_pushboolean(L, false);
        return 1;
    }
    const bool isMainFrame = (0 == strcmp(ctrlName, "_MainFrame"));
    std::wstring wName = isMainFrame ? std::wstring() : Utf82Unicode(ctrlName);
    const bool isGet = lua_isnone(L, 2);
    const bool isSet = lua_isinteger(L, 2) && lua_isinteger(L, 3) && lua_isinteger(L, 4) && lua_isinteger(L, 5);
    const LONG x = isSet ? (LONG)lua_tointeger(L, 2) : 0;
    const LONG y = isSet ? (LONG)lua_tointeger(L, 3) : 0;
    const LONG w = isSet ? (LONG)lua_tointeger(L, 4) : 0;
    const LONG h = isSet ? (LONG)lua_tointeger(L, 5) : 0;
    bool found = false;
    bool setOk = false;
    RECT rc{};
    RunOnUiThread([&]() {
        if (isMainFrame) {
            HWND hWnd = _pPaintManager->GetPaintWindow();
            if (!::IsWindow(hWnd)) {
                found = false;
                return;
            }
            found = true;
            if (isGet) {
                GetWindowRect(hWnd, &rc);
            }
            else if (isSet) {
                ::SetWindowPos(hWnd, NULL, x, y, w, h, SWP_NOMOVE | SWP_NOZORDER);
                setOk = true;
            }
        }
        else {
            DuiLib::CControlUI* pControl = dynamic_cast<DuiLib::CControlUI*>(_pPaintManager->FindControl(wName.c_str()));
            if (pControl == 0) {
                found = false;
                return;
            }
            found = true;
            if (isGet) {
                rc = pControl->GetPos();
            }
            else if (isSet) {
                pControl->SetPos(RECT{ x, y, w, h });
                setOk = true;
            }
        }
    });
    if (!found) {
        if (isGet || lua_isnil(L, 2)) lua_pushinteger(L, 0);
        else lua_pushboolean(L, false);
        return 1;
    }
    if (isGet) {
        lua_pushinteger(L, rc.left);
        lua_pushinteger(L, rc.top);
        lua_pushinteger(L, rc.right - rc.left);
        lua_pushinteger(L, rc.bottom - rc.top);
        return 4;
    }
    lua_pushboolean(L, setOk);
    return 1;
}


extern "C"
static int l_FilePathChoose(lua_State * L)
{
    const char* title = luaL_checkstring(L, 1);
    const char* defaultPath = luaL_checkstring(L, 2);
    if (title == nullptr || _pPaintManager == 0) {
        lua_pushnil(L);
        return 1;
    }
    if (defaultPath == nullptr) {
        defaultPath = "";
    }
    CDuiString str = BrowseForFolder(_pPaintManager->GetPaintWindow(), Utf82Unicode(title).c_str(), Utf82Unicode(defaultPath).c_str());
    lua_pushstring(L, UnicodeToUtf8(std::wstring(str)).c_str());
    return 1;
}

extern "C"
static int l_FilePathCreateShortCut(lua_State * L)
{
    const char* lnk = luaL_checkstring(L, 1);
    const char* target = luaL_checkstring(L, 2);
    const char* workdir = luaL_checkstring(L, 3);
    const char* description = luaL_checkstring(L, 4);

    APPLOG(LOG_TRACE)("%s: %s\n", "FilePathCreateShortCut", lnk);

    if (lnk == nullptr || target == nullptr || workdir == nullptr || description == nullptr) {
        lua_pushboolean(L, false);
        return 1;
    }

    HRESULT result;
    IShellLink* plink;
    IPersistFile* ppf;
    result = CoCreateInstance(CLSID_ShellLink, NULL, CLSCTX_INPROC_SERVER, IID_IShellLink, (void**)&plink);
    if (FAILED(result) || NULL == plink) {
        lua_pushboolean(L, false);
        return 1;
    }

    result = plink->QueryInterface(IID_IPersistFile, (void**)&ppf);
    if (FAILED(result)) {
        plink->Release();
        lua_pushboolean(L, false);
        return 1;
    }

    plink->SetPath(Utf82Unicode(target).c_str());
    plink->SetWorkingDirectory(Utf82Unicode(workdir).c_str());
    plink->SetDescription(Utf82Unicode(description).c_str());

    if (SUCCEEDED(ppf->Save(Utf82Unicode(lnk).c_str(), TRUE))) {
        ppf->Release();
        plink->Release();
        lua_pushboolean(L, true);
        return 1;
    }
    ppf->Release();
    plink->Release();
    lua_pushboolean(L, false);
    return 1;
}

extern "C" static int l_FilePathCopy(lua_State* L) {
    const char* srcPath = luaL_checkstring(L, 1);
    const char* destPath = luaL_checkstring(L, 2);
    BOOL overwrite = TRUE;
    if (lua_isboolean(L, 3)) {
        overwrite = lua_toboolean(L, 3) ? TRUE : FALSE;
    }
    APPLOG(LOG_TRACE)("%s: %s -> %s\n", "FilePathCopy", srcPath, destPath);
    if (srcPath == nullptr || destPath == nullptr) {
        lua_pushboolean(L, false);
        return 1;
    }
    BOOL ret = CopyFile(Utf82Unicode(srcPath).c_str(), Utf82Unicode(destPath).c_str(), overwrite);
    DWORD error = ret ? ERROR_SUCCESS : GetLastError();
    lua_pushboolean(L, ret);
    lua_pushinteger(L, error);
    return 2;
}

extern "C"
static int l_FilePathDelete(lua_State * L)
{
    const char* path = luaL_checkstring(L, 1);

    APPLOG(LOG_TRACE)("%s: %s\n", "FilePathDelete", path);

    if (path == nullptr) {
        lua_pushboolean(L, false);
        return 1;
    }
    DWORD attributes = GetFileAttributes(Utf82Unicode(path).c_str());

    if (attributes == INVALID_FILE_ATTRIBUTES) {
        lua_pushboolean(L, false);
        return 1;
    }

    if (attributes & FILE_ATTRIBUTE_DIRECTORY) {
        if (DeleteDirectory(Utf82Unicode(path).c_str())) {
            lua_pushboolean(L, true);
            return 1;
        }
    }
    else {
        // DeleteFile refuses read-only files; clear the flag first, as DeleteDirectory does for
        // the files it removes.
        if (attributes & FILE_ATTRIBUTE_READONLY) {
            SetFileAttributes(Utf82Unicode(path).c_str(), attributes & ~FILE_ATTRIBUTE_READONLY);
        }
        if (DeleteFile(Utf82Unicode(path).c_str())) {
            lua_pushboolean(L, true);
            return 1;
        }
    }

    lua_pushboolean(L, false);
    return 1;
}

extern "C"
static int l_FilePathExists(lua_State * L)
{
    const char* path = luaL_checkstring(L, 1);
    if (path == nullptr) {
        lua_pushboolean(L, false);
        return 1;
    }
    DWORD attributes = GetFileAttributes(Utf82Unicode(path).c_str());
    if (attributes == INVALID_FILE_ATTRIBUTES) {
        lua_pushboolean(L, false);
        return 1;
    }
    lua_pushboolean(L, true);
    return 1;
}

// FilePathProbe(path): "file" or "dir" when the path is there; false and the Win32 error when it
// is not (ERROR_FILE_NOT_FOUND or ERROR_PATH_NOT_FOUND only); nil and the Win32 error when its
// attributes cannot be read (ERROR_ACCESS_DENIED, ...), so it may be there. See PathProbe.h.
static int l_FilePathProbe(lua_State* L)
{
    const PathProbeResult probe = probePath(Utf82Unicode(luaL_checkstring(L, 1)));
    switch (probe.kind) {
    case PathProbeResult::File:
        lua_pushstring(L, "file");
        return 1;
    case PathProbeResult::Directory:
        lua_pushstring(L, "dir");
        return 1;
    case PathProbeResult::Missing:
        lua_pushboolean(L, false);
        lua_pushinteger(L, probe.error);
        return 2;
    default:
        lua_pushnil(L);
        lua_pushinteger(L, probe.error);
        return 2;
    }
}

static int l_HostVMSubvmNames(lua_State* L)
{
    std::wstring path = Utf82Unicode(luaL_checkstring(L, 1));
    const wchar_t* root = lua_toboolean(L, 2) ? L"hostvm_fragment" : L"hostvm_server";
    std::vector<std::wstring> names;
    if (!readHostVMSubvmNames(path, root, names)) {
        lua_pushnil(L);
        return 1;
    }
    lua_newtable(L);
    int index = 1;
    for (const auto& name : names) {
        lua_pushstring(L, UnicodeToUtf8(name).c_str());
        lua_rawseti(L, -2, index++);
    }
    return 1;
}

// HostVMSubvmTypes(path, isFragment): {{vmname, vmtype}, ...} of the active subvm_info elements of a
// main config (isFragment false) or a keelhost.d fragment (true), in order, vmtype "" when absent;
// nil when the file cannot be read or does not have that root.
static int l_HostVMSubvmTypes(lua_State* L)
{
    std::wstring path = Utf82Unicode(luaL_checkstring(L, 1));
    const wchar_t* root = lua_toboolean(L, 2) ? L"hostvm_fragment" : L"hostvm_server";
    std::vector<std::pair<std::wstring, std::wstring>> subvms;
    if (!readHostVMSubvmTypes(path, root, subvms)) {
        lua_pushnil(L);
        return 1;
    }
    lua_newtable(L);
    int index = 1;
    for (const auto& subvm : subvms) {
        lua_newtable(L);
        lua_pushstring(L, UnicodeToUtf8(subvm.first).c_str());
        lua_rawseti(L, -2, 1);
        lua_pushstring(L, UnicodeToUtf8(subvm.second).c_str());
        lua_rawseti(L, -2, 2);
        lua_rawseti(L, -2, index++);
    }
    return 1;
}

static int l_HostVMPyVmPaths(lua_State* L)
{
    std::wstring path = Utf82Unicode(luaL_checkstring(L, 1));
    const wchar_t* root = lua_toboolean(L, 2) ? L"hostvm_fragment" : L"hostvm_server";
    std::vector<std::wstring> vmpaths;
    if (!readHostVMPyVmPaths(path, root, vmpaths)) {
        lua_pushnil(L);
        return 1;
    }
    lua_newtable(L);
    int index = 1;
    for (const auto& vmpath : vmpaths) {
        lua_pushstring(L, UnicodeToUtf8(vmpath).c_str());
        lua_rawseti(L, -2, index++);
    }
    return 1;
}

// HostVMInfoAttribute(path, name[, element]): the attribute of hostvm_info (or `element`) in a
// main config (keelhost.xml / hostvm.xml), e.g. projects_dir; false when the element lacks it,
// nil when the file cannot be read or is not a main config.
static int l_HostVMInfoAttribute(lua_State* L)
{
    std::wstring path = Utf82Unicode(luaL_checkstring(L, 1));
    std::wstring name = Utf82Unicode(luaL_checkstring(L, 2));
    std::wstring element = lua_isstring(L, 3) ? Utf82Unicode(lua_tostring(L, 3)) : L"hostvm_info";
    std::wstring value;
    bool found = false;
    if (!readHostVMElementAttribute(path, element.c_str(), name.c_str(), value, found)) {
        lua_pushnil(L);
    } else if (!found) {
        lua_pushboolean(L, false);
    } else {
        lua_pushstring(L, UnicodeToUtf8(value).c_str());
    }
    return 1;
}

// FilePathSecure(path, usersCanRead[, privateSubdirs]): makes path (created as needed) a directory
// only SYSTEM and Administrators can change, for a LocalSystem service to run from; the names in
// the optional table privateSubdirs ({"Data"}) give Users no access at any point. See
// secureDirectory() in FileSecurity.h. Returns true, or false, the path that made it refuse and a
// Win32 error code (ERROR_REPARSE_POINT_ENCOUNTERED for a junction or link, ERROR_INVALID_OWNER for
// something another user owns, ERROR_BAD_PATHNAME for anything but an absolute path on a drive).
static int l_FilePathSecure(lua_State* L)
{
    const char* path = luaL_checkstring(L, 1);
    const bool usersCanRead = lua_toboolean(L, 2) != 0;
    std::vector<std::wstring> privateSubdirs;
    if (lua_istable(L, 3)) {
        const lua_Integer count = luaL_len(L, 3);
        for (lua_Integer i = 1; i <= count; ++i) {
            lua_rawgeti(L, 3, i);
            if (lua_isstring(L, -1))
                privateSubdirs.push_back(Utf82Unicode(lua_tostring(L, -1)));
            lua_pop(L, 1);
        }
    }
    APPLOG(LOG_TRACE)("%s: %s, users %s, %d private\n", "FilePathSecure", path, usersCanRead ? "read" : "none",
                      (int)privateSubdirs.size());
    SecureDirectoryResult result = secureDirectory(Utf82Unicode(path), usersCanRead, privateSubdirs);
    lua_pushboolean(L, result.ok);
    if (result.ok)
        return 1;
    APPLOG(LOG_ERROR)("FilePathSecure refused %s: error %lu\n", UnicodeToUtf8(result.problem).c_str(), result.error);
    lua_pushstring(L, UnicodeToUtf8(result.problem).c_str());
    lua_pushinteger(L, result.error);
    return 3;
}

// FilePathCreateInheriting(path): creates path (and missing parents) with inherited permissions,
// refusing what FilePathSecure refuses on the way. Returns true, or false, path, Win32 error.
static int l_FilePathCreateInheriting(lua_State* L)
{
    SecureDirectoryResult result = createInheritingDirectory(Utf82Unicode(luaL_checkstring(L, 1)));
    lua_pushboolean(L, result.ok);
    if (result.ok)
        return 1;
    lua_pushstring(L, UnicodeToUtf8(result.problem).c_str());
    lua_pushinteger(L, result.error);
    return 3;
}

// FilePathIsHardened(path): whether path has exactly the permissions FilePathSecure(path, true)
// gives, or gave before it was interrupted; nil plus a Win32 error when they cannot be read.
static int l_FilePathIsHardened(lua_State* L)
{
    bool hardened = false;
    DWORD error = isHardenedDirectory(Utf82Unicode(luaL_checkstring(L, 1)), hardened);
    if (error != ERROR_SUCCESS) {
        lua_pushnil(L);
        lua_pushinteger(L, error);
        return 2;
    }
    lua_pushboolean(L, hardened);
    return 1;
}

// FilePathRestoreInheritance(path[, subdirs]): undoes FilePathSecure on path and the listed
// subdirectories where their permissions are still exactly an installer's; anything else is left as
// it is. See restoreInheritance() in FileSecurity.h. Returns how many directories inherit again, and
// the first path that failed with its Win32 error (nil, 0 when none did).
static int l_FilePathRestoreInheritance(lua_State* L)
{
    const char* path = luaL_checkstring(L, 1);
    std::vector<std::wstring> subdirs;
    if (!lua_isnoneornil(L, 2)) {
        luaL_checktype(L, 2, LUA_TTABLE);
        const lua_Integer count = luaL_len(L, 2);
        for (lua_Integer i = 1; i <= count; ++i) {
            lua_rawgeti(L, 2, i);
            if (lua_isstring(L, -1))
                subdirs.push_back(Utf82Unicode(lua_tostring(L, -1)));
            lua_pop(L, 1);
        }
    }
    RestoreInheritanceResult result = restoreInheritance(Utf82Unicode(path), subdirs);
    lua_pushinteger(L, result.restored);
    if (result.error == ERROR_SUCCESS)
        lua_pushnil(L);
    else
        lua_pushstring(L, UnicodeToUtf8(result.problem).c_str());
    lua_pushinteger(L, result.error);
    return 3;
}

// FilePathAllowUsersModify(path, isDirectory[, rejectNestedLinks]): lets Users modify that file,
// or that directory and what is in it, created when missing; nothing around it changes. See
// allowUsersModify() in FileSecurity.h. Returns true, or false, the refused path and Win32 error.
static int l_FilePathAllowUsersModify(lua_State* L)
{
    const bool rejectNestedLinks = !lua_isnoneornil(L, 3) && lua_toboolean(L, 3) != 0;
    SecureDirectoryResult result = allowUsersModify(
        Utf82Unicode(luaL_checkstring(L, 1)), lua_toboolean(L, 2) != 0, rejectNestedLinks);
    lua_pushboolean(L, result.ok);
    if (result.ok)
        return 1;
    lua_pushstring(L, UnicodeToUtf8(result.problem).c_str());
    lua_pushinteger(L, result.error);
    return 3;
}

// Unlike recursive FilePathMkdir, this fails if another initialization already owns the marker.
static int l_FilePathCreateDirectory(lua_State* L)
{
    BOOL result = CreateDirectoryW(Utf82Unicode(luaL_checkstring(L, 1)).c_str(), nullptr);
    lua_pushboolean(L, result);
    return 1;
}

// Returns immediate file names, or nil plus a Win32 error on enumeration failure.
static int l_FilePathListFiles(lua_State* L)
{
    std::wstring directory = Utf82Unicode(luaL_checkstring(L, 1));
    std::wstring pattern = directory + L"\\*";
    WIN32_FIND_DATAW entry = {};
    HANDLE search = FindFirstFileW(pattern.c_str(), &entry);
    if (search == INVALID_HANDLE_VALUE) {
        DWORD error = GetLastError();
        if (error == ERROR_FILE_NOT_FOUND) {
            lua_newtable(L);
            return 1;
        }
        lua_pushnil(L);
        lua_pushinteger(L, error);
        return 2;
    }
    lua_newtable(L);
    int index = 1;
    do {
        if (!(entry.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) {
            lua_pushstring(L, UnicodeToUtf8(entry.cFileName).c_str());
            lua_rawseti(L, -2, index++);
        }
    } while (FindNextFileW(search, &entry));
    DWORD error = GetLastError();
    FindClose(search);
    if (error != ERROR_NO_MORE_FILES) {
        lua_pop(L, 1);
        lua_pushnil(L);
        lua_pushinteger(L, error);
        return 2;
    }
    return 1;
}

// Returns immediate subdirectory names (excluding "." and ".."), or nil plus a Win32 error.
static int l_FilePathListDirs(lua_State* L)
{
    std::wstring directory = Utf82Unicode(luaL_checkstring(L, 1));
    std::wstring pattern = directory + L"\\*";
    WIN32_FIND_DATAW entry = {};
    HANDLE search = FindFirstFileW(pattern.c_str(), &entry);
    if (search == INVALID_HANDLE_VALUE) {
        DWORD error = GetLastError();
        if (error == ERROR_FILE_NOT_FOUND) {
            lua_newtable(L);
            return 1;
        }
        lua_pushnil(L);
        lua_pushinteger(L, error);
        return 2;
    }
    lua_newtable(L);
    int index = 1;
    do {
        if ((entry.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) &&
            wcscmp(entry.cFileName, L".") != 0 && wcscmp(entry.cFileName, L"..") != 0) {
            lua_pushstring(L, UnicodeToUtf8(entry.cFileName).c_str());
            lua_rawseti(L, -2, index++);
        }
    } while (FindNextFileW(search, &entry));
    DWORD error = GetLastError();
    FindClose(search);
    if (error != ERROR_NO_MORE_FILES) {
        lua_pop(L, 1);
        lua_pushnil(L);
        lua_pushinteger(L, error);
        return 2;
    }
    return 1;
}

// Atomically moves/renames a file or directory on the same volume without overwriting an existing destination.
static int l_FilePathMove(lua_State* L)
{
    const char* srcPath = luaL_checkstring(L, 1);
    const char* dstPath = luaL_checkstring(L, 2);
    APPLOG(LOG_TRACE)("%s: %s -> %s\n", "FilePathMove", srcPath, dstPath);
    BOOL ok = MoveFileExW(Utf82Unicode(srcPath).c_str(), Utf82Unicode(dstPath).c_str(), 0);
    DWORD error = ok ? ERROR_SUCCESS : GetLastError();
    lua_pushboolean(L, ok);
    lua_pushinteger(L, error);
    return 2;
}

// Reads a UTF-8 text file (up to 4 MiB) using Win32 wide APIs so non-ASCII paths work reliably.
// Returns content on success, or nil, win32Error on failure.
static int l_FileReadText(lua_State* L)
{
    std::wstring path = Utf82Unicode(luaL_checkstring(L, 1));
    std::string content;
    DWORD error = ERROR_SUCCESS;
    if (!installx_io::readFileTextUtf8(path, content, error)) {
        lua_pushnil(L);
        lua_pushinteger(L, error);
        return 2;
    }
    lua_pushlstring(L, content.data(), content.size());
    return 1;
}

// Atomically writes UTF-8 text to a file (same-directory temp file + FlushFileBuffers +
// MoveFileExW replace). Returns true, 0 on success, or false, win32Error on failure.
static int l_FileWriteText(lua_State* L)
{
    std::wstring path = Utf82Unicode(luaL_checkstring(L, 1));
    size_t length = 0;
    const char* data = luaL_checklstring(L, 2, &length);
    DWORD error = ERROR_SUCCESS;
    bool ok = installx_io::writeFileTextAtomic(path, data, length, error);
    lua_pushboolean(L, ok);
    lua_pushinteger(L, error);
    return 2;
}

extern "C"
static int l_FilePathGetSpecialLocation(lua_State * L)
{
    int nFolder = (int)lua_tointeger(L, 1);
    if (nFolder < 0 || nFolder > 0x8000) {
        lua_pushnil(L);
        return 1;
    }

    wchar_t szPath[MAX_PATH] = { 0 };

    if (SUCCEEDED(SHGetFolderPath(NULL,
        nFolder | CSIDL_FLAG_CREATE,
        NULL,
        0,
        szPath)))
    {
        lua_pushstring(L, UnicodeToUtf8(szPath).c_str());
        return 1;
    }

    lua_pushnil(L);
    return 1;
}

extern "C"
static int l_FilePathSaveResource(lua_State* L)
{
    lua_Integer resourceID = luaL_checkinteger(L, 1);
    const char* resourceType = luaL_checkstring(L, 2);
    const char* destPath = luaL_checkstring(L, 3);

    APPLOG(LOG_TRACE)("%s: %lld, %s -> %s\n", "FilePathSaveResource", resourceID, resourceType, destPath);

    if (resourceID <= 0 || resourceType == nullptr || destPath == nullptr || _pPaintManager == 0) {
        lua_pushboolean(L, false);
        return 1;
    }

    HRSRC hResource = ::FindResource(
        _pPaintManager->GetResourceDll(),
        MAKEINTRESOURCE((int)resourceID),
        Utf82Unicode(resourceType).c_str());
    if (hResource == NULL) {
        lua_pushboolean(L, false);
        return 1;
    }

    HGLOBAL hGlobal = ::LoadResource(_pPaintManager->GetResourceDll(), hResource);
    if (hGlobal == NULL) {
        lua_pushboolean(L, false);
        return 1;
    }

    DWORD size = ::SizeofResource(_pPaintManager->GetResourceDll(), hResource);
    const void* data = ::LockResource(hGlobal);
    if (data == nullptr || size == 0) {
        lua_pushboolean(L, false);
        return 1;
    }

    HANDLE hFile = ::CreateFileW(
        Utf82Unicode(destPath).c_str(),
        GENERIC_WRITE,
        0,
        NULL,
        CREATE_ALWAYS,
        FILE_ATTRIBUTE_NORMAL,
        NULL);
    if (hFile == INVALID_HANDLE_VALUE) {
        lua_pushboolean(L, false);
        return 1;
    }

    DWORD written = 0;
    BOOL ok = ::WriteFile(hFile, data, size, &written, NULL);
    ::CloseHandle(hFile);

    lua_pushboolean(L, ok && written == size);
    return 1;
}

extern "C"
static int l_FilePathMakeDir(lua_State * L)
{
    const char* path = luaL_checkstring(L, 1);
    if (path == nullptr) {
        lua_pushboolean(L, false);
        return 1;
    }
    if (mkdir_p(Utf82Unicode(path).c_str())) {
        lua_pushboolean(L, true);
        return 1;
    }
    lua_pushboolean(L, false);
    return 1;

}

// FilePathUnzip(resourceIDs | jobs, dir[, skipPrefixes]) or FilePathUnzip(resourceID, dir[, notifyID]):
// true when extraction started, or (called from the PrepareInstall worker) was queued to start
// once that function returns. FilePathUnzip(path, dir) is not implemented and returns false.
extern "C"
static int l_FilePathUnzipAsync(lua_State * L)
{
    if (CMainFrame::GetInstance() == nullptr) {
        lua_pushboolean(L, false);
        return 1;
    }
    if (lua_istable(L, 1)) {
        std::vector<UINT> resourceIDs;
        std::vector<InstallXpress_UnzipJob> jobs;
        std::vector<std::wstring> skipPrefixes;
        lua_pushnil(L);
        while (lua_next(L, 1) != 0) {
            if (lua_isinteger(L, -1)) {
                resourceIDs.push_back((UINT)lua_tointeger(L, -1));
            }
            else if (lua_istable(L, -1)) {
                InstallXpress_UnzipJob job;

                lua_getfield(L, -1, "res");
                if (lua_isinteger(L, -1))
                    job.resourceID = (UINT)lua_tointeger(L, -1);
                lua_pop(L, 1);

                lua_getfield(L, -1, "dir");
                if (lua_isstring(L, -1))
                    job.unzipDir = Utf82Unicode(lua_tostring(L, -1));
                lua_pop(L, 1);

                lua_getfield(L, -1, "skipPrefixes");
                if (lua_istable(L, -1)) {
                    lua_pushnil(L);
                    while (lua_next(L, -2) != 0) {
                        if (lua_isstring(L, -1))
                            job.skipPrefixes.push_back(Utf82Unicode(lua_tostring(L, -1)));
                        lua_pop(L, 1);
                    }
                }
                lua_pop(L, 1);

                if (job.resourceID != 0 && !job.unzipDir.empty())
                    jobs.push_back(job);
            }
            lua_pop(L, 1);
        }

        if (!jobs.empty()) {
            int ret = CMainFrame::GetInstance()->UnzipFileAsync(jobs);
            lua_pushboolean(L, ret >= 0);
            return 1;
        }

        const char* destDir = luaL_checkstring(L, 2);
        if (destDir == nullptr) {
            lua_pushboolean(L, false);
            return 1;
        }
        if (lua_istable(L, 3)) {
            lua_pushnil(L);
            while (lua_next(L, 3) != 0) {
                if (lua_isstring(L, -1))
                    skipPrefixes.push_back(Utf82Unicode(lua_tostring(L, -1)));
                lua_pop(L, 1);
            }
        }
        int ret = CMainFrame::GetInstance()->UnzipFileAsync(resourceIDs, Utf82Unicode(destDir), skipPrefixes);
        lua_pushboolean(L, ret >= 0);
        return 1;
    }
    else if (lua_isinteger(L, 1)) {
        unsigned resourceId = (unsigned) lua_tointeger(L, 1);
		const char* destDir = luaL_checkstring(L, 2);
		int notifyID = 0;
		if (resourceId == 0 || destDir == nullptr) {
			lua_pushboolean(L, false);
			return 1;
		}
		if (lua_isinteger(L, 3))
			notifyID = (int)lua_tointeger(L, 3);

		int ret = CMainFrame::GetInstance()->UnzipFileAsync(resourceId, Utf82Unicode(destDir), notifyID);

		lua_pushboolean(L, ret >= 0);
		return 1;
    }
    else if (lua_isstring(L, 1)) {
		const char* zipFile = luaL_checkstring(L, 1);
		const char* destDir = luaL_checkstring(L, 2);
		int notifyID = 0;
		if (zipFile == nullptr || destDir == nullptr) {
			lua_pushboolean(L, false);
			return 1;
		}
		if (lua_isinteger(L, 3))
			notifyID = (int)lua_tointeger(L, 3);

		int ret = CMainFrame::GetInstance()->UnzipFileAsync(Utf82Unicode(zipFile), Utf82Unicode(destDir), notifyID);

		lua_pushboolean(L, ret >= 0);
		return 1;
    }
    lua_pushboolean(L, false);
    return 1;
}

extern "C"
static int l_LogPrint(lua_State * L) 
{
    std::string log;
    int top = lua_gettop(L);
    for (int i = 1; i <= top; ++i) {
        const char* v = lua_tostring(L, i);
        if (v == nullptr) {
            log += "nil";
        }
        else {
            log += v;
        }
    }
    log += "\n";

    APPLOG(LOG_TRACE)("%s", log.c_str());
    return 0;
}

extern "C"
static int l_ProcessExecute(lua_State * L)
{
    bool hidden = true;
    int wait_sec = -1;
    const char* cmd = luaL_checkstring(L, 1);
    std::wstring strCommand = Utf82Unicode(cmd);

    if (lua_isboolean(L, 2))
        hidden = lua_toboolean(L, 2);
    if (lua_isinteger(L, 3))
        wait_sec = (int)lua_tointeger(L, 3);

    APPLOG(LOG_TRACE)("%s: %s\n", "ProcessExecute", cmd ? cmd : "");

    if (cmd == nullptr) {
        lua_pushboolean(L, false);
        return 1;
    }

    DWORD ret = ExecuteProcess(strCommand.c_str(), hidden, wait_sec);
    lua_pushboolean(L, ret != S_FALSE);
    return 1;
}

// ProcessCaptureOutput(cmd[, waitSec]): runs cmd exactly as given (unlike ProcessExecute, %VAR% is
// not expanded), hidden, and allows it waitSec seconds in all (default 10, at most 600), reading
// its output included. Returns the exit code, what it printed on stdout/stderr (at most 64 KiB),
// and whether that output is incomplete: truncated (it printed more), readError (a Win32 error
// reading the pipe, 0 when none) and timedOut (the pipe was still open, held by something the
// program started, when the time was up). Returns nil and a Win32 error when it could not be
// started, or nil and WAIT_TIMEOUT (258) when it did not exit in time and was ended.
// See ProcessOutput.h.
extern "C"
static int l_ProcessCaptureOutput(lua_State* L)
{
    const char* cmd = luaL_checkstring(L, 1);
    lua_Integer waitSec = lua_isinteger(L, 2) ? lua_tointeger(L, 2) : 10;
    if (waitSec < 1) waitSec = 1;
    if (waitSec > 600) waitSec = 600;
    APPLOG(LOG_TRACE)("%s: %s\n", "ProcessCaptureOutput", cmd);
    const ProcessOutputResult result =
        runProcessCaptureOutput(Utf82Unicode(cmd), static_cast<DWORD>(waitSec * 1000));
    if (!result.started || !result.finished) {
        APPLOG(LOG_ERROR)("ProcessCaptureOutput failed: %s (error %lu)\n", cmd, result.error);
        lua_pushnil(L);
        lua_pushinteger(L, result.error);
        return 2;
    }
    if (!result.complete()) {
        APPLOG(LOG_ERROR)("ProcessCaptureOutput output incomplete: %s (truncated %d, read error %lu, timed out %d)\n",
                          cmd, result.truncated ? 1 : 0, result.readError, result.timedOut ? 1 : 0);
    }
    lua_pushinteger(L, result.exitCode);
    lua_pushlstring(L, result.output.data(), result.output.size());
    lua_pushboolean(L, result.truncated);
    lua_pushinteger(L, result.readError);
    lua_pushboolean(L, result.timedOut);
    return 5;
}

extern "C"
static int l_ProcessKill(lua_State * L)
{
    const char* processName = luaL_checkstring(L, 1);
    std::wstring strProcessName = Utf82Unicode(processName);

    APPLOG(LOG_TRACE)("%s: %s\n", "ProcessKill", processName);

    BOOL ret = KillProcess(strProcessName.c_str());
    lua_pushboolean(L, ret);
    return 1;
}

// ProcessStopAtPath(path): true when no matching process is running, or false and a Win32 error.
extern "C"
static int l_ProcessStopAtPath(lua_State* L)
{
    const char* path = luaL_checkstring(L, 1);
    DWORD error = stopProcessAtPath(Utf82Unicode(path));
    APPLOG(LOG_TRACE)("ProcessStopAtPath: %s (error %lu)\n", path, error);
    lua_pushboolean(L, error == ERROR_SUCCESS);
    lua_pushinteger(L, error);
    return 2;
}

extern "C"
static int l_RunAsAdmin(lua_State * L)
{
    BOOL ret = TryElevate();
    lua_pushboolean(L, ret);
    return 1;
}


// Pushes value `name` of an open key: REG_DWORD as an integer, REG_SZ and REG_EXPAND_SZ (unexpanded)
// as a string of any length, anything else (including a missing value) as nil. An empty name reads
// the key's default value. See readRegistryValue() in RegistryValue.h.
static void PushRegistryValue(lua_State* L, HKEY hKey, const std::wstring& name)
{
    RegistryValue value = readRegistryValue(hKey, name);
    switch (value.kind) {
    case RegistryValue::Number:
        lua_pushinteger(L, value.number);
        break;
    case RegistryValue::String:
        lua_pushstring(L, UnicodeToUtf8(value.text).c_str());
        break;
    default:
        lua_pushnil(L);
        break;
    }
}

extern "C"
static int l_RegGetValue(lua_State* L)
{
    lua_Integer rootKeyID = lua_tointeger(L, 1);
    const char* path = luaL_checkstring(L, 2);
    const char* key = luaL_checkstring(L, 3);

    if (rootKeyID < 0 || rootKeyID >= sizeof(_hRootKeyID) / sizeof(_hRootKeyID[0])) {
        lua_pushnil(L);
        return 1;
    }

    if (path == nullptr || key == nullptr) {
        lua_pushnil(L);
        return 1;
    }

    HKEY hKeyRoot = _hRootKeyID[rootKeyID];

    HKEY hKey;
    if (RegOpenKeyEx(hKeyRoot, Utf82Unicode(path).c_str(), 0, KEY_READ, &hKey) != ERROR_SUCCESS) {
        lua_pushnil(L);
        return 1;
    }

    if (key[0] == 0) { //value为""的情况下只是查询这个项目是否存在
        RegCloseKey(hKey);
        lua_pushboolean(L, true);
        return 1;
    }

    PushRegistryValue(L, hKey, Utf82Unicode(key));
    RegCloseKey(hKey);
    return 1;
}

// RegQueryValue(root, path, name): the value and its type ("dword" with a number, "sz" or
// "expand_sz" with the unexpanded string, "multi_sz" with a table of strings, or "type<N>" with
// false for any other type); nil, the Win32 error and "key" or "value" (which of the two could not
// be read) when it cannot be read. ERROR_FILE_NOT_FOUND (2) means it is not there; any other error,
// ERROR_ACCESS_DENIED (5) for one, that it may be. See queryRegistryValue() in RegistryValue.h.
extern "C"
static int l_RegQueryValue(lua_State* L)
{
    lua_Integer rootKeyID = lua_tointeger(L, 1);
    const char* path = luaL_checkstring(L, 2);
    const char* name = luaL_checkstring(L, 3);
    if (rootKeyID < 0 || rootKeyID >= sizeof(_hRootKeyID) / sizeof(_hRootKeyID[0])) {
        lua_pushnil(L);
        lua_pushinteger(L, ERROR_INVALID_PARAMETER);
        lua_pushstring(L, "key");
        return 3;
    }
    const RegistryQuery query = queryRegistryValue(_hRootKeyID[rootKeyID], Utf82Unicode(path), Utf82Unicode(name));
    if (query.status != ERROR_SUCCESS) {
        lua_pushnil(L);
        lua_pushinteger(L, query.status);
        lua_pushstring(L, query.keyOpened ? "value" : "key");
        return 3;
    }
    switch (query.type) {
    case REG_DWORD:
        lua_pushinteger(L, query.number);
        lua_pushstring(L, "dword");
        break;
    case REG_SZ:
    case REG_EXPAND_SZ:
        lua_pushstring(L, UnicodeToUtf8(query.text).c_str());
        lua_pushstring(L, query.type == REG_SZ ? "sz" : "expand_sz");
        break;
    case REG_MULTI_SZ: {
        lua_newtable(L);
        int index = 1;
        for (const auto& text : query.strings) {
            lua_pushstring(L, UnicodeToUtf8(text).c_str());
            lua_rawseti(L, -2, index++);
        }
        lua_pushstring(L, "multi_sz");
        break;
    }
    default:
        lua_pushboolean(L, false);
        lua_pushfstring(L, "type%d", static_cast<int>(query.type));
        break;
    }
    return 2;
}

// RegGetDefaultValue(root, path): the key's default value, or nil when the key or its default value
// is missing. RegGetValue cannot read it: an empty value name there only tests that the key exists.
extern "C"
static int l_RegGetDefaultValue(lua_State* L)
{
    lua_Integer rootKeyID = lua_tointeger(L, 1);
    const char* path = luaL_checkstring(L, 2);

    if (rootKeyID < 0 || rootKeyID >= sizeof(_hRootKeyID) / sizeof(_hRootKeyID[0]) || path == nullptr) {
        lua_pushnil(L);
        return 1;
    }

    HKEY hKey;
    if (RegOpenKeyEx(_hRootKeyID[rootKeyID], Utf82Unicode(path).c_str(), 0, KEY_READ, &hKey) != ERROR_SUCCESS) {
        lua_pushnil(L);
        return 1;
    }

    PushRegistryValue(L, hKey, L"");
    RegCloseKey(hKey);
    return 1;
}

// Preserve the service's REG_MULTI_SZ without shell expansion or delimiter conversion.
// Only an existing service key can be updated, never recreate a removed registration.
extern "C"
static int l_SetServiceEnvironment(lua_State* L)
{
    const char* name = luaL_checkstring(L, 1);
    luaL_checktype(L, 2, LUA_TTABLE);
    std::wstring data;
    const size_t count = lua_rawlen(L, 2);
    for (size_t i = 1; i <= count; ++i) {
        lua_rawgeti(L, 2, static_cast<lua_Integer>(i));
        size_t length = 0;
        const char* entry = lua_tolstring(L, -1, &length);
        if (!entry || !length || strlen(entry) != length) {
            lua_pop(L, 1);
            lua_pushboolean(L, 0);
            return 1;
        }
        data.append(Utf82Unicode(entry));
        data.push_back(L'\0');
        lua_pop(L, 1);
    }
    if (data.empty()) data.push_back(L'\0');
    data.push_back(L'\0');
    HKEY key = nullptr;
    const std::wstring path = L"SYSTEM\\CurrentControlSet\\Services\\" + Utf82Unicode(name);
    LONG status = RegOpenKeyExW(HKEY_LOCAL_MACHINE, path.c_str(), 0, KEY_SET_VALUE, &key);
    if (status == ERROR_SUCCESS) {
        status = RegSetValueExW(key, L"Environment", 0, REG_MULTI_SZ,
                                reinterpret_cast<const BYTE*>(data.data()),
                                static_cast<DWORD>(data.size() * sizeof(wchar_t)));
        RegCloseKey(key);
    }
    lua_pushboolean(L, status == ERROR_SUCCESS);
    return 1;
}

extern "C"
static int l_RegSetValue(lua_State* L) 
{
    // 获取参数
    lua_Integer rootKeyID = lua_tointeger(L, 1);
    const char* path = luaL_checkstring(L, 2);
    const char* key = luaL_checkstring(L, 3);

    APPLOG(LOG_TRACE)("%s: %s, %s\n", "RegSetValue", path, key);

    if (rootKeyID < 0 || rootKeyID >= sizeof(_hRootKeyID) / sizeof(_hRootKeyID[0])) {
        lua_pushboolean(L, 0);
        return 1;
    }

    if (path == nullptr || key == nullptr) {
        lua_pushboolean(L, 0);
        return 1;
    }

    if (!lua_isinteger(L, 4) && !lua_isstring(L, 4)) {
        lua_pushboolean(L, 0);
        return 1;
    }

    HKEY hKeyRoot = _hRootKeyID[rootKeyID];

    HKEY hKey;

    // KEY_READ too: a string value keeps the type it already has (writeRegistryString()).
    if (RegCreateKeyEx(hKeyRoot, Utf82Unicode(path).c_str(), 0, NULL, REG_OPTION_NON_VOLATILE, KEY_READ | KEY_WRITE, NULL, &hKey, NULL) != ERROR_SUCCESS) {
        lua_pushboolean(L, 0);
        return 1;
    }

    // An integer is a REG_DWORD; a string a REG_SZ, or REG_EXPAND_SZ when the value already is one
    // (the system PATH).
    if (lua_isinteger(L, 4)) {
        DWORD value = (DWORD)lua_tointeger(L, 4);
        if (writeRegistryDword(hKey, Utf82Unicode(key), value) != ERROR_SUCCESS) {
            RegCloseKey(hKey);
            lua_pushboolean(L, 0);
            return 1;
        }
    }
    else if (lua_isstring(L, 4)) {
        std::wstring value = Utf82Unicode( lua_tostring(L, 4));
        if (writeRegistryString(hKey, Utf82Unicode(key), value) != ERROR_SUCCESS) {
            RegCloseKey(hKey);
            lua_pushboolean(L, 0);
            return 1;
        }
    }

    RegCloseKey(hKey);
    lua_pushboolean(L, 1);
    return 1;
}

extern "C"
static int l_RegDeleteValue(lua_State * L) 
{
    lua_Integer rootKeyID = lua_tointeger(L, 1);
    const char* path = luaL_checkstring(L, 2);
    const char* key = luaL_checkstring(L, 3);

    APPLOG(LOG_TRACE)("%s: %s, %s\n", "RegDeleteValue", path, key);

    if (rootKeyID < 0 || rootKeyID >= sizeof(_hRootKeyID) / sizeof(_hRootKeyID[0])) {
        lua_pushboolean(L, 0);
        return 1;
    }

    if (path == nullptr || key == nullptr) {
        lua_pushboolean(L, 0);
        return 1;
    }

    HKEY hKeyRoot = _hRootKeyID[rootKeyID];

    HKEY hKey;

    if (RegOpenKeyEx(hKeyRoot, Utf82Unicode(path).c_str(), 0, KEY_WRITE, &hKey) != ERROR_SUCCESS) {
        lua_pushboolean(L, 0);
        return 1;
    }

    if (RegDeleteValue(hKey, Utf82Unicode(key).c_str()) != ERROR_SUCCESS) {
        RegCloseKey(hKey);
        lua_pushboolean(L, 0);
        return 1;
    }

    RegCloseKey(hKey);
    lua_pushboolean(L, 1);
    return 1;
}

extern "C"
static int l_RegDeleteKey(lua_State * L)
{
    lua_Integer rootKeyID = lua_tointeger(L, 1);
    const char* path = luaL_checkstring(L, 2);
    const char* key = 0;
    if (lua_isstring(L, 3))
        key = luaL_checkstring(L, 3);

    APPLOG(LOG_TRACE)("%s: %s, %s\n", "RegDeleteKey", path, key ? key : "");

    if (rootKeyID < 0 || rootKeyID >= sizeof(_hRootKeyID) / sizeof(_hRootKeyID[0])) {
        lua_pushboolean(L, 0);
        return 1;
    }

    if (path == nullptr || key == nullptr) {
        lua_pushboolean(L, 0);
        return 1;
    }

    HKEY hKeyRoot = _hRootKeyID[rootKeyID];

    HKEY hKey;

    if (RegOpenKeyEx(hKeyRoot, Utf82Unicode(path).c_str(), 0, KEY_WRITE, &hKey) != ERROR_SUCCESS) {
        lua_pushboolean(L, 0);
        return 1;
    }

    if (RegDeleteTree(hKey, key ? Utf82Unicode(key).c_str() : NULL) != ERROR_SUCCESS) {
        RegCloseKey(hKey);
        lua_pushboolean(L, 0);
        return 1;
    }

    RegCloseKey(hKey);
    lua_pushboolean(L, 1);
    return 1;
}

extern "C"
static int l_SysACP(lua_State * L)
{
    lua_pushinteger(L, GetACP());
    return 1;
}

// SysUILang(): "zh" when Windows display UI language is Chinese (matching GetUserDefaultUILanguage
// with fallback to GetSystemDefaultUILanguage), otherwise "en".
extern "C"
static int l_SysUILang(lua_State* L)
{
    LANGID uiLang = GetUserDefaultUILanguage();
    if (PRIMARYLANGID(uiLang) == LANG_NEUTRAL) {
        uiLang = GetSystemDefaultUILanguage();
    }
    lua_pushstring(L, PRIMARYLANGID(uiLang) == LANG_CHINESE ? "zh" : "en");
    return 1;
}

// RunAsyncPrepare(funcName): records the named zero-arg Lua preparation function to be launched
// on a background worker thread immediately after the outermost UI Lua callback returns, ensuring
// lua_State* is never accessed concurrently by UI and worker threads.
extern "C"
static int l_RunAsyncPrepare(lua_State* L)
{
    const char* funcName = luaL_checkstring(L, 1);
    CMainFrame* frame = CMainFrame::GetInstance();
    bool ok = (frame != nullptr && funcName != nullptr && frame->RequestAsyncPrepare(funcName));
    lua_pushboolean(L, ok);
    return 1;
}

// SysGetArg(name): the installer's command-line argument /name=value (also -name=value or
// --name=value; the name is case-insensitive). Returns the value, true for a bare /name, or nil
// when the argument is absent. RunAsAdmin passes the arguments on to the elevated process.
extern "C"
static int l_SysGetArg(lua_State* L)
{
    std::wstring wanted = Utf82Unicode(luaL_checkstring(L, 1));
    int argc = 0;
    LPWSTR* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    if (!argv || wanted.empty()) {
        if (argv) LocalFree(argv);
        lua_pushnil(L);
        return 1;
    }
    bool found = false;
    for (int i = 1; i < argc && !found; ++i) {
        std::wstring arg = argv[i];
        size_t start = 0;
        if (arg.compare(0, 2, L"--") == 0) start = 2;
        else if (!arg.empty() && (arg[0] == L'/' || arg[0] == L'-')) start = 1;
        else continue;
        size_t equals = arg.find(L'=', start);
        std::wstring name = arg.substr(start, equals == std::wstring::npos ? std::wstring::npos : equals - start);
        if (_wcsicmp(name.c_str(), wanted.c_str()) != 0) continue;
        if (equals == std::wstring::npos)
            lua_pushboolean(L, true);
        else {
            std::string value = UnicodeToUtf8(arg.substr(equals + 1));
            lua_pushlstring(L, value.data(), value.size());
        }
        found = true;
    }
    LocalFree(argv);
    if (!found) lua_pushnil(L);
    return 1;
}

// Sleep(ms): waits ms milliseconds, at most a minute, e.g. between two ServiceState() reads. The
// UI does not repaint meanwhile, as during any waiting ProcessExecute.
extern "C"
static int l_Sleep(lua_State* L)
{
    lua_Integer ms = luaL_checkinteger(L, 1);
    if (ms > 0)
        ::Sleep(static_cast<DWORD>(ms > 60000 ? 60000 : ms));
    return 0;
}

// ServiceState(name): the current state of a Windows service, as "running", "stopped",
// "start_pending", "stop_pending", "continue_pending", "pause_pending" or "paused"; nil when no
// service has that name (ERROR_SERVICE_DOES_NOT_EXIST); "unknown" and the Win32 error when the
// service control manager cannot tell (not reachable, access denied, a failed query), which a
// caller must take neither for stopped nor for absent.
extern "C"
static int l_ServiceState(lua_State* L)
{
    std::wstring name = Utf82Unicode(luaL_checkstring(L, 1));
    ServiceStateResult result = queryServiceState(name);
    switch (result.kind) {
    case ServiceStateResult::Known:
        lua_pushstring(L, result.state);
        return 1;
    case ServiceStateResult::Absent:
        lua_pushnil(L);
        return 1;
    default:
        APPLOG(LOG_ERROR)("ServiceState: %s cannot be queried (error %lu)\n", UnicodeToUtf8(name).c_str(), result.error);
        lua_pushstring(L, "unknown");
        lua_pushinteger(L, (lua_Integer)result.error);
        return 2;
    }
}

// ServiceSetBinaryPath(name, binPath): points service `name` at the command line `binPath`, stored
// exactly as given through the service control manager (ChangeServiceConfigW), never through a
// command line: unlike `sc.exe config` run by ProcessExecute, %VAR% is not expanded in this
// installer's environment, and the service control manager expands it in its own when it starts
// the service. Every other setting of the service stays. Returns true once the service control
// manager reads back exactly `binPath`; false and a Win32 error otherwise (87 for an empty name
// or path, one with a NUL or invalid UTF-8 (1113), 1060 for a service that does not exist, 13 when
// it reads back differently). See ServiceConfig.h.
extern "C"
static int l_ServiceSetBinaryPath(lua_State* L)
{
    size_t nameLength = 0;
    size_t pathLength = 0;
    const char* name = luaL_checklstring(L, 1, &nameLength);
    const char* binPath = luaL_checklstring(L, 2, &pathLength);
    std::wstring wideName;
    std::wstring widePath;
    DWORD error = utf8ToWideStrict(name, nameLength, wideName);
    if (error == ERROR_SUCCESS) error = utf8ToWideStrict(binPath, pathLength, widePath);
    if (error == ERROR_SUCCESS) error = setServiceBinaryPath(wideName, widePath);
    if (error != ERROR_SUCCESS) {
        APPLOG(LOG_ERROR)("ServiceSetBinaryPath: %s -> %s failed (error %lu)\n", name, binPath, error);
        lua_pushboolean(L, false);
        lua_pushinteger(L, (lua_Integer)error);
        return 2;
    }
    APPLOG(LOG_TRACE)("ServiceSetBinaryPath: %s -> %s\n", name, binPath);
    lua_pushboolean(L, true);
    return 1;
}

// SetupFailed(reason): setup cannot start or go on. Records the failure for the exit code,
// enables the close button and, in a silent install (/s), closes the installer, which would
// otherwise wait for an extraction that never starts.
extern "C"
static int l_SetupFailed(lua_State* L)
{
    const char* reason = luaL_optstring(L, 1, "in the setup script");
    CMainFrame* frame = CMainFrame::GetInstance();
    if (frame != nullptr) frame->OnInstallFailed(reason);
    lua_pushboolean(L, frame != nullptr);
    return 1;
}

// PackageInfo(resourceID): {size = unpacked bytes, entries = files and directories}, read from the
// 7z header only; otherwise nil and why: "missing" when the installer has no INSTALLSOFT resource
// with that ID, "unreadable" when it has one that cannot be read or the lookup itself failed. Lets a script show sizes, check disk space and hide components a build left out.
extern "C"
static int l_PackageInfo(lua_State* L)
{
    UINT resourceID = (UINT)luaL_checkinteger(L, 1);
    CMainFrame* frame = CMainFrame::GetInstance();
    ResourceHandler* resource = frame == nullptr ? nullptr : frame->LoadResourceFile(resourceID, _T("INSTALLSOFT"));
    unsigned long long size = 0;
    unsigned entries = 0;
    CUnZip7z unzip;
    if (resource == nullptr || !unzip.get_package_info(resource, size, entries)) {
        bool missing = false;
        if (frame != nullptr
            && ::FindResource(_pPaintManager->GetResourceDll(), MAKEINTRESOURCE(resourceID), _T("INSTALLSOFT")) == NULL) {
            const DWORD error = ::GetLastError();
            missing = error >= ERROR_RESOURCE_DATA_NOT_FOUND && error <= ERROR_RESOURCE_LANG_NOT_FOUND;
        }
        lua_pushnil(L);
        lua_pushstring(L, missing ? "missing" : "unreadable");
        return 2;
    }
    lua_createtable(L, 0, 2);
    lua_pushinteger(L, (lua_Integer)size);
    lua_setfield(L, -2, "size");
    lua_pushinteger(L, (lua_Integer)entries);
    lua_setfield(L, -2, "entries");
    return 1;
}


static bool SetSysEnvironmentVariable(const wchar_t* name, const wchar_t* value) {
    HKEY hKey;
    DWORD dwDisposition;

    if (RegCreateKeyEx(HKEY_LOCAL_MACHINE, TEXT("SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment"),
        0, NULL, REG_OPTION_NON_VOLATILE, KEY_WRITE, NULL, &hKey, &dwDisposition) != ERROR_SUCCESS) {
        return false;
    }

    if (RegSetValueEx(hKey, name, 0, REG_SZ, (const BYTE*)value,
                      static_cast<DWORD>(sizeof(wchar_t) * (wcslen(value) + 1))) != ERROR_SUCCESS) {
        RegCloseKey(hKey);
        return false;
    }

    RegCloseKey(hKey);

    SendMessageTimeout(HWND_BROADCAST, WM_SETTINGCHANGE, 0, (LPARAM)"Environment", SMTO_ABORTIFHUNG, 5000, NULL);
    return true;
}

static int l_SysEnvSet(lua_State* L)
{
    if (lua_gettop(L) != 2) {
        lua_pushboolean(L, 0);
        lua_pushstring(L, "Incorrect number of arguments. Expected 2 (name, value)");
        return 2;
    }

    const char* name = luaL_checkstring(L, 1);
    const char* value = luaL_checkstring(L, 2);
    APPLOG(LOG_TRACE)("%s: %s, %s\n", "SysEnvSet", name, value);

    if (SetSysEnvironmentVariable(Utf82Unicode(name).c_str(), Utf82Unicode(value).c_str())) {
        lua_pushboolean(L, 1); // Return true on success
        return 1;
    }
    else {
        lua_pushboolean(L, 0); // Return false on failure
        lua_pushstring(L, "Failed to set environment variable");
        return 2;
    }
}

static bool isPathPresent(const std::wstring& currentPath, const std::wstring& newPath)
{
    size_t start_pos = 0, commet_pos = 0;
    while ((commet_pos = currentPath.find(';', start_pos)) != std::wstring::npos) {
        if (currentPath.substr(start_pos, newPath.length()) == newPath) {
            return true;
        }
        start_pos = commet_pos + 1;
    }
    return false;
}

static int l_SysPathAdd(lua_State* L)
{
    const char* newPath = luaL_checkstring(L, 1);
    std::wstring new_path_str = Utf82Unicode(newPath);

    CRegKey regKey;
    APPLOG(LOG_TRACE)("%s: %s\n", "SysPathAdd", newPath);

    LONG result = regKey.Open(HKEY_LOCAL_MACHINE, TEXT("SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment"), KEY_READ | KEY_WRITE);
    if (result != ERROR_SUCCESS) {
        lua_pushboolean(L, 0);
        lua_pushstring(L, "Failed to open registry key");
        return 2;
    }

    DWORD size = 0;
    result = regKey.QueryStringValue(TEXT("Path"), NULL, &size);
    if (result != ERROR_SUCCESS) {
        lua_pushboolean(L, 0);
        lua_pushstring(L, "Failed to read PATH value");
        return 2;
    }

    std::vector<wchar_t> vec(size + 1, 0);


    result = regKey.QueryStringValue(TEXT("Path"), vec.data(), &size);
    if (result != ERROR_SUCCESS) {
        lua_pushboolean(L, 0);
        lua_pushstring(L, "Failed to read PATH value");
        return 2;
    }

    std::wstring current_path(vec.data());

    if (isPathPresent(current_path, new_path_str)) {
        lua_pushboolean(L, 1);
        return 1;
    }
    current_path += L";";
    current_path += new_path_str;

    result = regKey.SetStringValue(TEXT("Path"), current_path.c_str(), REG_EXPAND_SZ);
    if (result != ERROR_SUCCESS) {
        lua_pushboolean(L, 0);
        lua_pushstring(L, "Failed to set new PATH value");
        return 2;
    }

    lua_pushboolean(L, 1);
    return 1;
}

// ── System information queries ────────────────────────────────────────────

extern "C"
static int l_SysIsWin10OrLater(lua_State* L)
{
    OSVERSIONINFOEXW osvi = { sizeof(osvi) };
    osvi.dwMajorVersion = 10;
    DWORDLONG mask = VerSetConditionMask(0, VER_MAJORVERSION, VER_GREATER_EQUAL);
    lua_pushboolean(L, VerifyVersionInfoW(&osvi, VER_MAJORVERSION, mask) != 0);
    return 1;
}

extern "C"
static int l_SysGetArch(lua_State* L)
{
    SYSTEM_INFO si;
    GetNativeSystemInfo(&si);
    switch (si.wProcessorArchitecture) {
    case PROCESSOR_ARCHITECTURE_AMD64: lua_pushstring(L, "x64");   break;
    case PROCESSOR_ARCHITECTURE_ARM64: lua_pushstring(L, "arm64"); break;
    case PROCESSOR_ARCHITECTURE_INTEL: lua_pushstring(L, "x86");   break;
    default:                           lua_pushstring(L, "unknown"); break;
    }
    return 1;
}

extern "C"
static int l_SysNetworkAvailable(lua_State* L)
{
    DWORD flags = 0;
    lua_pushboolean(L, InternetGetConnectedState(&flags, 0) == TRUE);
    return 1;
}

extern "C"
static int l_SysGetInstalledSoftware(lua_State* L)
{
    const char* name = luaL_checkstring(L, 1);
    if (name == nullptr) { lua_pushnil(L); return 1; }
    std::wstring wname = Utf82Unicode(name);
    const wchar_t* kUninstallSubkey = L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\";

    // Query both 64-bit and 32-bit registry views explicitly so the result is
    // correct regardless of whether this process is 32-bit or 64-bit.
    const REGSAM views[] = { KEY_READ | KEY_WOW64_64KEY, KEY_READ | KEY_WOW64_32KEY };
    for (REGSAM sam : views) {
        std::wstring path = std::wstring(kUninstallSubkey) + wname;
        HKEY hKey;
        if (RegOpenKeyExW(HKEY_LOCAL_MACHINE, path.c_str(), 0, sam, &hKey) == ERROR_SUCCESS) {
            wchar_t ver[256] = {};
            DWORD sz = sizeof(ver);
            RegQueryValueExW(hKey, L"DisplayVersion", NULL, NULL, (LPBYTE)ver, &sz);
            RegCloseKey(hKey);
            lua_pushstring(L, UnicodeToUtf8(ver).c_str());
            return 1;
        }
    }
    lua_pushnil(L);
    return 1;
}

// ── Install state persistence ─────────────────────────────────────────────

extern "C"
static int l_StateWrite(lua_State* L)
{
    const char* key   = luaL_checkstring(L, 1);
    const char* value = luaL_checkstring(L, 2);
    if (key == nullptr || value == nullptr || _strStateFile.empty()) {
        lua_pushboolean(L, false);
        return 1;
    }
    BOOL ok = WritePrivateProfileStringW(
        L"State",
        Utf82Unicode(key).c_str(),
        Utf82Unicode(value).c_str(),
        _strStateFile.c_str());
    lua_pushboolean(L, ok != 0);
    return 1;
}

extern "C"
static int l_StateRead(lua_State* L)
{
    const char* key = luaL_checkstring(L, 1);
    if (key == nullptr || _strStateFile.empty()) { lua_pushnil(L); return 1; }
    wchar_t buf[1024] = {};
    DWORD len = GetPrivateProfileStringW(
        L"State",
        Utf82Unicode(key).c_str(),
        L"",
        buf, (DWORD)std::size(buf),
        _strStateFile.c_str());
    if (len == 0) { lua_pushnil(L); return 1; }
    lua_pushstring(L, UnicodeToUtf8(buf).c_str());
    return 1;
}

extern "C"
static int l_CheckpointSet(lua_State* L)
{
    const char* phase = luaL_checkstring(L, 1);
    if (phase == nullptr || _strStateFile.empty()) {
        lua_pushboolean(L, false);
        return 1;
    }
    BOOL ok = WritePrivateProfileStringW(
        L"Checkpoint", L"Phase",
        Utf82Unicode(phase).c_str(),
        _strStateFile.c_str());
    lua_pushboolean(L, ok != 0);
    return 1;
}

extern "C"
static int l_CheckpointGet(lua_State* L)
{
    if (_strStateFile.empty()) { lua_pushnil(L); return 1; }
    wchar_t buf[256] = {};
    DWORD len = GetPrivateProfileStringW(
        L"Checkpoint", L"Phase", L"",
        buf, (DWORD)std::size(buf),
        _strStateFile.c_str());
    if (len == 0) { lua_pushnil(L); return 1; }
    lua_pushstring(L, UnicodeToUtf8(buf).c_str());
    return 1;
}

// Embedded base library loaded into every installer Lua state.
// Content mirrors install_base.lua (kept in sync manually).
static const char g_install_base_lua[] = R"LUA(
HRootKey = {
    HKEY_CLASSES_ROOT   = 0,
    HKEY_CURRENT_USER   = 1,
    HKEY_LOCAL_MACHINE  = 2,
    HKEY_USERS          = 3,
    HKEY_CURRENT_CONFIG = 4,
}
CSIDL = {
    DESKTOP=0, PROGRAMS=2, CONTROLS=3, PRINTERS=4, PERSONAL=5,
    FAVORITES=6, STARTUP=7, RECENT=8, SENDTO=9, STARTMENU=11,
    MYDOCUMENTS=5, MYMUSIC=13, MYVIDEO=14, DESKTOPDIRECTORY=16,
    DRIVES=17, NETWORK=18, NETHOOD=19, FONTS=20, TEMPLATES=21,
    COMMON_STARTMENU=22, COMMON_PROGRAMS=23, COMMON_STARTUP=24,
    COMMON_DESKTOPDIRECTORY=25, APPDATA=26, PRINTHOOD=27, PROGRAM_FILES=38,
}
-- An NSSM registration belongs here only when both the wrapper and the wrapped
-- application match. Distinguish access failures and pending removal from absence.
function DataCollectorRegistration(root)
    local key = "SYSTEM\\CurrentControlSet\\Services\\TaiJiDataCollector"
    local image, kind, stage = installx.RegQueryValue(HRootKey.HKEY_LOCAL_MACHINE, key, "ImagePath")
    if image == nil and kind == 2 and stage == "key" then return "absent" end
    local app = installx.RegQueryValue(HRootKey.HKEY_LOCAL_MACHINE, key .. "\\Parameters", "Application")
    local function matches(value, relative)
        if type(value) ~= "string" then return false end
        value = value:match('^%s*"([^"]+)"%s*$') or value:match("^%s*(.-)%s*$")
        return value:gsub("/", "\\"):lower() == (root .. "\\TaiJiDataClient\\" .. relative):lower()
    end
    if not matches(image, "bin\\nssm.exe") or not matches(app, "DataCollector.exe") then return "conflict" end
    return "owned"
end

-- "paused" counts as running: NSSM reports it while it waits to start the collector again, which
-- exits at once until a site sets tag_csv_path in the official config.ini (empty as delivered).
-- NSSM itself runs then, holds its file and may start Python at any time.
function DataCollectorState(root)
    local state = installx.ServiceState("TaiJiDataCollector")
    local registration = DataCollectorRegistration(root)
    if state == nil and registration == "absent" then return "absent" end
    if registration == "owned" and state == "paused" then return "running" end
    if registration == "owned" and (state == "running" or state == "stopped") then return state end
    return "conflict"
end

-- Keep the vendor scripts unmodified. Redirect stdin so their final PAUSE
-- cannot hang setup. PAUSE can mask a failed NSSM command, so verify SCM too.
function RunDataCollectorBatch(root, remove)
    local dir = root .. "\\TaiJiDataClient\\"
    local path = dir .. (remove and "uninstall_TaijiDataCollector.bat" or "install_TaijiDataCollector.bat")
    if path:find('[%%"\r\n]') or not installx.FilePathExists(path) then return false end
    local state = DataCollectorState(root)
    if remove and state == "absent" then return true end
    if state == "conflict" or (not remove and state ~= "absent") then return false end
    local exit, _, _, _, timeout = installx.ProcessCaptureOutput('cmd.exe /d /v:off /s /c ""' .. path .. '" <nul"', 60)
    if exit ~= 0 or timeout then return false end
    for i = 1, 30 do
        if DataCollectorState(root) == (remove and "absent" or "running") then
            if not remove and installx.ServiceState("TaiJiDataCollector") == "paused" then
                installx.LogPrint("WARNING: TaiJiDataCollector is registered but its program exits; set tag_csv_path in "
                    .. dir .. "config.ini, then restart the service")
            end
            return true
        end
        installx.Sleep(200)
    end
    return false
end

-- Components packed unchanged from the Taiji release server; others maintain them. Setup does not
-- set permissions on their directories, which keep what they inherit from the install root. Earlier
-- installers did harden them, and the listed subdirectories (parents first): undo that, and only
-- that. Permissions the site set itself stay. A failure is logged and does not stop the setup.
-- TaiJiDataSvc\\data, the PostgreSQL cluster (password hashes, pg_hba.conf), is the exception: Users
-- get no access, so it is not listed and keeps the permissions it has.
VENDOR_DIRECTORIES = {
    {name = "TaiJiDataSvc"},
    {name = "TaiJiDataClient", subdirs = {"log", "log\\datacollector", "log\\dataviewer"}},
    {name = "TaiJiPYSim"},
}

local function RestoreInheritedPermissions(path, subdirs)
    local restored, problem, code = installx.FilePathRestoreInheritance(path, subdirs)
    if restored > 0 then
        installx.LogPrint("Inherited permissions restored: " .. path .. " (" .. restored .. " directories)")
    end
    if problem then
        installx.LogPrint("WARNING: cannot restore inherited permissions of " .. problem .. ", error " .. tostring(code))
    end
end

function RestoreVendorDirectories(root)
    for _, dir in ipairs(VENDOR_DIRECTORIES) do
        RestoreInheritedPermissions(root .. "\\" .. dir.name, dir.subdirs)
    end
end

-- TaiJiMPC_Projects, where the clients save projects by default, belongs to the users: it inherits
-- from the install root (the hardening of earlier installers is undone), and Users may modify what is
-- in it, files an administrator or the service made too. Whoever made it, it never stops the setup; a
-- link is left as it is. TaijiHost6 loads these projects as SYSTEM: the owner accepted that risk.
function OpenProjectsDirectory(root, create)
    local path = root .. "\\TaiJiMPC_Projects"
    if installx.FilePathExists(path) then
        RestoreInheritedPermissions(path)
    elseif not create then
        return
    end
    local ok, problem, code = installx.FilePathAllowUsersModify(path, true)
    if not ok then
        installx.LogPrint("WARNING: Users may not be able to save in " .. tostring(problem) .. ", error " .. tostring(code))
    end
end

-- Lets Users modify one file, or one directory and what is in it, that a program run by an ordinary
-- user writes; what is around it stays as it is. A failure is logged and does not stop the setup.
function AllowClientWrite(path, directory)
    local ok, problem, code = installx.FilePathAllowUsersModify(path, directory)
    if not ok then
        installx.LogPrint("WARNING: Users cannot write " .. tostring(problem) .. ", error " .. tostring(code))
    end
end

-- DataCollector, run by an ordinary user, saves its settings in the config.ini delivered beside it.
-- An administrator's setup extracted that file, so on Windows Server the inherited permissions do
-- not let Users change it. Runs after the extraction, on every setup, selected or not: earlier ones
-- left the file closed. Only this file is opened. A missing one is not created: an empty config.ini
-- would count as the site's own and keep the next setup from delivering the real one.
function AllowDataClientWrites(root)
    local config = root .. "\\TaiJiDataClient\\config.ini"
    if installx.FilePathExists(config) then AllowClientWrite(config, false) end
end

-- TaiJiOPCSim holds sample .ojp projects (ojp\Distillation.ojp) and simulator configs that an
-- ordinary user opens and modifies (TaiJiMPC5 creates a sibling .ojp.temp and writes .log beside
-- the .ojp even when opening it). Like TaiJiMPC_Projects, it inherits from the install root (the
-- hardening of earlier installers is undone), and Users may modify the directory and everything
-- below it that still inherits (links, hard links and site-protected subtrees stay as they are).
-- Created only when asked; when create is true (before archive extraction), nested reparse points
-- inside the tree are refused as well. Returns true when opened or absent, or false, problem, code.
function OpenOpcSimDirectory(root, create)
    local path = root .. "\\TaiJiOPCSim"
    if installx.FilePathExists(path) then
        RestoreInheritedPermissions(path)
    elseif not create then
        return true
    end
    local ok, problem, code = installx.FilePathAllowUsersModify(path, true, create == true)
    if not ok then
        installx.LogPrint("WARNING: Users cannot write " .. tostring(problem) .. ", error " .. tostring(code))
        return false, problem, code
    end
    return true
end

-- True when TaiJiDataSvc is there, except for the empty directory a setup that failed before
-- extracting it left (PrepareDataServiceDirectory). One that cannot be listed counts as installed:
-- it may hold a database.
function DataServiceInstalled(root)
    local path = root .. "\\TaiJiDataSvc"
    if not installx.FilePathExists(path) then return false end
    local files, dirs = installx.FilePathListFiles(path), installx.FilePathListDirs(path)
    if not files or not dirs or #files > 0 or #dirs > 1 then return true end
    if #dirs == 0 then return false end
    if dirs[1]:lower() ~= "data" then return true end
    files, dirs = installx.FilePathListFiles(path .. "\\data"), installx.FilePathListDirs(path .. "\\data")
    return not files or not dirs or #files > 0 or #dirs > 0
end

-- A new TaiJiDataSvc: data gives Users no access before the archive fills it. An installed one is
-- left as it is. Returns true, or false, the refused path and the Win32 error.
function PrepareDataServiceDirectory(root)
    if DataServiceInstalled(root) then return true end
    local path = root .. "\\TaiJiDataSvc"
    local ok, problem, code = installx.FilePathCreateInheriting(path)
    if ok then ok, problem, code = installx.FilePathSecure(path .. "\\data", false) end
    if ok then return true end
    return false, problem, code
end

-- The vendor directories this run fills: created with inherited permissions; one that exists keeps
-- its permissions, but a link or another user's directory is refused, since any user may create
-- directories in the root. Returns true, or false, the refused path and the Win32 error.
function PrepareVendorDirectories(root, names)
    for _, name in ipairs(names) do
        local ok, problem, code = installx.FilePathCreateInheriting(root .. "\\" .. name)
        if not ok then return false, problem, code end
    end
    return true
end

-- Our own program directories below the install root, with the subdirectories Users cannot read,
-- and the vendor data directory they cannot read either. TaiJiMPC5_Projects: the projects TaijiHost5
-- loads, Python code among them, as SYSTEM. TaiJiMPC_Projects and TaiJiOPCSim are not among them:
-- OpenProjectsDirectory, OpenOpcSimDirectory.
local HOST_PRIVATE = {"keelhost.d", "hostvm.d"}
local OWN_DIRECTORIES = {
    {name = "Common"}, {name = "Uninstall"}, {name = "WinPy313"}, {name = "Tools"},
    {name = "TaiJiMPC5"}, {name = "TaiJiMPC6"},
    {name = "TaijiHost5", private = HOST_PRIVATE}, {name = "TaijiHost6", private = HOST_PRIVATE},
    {name = "HostVM", private = HOST_PRIVATE}, {name = "HostVM5", private = HOST_PRIVATE},
    {name = "KeelHost", private = HOST_PRIVATE}, {name = "TaiJiMPC5_Projects"},
    {name = "TaiJiDataSvc\\data", closed = true},
}

-- The install root keeps (or, created here, gets) the permissions Windows gives it, so that the
-- vendor directories inherit those. Earlier installers hardened a root they created; that is undone
-- when its permissions are still exactly theirs. Our own directories may have been protected by
-- such a root alone: each that exists is secured itself first, and if one cannot be, the root stays
-- hardened. Below any root, those named in create (the ones this run fills) that do not exist yet are
-- created secured. Existing ones below a root that is not hardened keep their permissions, as before
-- (the site's users may have files there), but one that is a link or another user's is refused.
-- Returns true, or false, the refused path and the Win32 error.
function PrepareInstallRoot(root, create)
    root = root:gsub("/", "\\"):gsub("\\+$", "")
    local hardened, code = false, nil
    if not installx.FilePathExists(root) then
        installx.LogPrint("Makedir " .. root .. " ...")
        local ok, problem, code = installx.FilePathCreateInheriting(root)
        if not ok then return false, problem, code end
    elseif root:find("\\", 1, true) then  -- not a drive
        hardened, code = installx.FilePathIsHardened(root)
        if hardened == nil then
            installx.LogPrint("WARNING: cannot read the permissions of " .. root .. ", error " .. tostring(code))
        end
    end
    local wanted = {}
    for _, name in ipairs(create or {}) do wanted[name:lower()] = true end
    for _, dir in ipairs(OWN_DIRECTORIES) do
        local path = root .. "\\" .. dir.name
        local exists = installx.FilePathExists(path)
        if exists and wanted[dir.name:lower()] then
            local ok, problem, err = installx.FilePathCreateInheriting(path)  -- only checks it
            if not ok then return false, problem, err end
        end
        if (exists and hardened) or (not exists and wanted[dir.name:lower()]) then
            local ok, problem, err = installx.FilePathSecure(path, not dir.closed, dir.private)
            if not ok and not exists then return false, problem, err end
            if not ok then
                installx.LogPrint("WARNING: " .. root .. " stays hardened, cannot secure " .. tostring(problem) .. ", error " .. tostring(err))
                hardened = false
            end
        end
    end
    if hardened then RestoreInheritedPermissions(root) end
    return true
end

function RunBatchFile(batchPath, waitSeconds)
    if not installx.FilePathExists(batchPath) then
        installx.LogPrint("Skip missing batch file: " .. batchPath)
        return false
    end
    local command = 'cmd.exe /S /C call "' .. batchPath .. '"'
    installx.LogPrint("RunBatchFile: " .. command)
    return installx.ProcessExecute(command, false, waitSeconds or 30)
end

-- Show an error message in the UI error label.
-- Projects may override this function.
function ErrorHint(msg)
    installx.LogPrint("[Error] " .. tostring(msg))
    installx.DuiText("errortiplab", tostring(msg))
    installx.DuiVisible("errortiplab", true)
end
)LUA";

static const luaL_Reg reglib[] = {
    {"DiskFreeSpace", l_DiskFreeSpace},
    {"DuiAttribute", l_DuiAttribute},
    {"DuiEnable", l_DuiEnable},
    {"DuiMessage", l_DuiMessage},
    {"DuiOptionSelect", l_DuiOptionSelect},
    {"DuiProgress", l_DuiProgress},
    {"DuiSetBkImage", l_DuiSetBkImage},
    {"DuiTabSelect", l_DuiTabSelect},
    {"DuiText", l_DuiText},
    {"DuiTextColor", l_DuiTextColor},
    {"DuiVisible", l_DuiVisible},
    {"DuiWindowPos", l_DuiWindowPos},

    {"FilePathChoose", l_FilePathChoose},
    {"FilePathCreateShortCut", l_FilePathCreateShortCut},
    {"FilePathCopy", l_FilePathCopy},
    {"FilePathDelete", l_FilePathDelete},
    {"FilePathExists", l_FilePathExists},
    {"FilePathProbe", l_FilePathProbe},
    {"FilePathListFiles", l_FilePathListFiles},
    {"FilePathListDirs", l_FilePathListDirs},
    {"FilePathMove", l_FilePathMove},
    {"FileReadText", l_FileReadText},
    {"FileWriteText", l_FileWriteText},
    {"HostVMSubvmNames", l_HostVMSubvmNames},
    {"HostVMSubvmTypes", l_HostVMSubvmTypes},
    {"HostVMPyVmPaths", l_HostVMPyVmPaths},
    {"HostVMInfoAttribute", l_HostVMInfoAttribute},
    {"FilePathCreateDirectory", l_FilePathCreateDirectory},
    {"FilePathSecure", l_FilePathSecure},
    {"FilePathCreateInheriting", l_FilePathCreateInheriting},
    {"FilePathIsHardened", l_FilePathIsHardened},
    {"FilePathRestoreInheritance", l_FilePathRestoreInheritance},
    {"FilePathAllowUsersModify", l_FilePathAllowUsersModify},
    {"FilePathGetSpecialLocation", l_FilePathGetSpecialLocation},
    {"FilePathMkdir", l_FilePathMakeDir},
    {"FilePathSaveResource", l_FilePathSaveResource},
    {"FilePathUnzip", l_FilePathUnzipAsync},
    {"PackageInfo", l_PackageInfo},

    {"LogPrint", l_LogPrint},

    {"ProcessExecute", l_ProcessExecute},
    {"ProcessCaptureOutput", l_ProcessCaptureOutput},
    {"ProcessKill", l_ProcessKill},
    {"ProcessStopAtPath", l_ProcessStopAtPath},

    {"RunAsAdmin", l_RunAsAdmin},
    {"RunAsyncPrepare", l_RunAsyncPrepare},
    {"ServiceSetBinaryPath", l_ServiceSetBinaryPath},
    {"ServiceState", l_ServiceState},
    {"Sleep", l_Sleep},
    {"SetupFailed", l_SetupFailed},

    {"RegGetValue", l_RegGetValue},
    {"RegQueryValue", l_RegQueryValue},
    {"RegGetDefaultValue", l_RegGetDefaultValue},
    {"RegSetValue", l_RegSetValue},
    {"SetServiceEnvironment", l_SetServiceEnvironment},
    {"RegDeleteValue", l_RegDeleteValue},
    {"RegDeleteKey", l_RegDeleteKey},

    {"SysACP", l_SysACP},
    {"SysUILang", l_SysUILang},
    {"SysEnvSet", l_SysEnvSet},
    {"SysGetArch", l_SysGetArch},
    {"SysGetArg", l_SysGetArg},
    {"SysGetInstalledSoftware", l_SysGetInstalledSoftware},
    {"SysIsWin10OrLater", l_SysIsWin10OrLater},
    {"SysNetworkAvailable", l_SysNetworkAvailable},
    {"SysPathAdd", l_SysPathAdd},

    {"StateRead", l_StateRead},
    {"StateWrite", l_StateWrite},
    {"CheckpointGet", l_CheckpointGet},
    {"CheckpointSet", l_CheckpointSet},

    {NULL, NULL}
};

int luaopen_reg(lua_State* L) 
{
    luaL_newlib(L, reglib);
    return 1;
}

//////////////////////////////////////////////////////////////////////////

static int l_MissingLuaFunction(lua_State* L)
{
    lua_pushnil(L);
    return 1;
}

static int ExtractLuaErrorLine(const std::string& msg)
{
    size_t closeBracket = msg.find("]:");
    if (closeBracket == std::string::npos)
        return -1;

    size_t lineStart = closeBracket + 2;
    size_t lineEnd = msg.find(':', lineStart);
    if (lineEnd == std::string::npos || lineEnd <= lineStart)
        return -1;

    try {
        return std::stoi(msg.substr(lineStart, lineEnd - lineStart));
    }
    catch (...) {
        return -1;
    }
}

static void LogLuaSourceContext(const char* source, int errorLine)
{
    if (source == nullptr || errorLine <= 0)
        return;

    int currentLine = 1;
    const char* lineBegin = source;
    while (*lineBegin && currentLine < errorLine) {
        if (*lineBegin == '\n')
            ++currentLine;
        ++lineBegin;
    }
    if (!*lineBegin)
        return;

    const char* lineEnd = lineBegin;
    while (*lineEnd && *lineEnd != '\r' && *lineEnd != '\n')
        ++lineEnd;

    std::string line(lineBegin, lineEnd - lineBegin);
    APPLOG(Log::LOG_ERROR)("[Lua] Error near source line %d: %s\n", errorLine, line.c_str());
}

lua_function_base::lua_function_base(lua_State* vm, const std::string& func)
    : m_vm(vm), m_func(-1), m_funcName(func)
{
    lua_getglobal(m_vm, func.c_str());
    if (!lua_isfunction(m_vm, -1)) {
        lua_pop(m_vm, 1);
        APPLOG(Log::LOG_ERROR)("[Lua] Function not found: %s\n", func.c_str());
        lua_pushcfunction(m_vm, l_MissingLuaFunction);
        m_func = luaL_ref(m_vm, LUA_REGISTRYINDEX);
    }
    else {
        m_func = luaL_ref(m_vm, LUA_REGISTRYINDEX);
    }
}

lua_function_base::lua_function_base(const lua_function_base& func)
    : m_vm(func.m_vm), m_funcName(func.m_funcName)
{
    lua_rawgeti(m_vm, LUA_REGISTRYINDEX, func.m_func);
    m_func = luaL_ref(m_vm, LUA_REGISTRYINDEX);
}

lua_function_base::~lua_function_base()
{
    luaL_unref(m_vm, LUA_REGISTRYINDEX, m_func);
}

lua_function_base& lua_function_base::operator=(const lua_function_base& func)
{
    if (this != &func) {
        m_vm = func.m_vm;
        m_funcName = func.m_funcName;
        lua_rawgeti(m_vm, LUA_REGISTRYINDEX, func.m_func);
        m_func = luaL_ref(m_vm, LUA_REGISTRYINDEX);
    }
    return *this;
}

void lua_function_base::push_value(lua_State* vm, int n)
{
    lua_pushinteger(vm, lua_Integer(n));
}

void lua_function_base::push_value(lua_State* vm, lua_Integer n)
{
    lua_pushinteger(vm, n);
}

void lua_function_base::push_value(lua_State* vm, lua_Number n)
{
    lua_pushnumber(vm, n);
}

void lua_function_base::push_value(lua_State* vm, bool b)
{
    lua_pushboolean(vm, b);
}

void lua_function_base::push_value(lua_State* vm, const std::string& s)
{
    lua_pushstring(vm, s.c_str());
}

bool lua_function_base::call(int args, int results)
{
    // Push traceback handler before args/function
    lua_pushcfunction(m_vm, [](lua_State* L) -> int {
        luaL_traceback(L, L, lua_tostring(L, 1), 1);
        return 1;
    });
    // Move handler below function and args: stack is [handler, func, args...]
    lua_insert(m_vm, -(args + 2));

    int handlerIdx = lua_gettop(m_vm) - args - 1;
    int status = lua_pcall(m_vm, args, results, handlerIdx);
    lua_remove(m_vm, handlerIdx); // remove handler

    if (status != 0) {
        const char* err = lua_tostring(m_vm, -1);
        if (err) {
            APPLOG(Log::LOG_ERROR)("[Lua] Function %s failed: %s\n", m_funcName.c_str(), err);
            OutputDebugStringA(err);
            OutputDebugStringA("\n");
        }
        lua_pop(m_vm, 1);
        return false;
    }
    return true;
}

//////////////////////////////////////////////////////////////////////////

lua_base::lua_base()
{
    lua_ = luaL_newstate();
    luaL_openlibs(lua_);
    lua_pushlightuserdata(lua_, this);
    lua_setfield(lua_, LUA_REGISTRYINDEX, "installx.vm");
    luaL_requiref(lua_, "installx", luaopen_reg, 1);
    lua_pop(lua_, 1);

    // Load the embedded base library (HRootKey, CSIDL, RunBatchFile, ErrorHint)
    if (luaL_dostring(lua_, g_install_base_lua) != LUA_OK) {
        const char* err = lua_tostring(lua_, -1);
        OutputDebugStringA(err ? err : "installx base library load failed");
        lua_pop(lua_, 1);
    }
}

lua_base::~lua_base()
{
    if (lua_)
        lua_close(lua_);
}

int lua_base::load_file(const char* fullpath)
{
    struct stat st;
    if (::stat(fullpath, &st) < 0)
        return -1;
    int ret = luaL_dofile(lua_, fullpath);
    if (ret != 0)
        return -1;
    return 0;
}

int lua_base::load_string(const char* cstr)
{
    return load_string(cstr, cstr ? strlen(cstr) : 0);
}

int lua_base::load_string(const char* cstr, size_t len)
{
    int ret = (cstr == nullptr) ? LUA_ERRSYNTAX : luaL_loadbuffer(lua_, cstr, len, "Install.lua");
    if (ret == 0)
        ret = lua_pcall(lua_, 0, LUA_MULTRET, 0);
    if (ret != 0) {
        const char* err = lua_tostring(lua_, -1);
        std::string msg = err ? err : "unknown error";
        lua_pop(lua_, 1);
        APPLOG(Log::LOG_ERROR)("[Lua] Script load error: %s\n", msg.c_str());
        LogLuaSourceContext(cstr, ExtractLuaErrorLine(msg));
        OutputDebugStringA(("[Lua] " + msg + "\n").c_str());
        return -1;
    }
    return 0;
}

//////////////////////////////////////////////////////////////////////////

InstallLua::InstallLua(DuiLib::CPaintManagerUI* pPaingManger, const std::string& version)
{
    _pPaintManager = pPaingManger;
    _strVersion = version;

    // Derive a per-installer state file path from the window title.
    // Stored in %TEMP%\InstallXpress\<title>.state
    wchar_t tempDir[MAX_PATH] = {};
    GetTempPathW(MAX_PATH, tempDir);
    std::wstring stateDir = std::wstring(tempDir) + L"InstallXpress\\";
    CreateDirectoryW(stateDir.c_str(), NULL);
    std::wstring title = Utf82Unicode(version);
    // Sanitize: replace all characters invalid in Windows file names with '_'
    for (wchar_t& c : title) {
        if (c == L'\\' || c == L'/' || c == L':' || c == L'*' || c == L'?' ||
            c == L'"'  || c == L'<' || c == L'>' || c == L'|')
            c = L'_';
    }
    // Trim trailing dots and spaces (also illegal in Windows file names)
    while (!title.empty() && (title.back() == L'.' || title.back() == L' '))
        title.pop_back();
    _strStateFile = stateDir + title + L".state";
}

InstallLua::~InstallLua()
{

}

void InstallLua::OnInitialize()
{
    lua_function<void> func(lua_, "OnInitialize");
    func();
}

void InstallLua::OnButtonClick(const std::string& strButtonName)
{
    lua_function<void> func(lua_, "OnButtonClick");
    func(strButtonName);
}

void InstallLua::OnSelChanged(const std::string& strButtonName, bool isSelected)
{
    lua_function<void> func(lua_, "OnSelChanged");
    func(strButtonName, isSelected);
}

void InstallLua::OnUnzipProgress(int nNotifyID, unsigned nFileNum, unsigned nCurFileIndex, unsigned long long i64TotalSize, unsigned long long iCurSize)
{
    lua_function<void> func(lua_, "OnUnzipProgress");
    func(nNotifyID, (lua_Integer)nFileNum, (lua_Integer)nCurFileIndex, (lua_Integer)i64TotalSize, (lua_Integer)iCurSize);
}

void InstallLua::ResetInstallPath(const std::string& strInstallPath)
{
    lua_function<void> func(lua_, "ResetInstallPath");
    func(strInstallPath);
}

void InstallLua::PreSetup()
{
    lua_function<void> func(lua_, "PreSetup");
    func();
}

namespace {

// Calls a Lua function that may report failure by returning false; see InstallLua::PostSetup.
class LuaStatusFunction : public lua_function_base
{
public:
    LuaStatusFunction(lua_State* vm, const std::string& func)
        : lua_function_base(vm, func)
    {
    }

    bool operator()()
    {
        lua_rawgeti(m_vm, LUA_REGISTRYINDEX, m_func);
        if (!call(0, 1)) {
            return false;  // already logged by call(); a Lua error must fail the installation
        }
        bool explicit_false = lua_isboolean(m_vm, -1) && !lua_toboolean(m_vm, -1);
        lua_pop(m_vm, 1);
        return !explicit_false;
    }
};

}  // namespace

bool InstallLua::PostSetup()
{
    LuaStatusFunction func(lua_, "PostSetup");
    return func();
}

bool InstallLua::CallStrictStatusFunction(const std::string& funcName)
{
    lua_getglobal(lua_, funcName.c_str());
    if (!lua_isfunction(lua_, -1)) {
        lua_pop(lua_, 1);
        APPLOG(Log::LOG_ERROR)("[Lua] Strict function not found: %s\n", funcName.c_str());
        return false;
    }
    lua_pushcfunction(lua_, [](lua_State* L) -> int {
        luaL_traceback(L, L, lua_tostring(L, 1), 1);
        return 1;
    });
    lua_insert(lua_, -2);
    int handlerIdx = lua_gettop(lua_) - 1;
    int status = lua_pcall(lua_, 0, 1, handlerIdx);
    lua_remove(lua_, handlerIdx);
    if (status != 0) {
        const char* err = lua_tostring(lua_, -1);
        if (err) {
            APPLOG(Log::LOG_ERROR)("[Lua] Strict function %s raised error: %s\n", funcName.c_str(), err);
            OutputDebugStringA(err);
            OutputDebugStringA("\n");
        }
        lua_pop(lua_, 1);
        return false;
    }
    bool ok = lua_isboolean(lua_, -1) && (lua_toboolean(lua_, -1) != 0);
    lua_pop(lua_, 1);
    return ok;
}

void InstallLua::CallVoidIfExists(const std::string& funcName)
{
    lua_getglobal(lua_, funcName.c_str());
    if (!lua_isfunction(lua_, -1)) {
        lua_pop(lua_, 1);
        return;
    }
    lua_pop(lua_, 1);
    lua_function<void> func(lua_, funcName);
    func();
}


std::string InstallLua::QueryByKey_String(const std::string& keyName)
{
    lua_function<std::string> func(lua_, "QueryByKey");
    return func(keyName);
}

bool InstallLua::QueryByKey_Bool(const std::string& keyName)
{
    lua_function<bool> func(lua_, "QueryByKey");
    return func(keyName);
}

void InstallLua::SetByKey_String(const std::string& keyName, const std::string& strValue)
{
    lua_function<void> func(lua_, "SetByKey");
    return func(keyName, strValue);
}
