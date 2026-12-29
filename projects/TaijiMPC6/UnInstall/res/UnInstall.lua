-- TaijiMPC UnInstall script.
-- HRootKey, CSIDL, RunBatchFile, ErrorHint are provided by the framework base library.
--
-- The native host (CUninstallMainFrame) drives the UI, then calls:
--   OnInitialize()  -- when the window is ready
--   PreSetup()      -- after the user confirms, on the worker thread
-- and afterwards recursively deletes the directory the running UnInstall.exe
-- lives in (<InstallPath>\Uninstall, from Common.7z, which every installation
-- has whatever components were selected) and self-deletes it. Installers
-- before the component page put UnInstall.exe into <InstallPath>\TaiJiMPC6.
--
-- Therefore PreSetup() performs all product-specific cleanup (stopping
-- services, unregistering COM servers, removing registry keys / shortcuts and
-- deleting every *other* install sub-directory). It is the reverse of
-- projects/TaijiMPC6/Install/Install.lua.

local DEFAULT_INSTALL_PATH = "C:\\TaijiControl"

local _dirCompany = DEFAULT_INSTALL_PATH
-- The directory that holds the running UnInstall.exe; the native host removes it.
local _dirExeHome = _dirCompany .. "\\Uninstall"

local _strResourceCN = {
    SETUP        = "泰极MPC卸载程序",
    UNINSTALLING = "正在卸载",
}

local _strResourceEN = {
    SETUP        = "Tai-Ji MPC Uninstall",
    UNINSTALLING = "Uninstalling",
}

local _strResource = _strResourceCN

local function cleanPath(path)
    local value = tostring(path or ""):gsub("/", "\\")
    local prefix = ""
    if value:sub(1, 2) == "\\\\" then
        prefix = "\\\\"
        value = value:sub(3)
    end
    value = value:gsub("\\+", "\\"):gsub("\\+$", "")
    return prefix .. value
end

local function resetInstallPath(installPath)
    if installPath == nil or installPath == "" then
        installPath = DEFAULT_INSTALL_PATH
    end
    _dirCompany = cleanPath(installPath)
    _dirExeHome = _dirCompany .. "\\Uninstall"
end

local function deleteIfExists(path)
    if path ~= nil and path ~= "" and installx.FilePathExists(path) then
        installx.LogPrint("Delete: " .. path)
        return installx.FilePathDelete(path)
    end
    return true
end

-- Run an uninstall batch file only if it exists (safe no-op otherwise).
local function runUninstallBatch(batchPath, waitSec)
    if installx.FilePathExists(batchPath) then
        installx.LogPrint("RunUninstallBatch: " .. batchPath)
        RunBatchFile(batchPath, waitSec)
    end
end

local function normalizePath(path)
    return cleanPath(path):lower()
end

local function isUnderDir(path, dir)
    if path == nil or dir == nil then return false end
    local p = normalizePath(path)
    local d = normalizePath(dir)
    if d == "" then return false end
    local prefix = d .. "\\"
    return p:sub(1, #prefix) == prefix and #p > #prefix
end

local function serviceExecutable(name)
    local image = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE,
        "SYSTEM\\CurrentControlSet\\Services\\" .. name, "ImagePath")
    if type(image) ~= "string" or image == "" then
        return nil
    end
    local quoted = image:match('^%s*"([^"]+)"')
    if quoted then
        return quoted
    end
    local exe = image:match("^%s*(.-%.[eE][xX][eE])%s") or image:match("^%s*(.-%.[eE][xX][eE])$")
    if exe then
        return exe
    end
    return image:match("^%s*(%S+)")
end

-- True when Windows service `name` points into this install root's KeelHost\ (or legacy HostVM\
-- for "HostVM"). Never matches HostVM5\ or another installation's directory.
function ServiceBelongsToInstallRoot(name)
    local exe = serviceExecutable(name)
    if exe == nil then return false end
    local lname = tostring(name or ""):lower()
    local path = normalizePath(exe)
    if lname == "taijihost6" then
        return path == normalizePath(_dirCompany .. "\\TaijiHost6\\TaijiHost.exe")
    elseif lname == "keelhost" or lname == "hostvm" then
        return path == normalizePath(_dirCompany .. "\\KeelHost\\KeelHost.exe")
            or (lname == "hostvm" and (path == normalizePath(_dirCompany .. "\\HostVM\\HostVM.exe")
                or path == normalizePath(_dirCompany .. "\\TaijiHost6\\TaijiHost.exe")))
    end
    return false
end

local function stopProcessAtPath(path)
    if installx.ProcessStopAtPath then
        installx.ProcessStopAtPath(path)

    end
end

local function removeOwnedHostService(svcName)
    local regExe = serviceExecutable(svcName)
    if regExe == nil then
        return
    end
    if not ServiceBelongsToInstallRoot(svcName) then
        installx.LogPrint("Skip service " .. svcName .. ": belongs to another installation (" .. regExe .. ")")
        return
    end
    local ctrlExe
    if installx.FilePathExists(regExe) then
        ctrlExe = regExe
    elseif installx.FilePathExists(_dirCompany .. "\\TaijiHost6\\TaijiHost.exe") then
        ctrlExe = _dirCompany .. "\\TaijiHost6\\TaijiHost.exe"
    elseif installx.FilePathExists(_dirCompany .. "\\KeelHost\\KeelHost.exe") then
        ctrlExe = _dirCompany .. "\\KeelHost\\KeelHost.exe"
    elseif installx.FilePathExists(_dirCompany .. "\\HostVM\\HostVM.exe") then
        ctrlExe = _dirCompany .. "\\HostVM\\HostVM.exe"
    end
    if ctrlExe then
        if isUnderDir(ctrlExe, _dirCompany .. "\\HostVM") then
            installx.ProcessExecute("\"" .. ctrlExe .. "\" --stop " .. svcName, true, 15)
        end
        installx.ProcessExecute("\"" .. ctrlExe .. "\" service stop " .. svcName, true, 15)
        installx.ProcessExecute("\"" .. ctrlExe .. "\" service remove " .. svcName, true, 15)
        if isUnderDir(ctrlExe, _dirCompany .. "\\HostVM") then
            installx.ProcessExecute("\"" .. ctrlExe .. "\" --uninstall " .. svcName, true, 15)
        end
    else
        installx.ProcessExecute("net.exe stop " .. svcName, true, 30)
        installx.ProcessExecute("sc.exe delete " .. svcName, true, 15)
    end
end

-- Remove the given entries from the system PATH (reverse of Install SysPathAdd).
local function removePathEntries(...)
    local envKey = "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment"
    local pathValue = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, envKey, "Path")
    if pathValue == nil or pathValue == "" then
        return
    end

    local removals = {}
    for _, path in ipairs({ ... }) do
        removals[normalizePath(path)] = true
    end

    local kept = {}
    for entry in tostring(pathValue):gmatch("([^;]+)") do
        if entry ~= "" and not removals[normalizePath(entry)] then
            table.insert(kept, entry)
        end
    end

    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, envKey, "Path", table.concat(kept, ";"))
end

function OnInitialize()
    resetInstallPath(installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl", "InstallPath"))

    local acp = installx.SysACP()
    if acp == 936 then
        _strResource = _strResourceCN
    else
        _strResource = _strResourceEN
    end

    installx.LogPrint("UnInstall OnInitialize, dirCompany: " .. _dirCompany)
end

function PreSetup()
    installx.LogPrint("UnInstall PreSetup begin")

    -- 1. Stop running applications (only this install root's TaiJiMPC6 client).
    stopProcessAtPath(_dirCompany .. "\\TaiJiMPC6\\TaiJiMPC.exe")
    local keepShared = installx.FilePathExists(_dirCompany .. "\\TaijiHost5\\TaijiHost.exe")
        or installx.FilePathExists(_dirCompany .. "\\HostVM5\\HostVM.exe")
        or installx.FilePathExists(_dirCompany .. "\\HostVM5\\KeelHost.exe")
        or installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE,
            "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\TaiJiMPC5", "UninstallString") ~= nil
        or installx.FilePathExists(_dirCompany .. "\\TaiJiMPC5\\TaiJiMPC.exe")
    if not keepShared then
        local state = DataCollectorState(_dirCompany)
        if state == "conflict" or (state ~= "absent" and not RunDataCollectorBatch(_dirCompany, true)) then
            installx.LogPrint("TaiJiDataCollector: removal or ownership verification failed")
            return false
        end
    end
    removeOwnedHostService("TaijiHost6")
    local host = _dirCompany .. "\\TaijiHost6\\TaijiHost.exe"
    stopProcessAtPath(host)
    deleteIfExists(host)

    -- 2. Stop and remove the KeelHost Windows service (and/or legacy HostVM service) only when
    --    its ImagePath belongs to this install root; never touch HostVM5 or another installation.
    removeOwnedHostService("KeelHost")
    removeOwnedHostService("HostVM")
    stopProcessAtPath(_dirCompany .. "\\KeelHost\\KeelHost.exe")
    if installx.FilePathExists(_dirCompany .. "\\HostVM\\HostVM.exe") then
        stopProcessAtPath(_dirCompany .. "\\HostVM\\HostVM.exe")
    end

    -- Keep host configuration, scripts and project data for reinstallation.
    deleteIfExists(_dirCompany .. "\\KeelHost\\KeelHost.exe")
    deleteIfExists(_dirCompany .. "\\HostVM\\HostVM.exe")
    if keepShared then
        installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE,
            "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall", "TaiJiMPC6")
        installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl", "TaiJiMPC6")
        installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node\\TaijiControl", "TaiJiMPC6")
        deleteIfExists(installx.FilePathGetSpecialLocation(CSIDL.COMMON_DESKTOPDIRECTORY) .. "\\TaiJiMPC6.lnk")
        deleteIfExists(installx.FilePathGetSpecialLocation(CSIDL.COMMON_STARTMENU) .. "\\Programs\\TaijiControl\\TaiJiMPC6.lnk")
        deleteIfExists(_dirCompany .. "\\TaiJiMPC6")
        return true
    end
    stopProcessAtPath(_dirCompany .. "\\TaiJiOPCSim\\bin\\TaiJiOPCSim.exe")

    -- 3. Do NOT execute TaiJiOPCSim.exe -UnRegServer elevated: TaiJiOPCSim\ is Users-writable
    --    (executing a binary from it as Administrator would be an LPE, and -UnRegServer pops a
    --    modal MessageBox that keeps the exe locked). Its COM/DCOM keys are removed in step 6.

    -- 4. Uninstall the HASP runtime driver (reverse of haspdinst.exe -install), but only when setup put it
    --    on a machine that had none (value written by InstallHaspRuntime). Other software may use it.
    local ownDriver = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl\\TaiJiMPC6", "HaspRuntime")
    if ownDriver ~= nil and ownDriver ~= "" and installx.FilePathExists(_dirCompany .. "\\Common\\hasp\\haspdinst.exe") then
        installx.ProcessExecute("\"" .. _dirCompany .. "\\Common\\hasp\\haspdinst.exe\" -r -kp -nomsg", true, 30)
    end

    -- 5. Run uninstall counterparts of the install_*.bat scripts, when present.
    runUninstallBatch(_dirCompany .. "\\TaiJiDataSvc\\uninstall_TaiJiDataSvc.bat", 30)
    runUninstallBatch(_dirCompany .. "\\TaijiPYSim\\uninstall_taijiopcsim.bat", 30)

    -- 6. Remove TaiJiOPCSim's ProgID, COM class (32-bit view) and DCOM identity (AppID keys,
    --    shared by both views), written by RegisterTaiJiOPCSim() or earlier TaiJiMPC6 installers (#17).
    installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE,
        "SOFTWARE\\Classes", "TaiJi.OPC.Sim")
    installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE,
        "SOFTWARE\\Classes\\WOW6432Node\\CLSID", "{A48A6241-A024-4f99-B105-5DF8CCEA66BA}")
    installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE,
        "SOFTWARE\\Classes\\AppID", "{A48A6241-A024-4F99-B105-5DF8CCEA66BA}")
    installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE,
        "SOFTWARE\\Classes\\AppID", "TaiJiOPCSim.exe")

    -- Remove only this product's values. Other products also use Software\TaijiControl.
    for _, root in ipairs({"Software\\TaijiControl", "Software\\WOW6432Node\\TaijiControl"}) do
        installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE, root, "TaiJiMPC6")
        installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE, root, "PythonEnv")
        installx.RegDeleteValue(HRootKey.HKEY_LOCAL_MACHINE, root, "InstallPath")
    end

    -- 8. Remove autostart entry and the Add/Remove-Programs uninstall entry. The TaiJiMPC5 entry is
    --    left over from the earlier combined TaiJiMPC5 + TaiJiMPC6 packages; the shared directories it
    --    depends on are deleted below, so it goes too.
    installx.RegDeleteValue(HRootKey.HKEY_LOCAL_MACHINE,
        "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run", "TaijiMPC")
    installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE,
        "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall", "TaiJiMPC6")
    installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE,
        "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall", "TaiJiMPC5")

    -- 9. Remove the Python environment changes (reverse of _FinishInstall).
    removePathEntries(_dirCompany .. "\\WinPy313\\python", _dirCompany .. "\\WinPy313\\python\\Scripts")
    installx.RegDeleteValue(HRootKey.HKEY_LOCAL_MACHINE,
        "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment", "PYTHONHOME")

    -- 10. Remove desktop and start-menu shortcuts (TaiJiMPC5.lnk is left over from the combined packages).
    local desktopDir = installx.FilePathGetSpecialLocation(CSIDL.COMMON_DESKTOPDIRECTORY)
    deleteIfExists(desktopDir .. "\\TaiJiMPC5.lnk")
    deleteIfExists(desktopDir .. "\\TaiJiMPC6.lnk")

    local startMenuDir = installx.FilePathGetSpecialLocation(CSIDL.COMMON_STARTMENU)
    deleteIfExists(startMenuDir .. "\\Programs\\TaijiControl\\TaiJiMPC6.lnk")

    -- 11. Delete every install sub-directory except the one the running
    --      UnInstall.exe lives in (_dirExeHome); the native host removes that one.
    --      TaiJiMPC5 is the client left over from the combined packages.
    deleteIfExists(_dirCompany .. "\\TaiJiMPC6")
    deleteIfExists(_dirCompany .. "\\Tools")
    deleteIfExists(_dirCompany .. "\\WinPy313")
    deleteIfExists(_dirCompany .. "\\Win32")
    deleteIfExists(_dirCompany .. "\\TaiJiDataSvc")
    deleteIfExists(_dirCompany .. "\\TaiJiDataClient")
    deleteIfExists(_dirCompany .. "\\TaijiPYSim")
    deleteIfExists(_dirCompany .. "\\TaiJiOPCSim")
    deleteIfExists(_dirCompany .. "\\Common")

    installx.LogPrint("UnInstall PreSetup done, exe home left for native cleanup: " .. _dirExeHome)
    return true
end

function PostSetup()
end

function OnButtonClick(btnName)
end

function QueryByKey(keyName)
    if keyName == "InstallPath" then
        return _dirCompany
    elseif keyName == "AppHome" then
        return _dirExeHome
    end
end
