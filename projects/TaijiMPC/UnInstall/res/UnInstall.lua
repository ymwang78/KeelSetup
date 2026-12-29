-- TaijiMPC UnInstall script.
-- HRootKey, CSIDL, RunBatchFile, ErrorHint are provided by the framework base library.
--
-- The native host (CUninstallMainFrame) drives the UI, then calls:
--   OnInitialize()  -- when the window is ready
--   PreSetup()      -- after the user confirms, on the worker thread
-- and afterwards recursively deletes the directory the running UnInstall.exe
-- lives in (e.g. <InstallPath>\TaiJiMPC5) and self-deletes it.
--
-- Therefore PreSetup() performs all product-specific cleanup (stopping
-- services, unregistering COM servers, removing registry keys / shortcuts and
-- deleting every *other* install sub-directory). It is the reverse of
-- projects/TaijiMPC/Install/Install.lua.

local DEFAULT_INSTALL_PATH = "C:\\TaijiControl"

local _dirCompany = DEFAULT_INSTALL_PATH
-- The directory that holds the running UnInstall.exe; the native host removes it.
local _dirExeHome = _dirCompany .. "\\TaiJiMPC5"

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

local function normalizePath(path)
    return cleanPath(path):lower()
end

local function samePath(a, b)
    if a == nil or b == nil then return false end
    local pa = tostring(a):gsub('^%s*"(.-)"%s*$', "%1")
    local pb = tostring(b):gsub('^%s*"(.-)"%s*$', "%1")
    return normalizePath(pa) == normalizePath(pb)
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

-- True when TaijiMPC6 is present in the same install root: its client exists, its host service
-- ("KeelHost" under KeelHost\, migrated "HostVM" under KeelHost\, or legacy "HostVM" under
-- HostVM\) points into <installPath>, or TaijiMPC6 is registered and its uninstaller lives here
-- (for component-only installs such as DataService or TaijiSim).
function HasTaijiMPC6()
    if installx.FilePathExists(_dirCompany .. "\\TaiJiMPC6\\TaiJiMPC.exe") then
        return true
    end
    if installx.FilePathExists(_dirCompany .. "\\TaijiHost6\\TaijiHost.exe")
        or samePath(serviceExecutable("TaijiHost6"), _dirCompany .. "\\TaijiHost6\\TaijiHost.exe") then
        return true
    end
    local keelhostExe = serviceExecutable("KeelHost")
    if keelhostExe ~= nil and isUnderDir(keelhostExe, _dirCompany .. "\\KeelHost") then
        return true
    end
    local hostvmExe = serviceExecutable("HostVM")
    if hostvmExe ~= nil and (isUnderDir(hostvmExe, _dirCompany .. "\\KeelHost")
                             or isUnderDir(hostvmExe, _dirCompany .. "\\HostVM")) then
        return true
    end
    if installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl\\TaiJiMPC6", "") ~= nil
        and installx.FilePathExists(_dirCompany .. "\\Uninstall\\UnInstall.exe") then
        return true
    end
    return false
end

-- True when the HostVM5 Windows service points to this install root's HostVM5\KeelHost.exe
-- (current) or HostVM5\HostVM.exe (legacy).
function HostVM5ServiceIsOurs()
    local exe = serviceExecutable("HostVM5")
    if exe == nil then return false end
    return samePath(exe, _dirCompany .. "\\HostVM5\\KeelHost.exe")
        or samePath(exe, _dirCompany .. "\\HostVM5\\HostVM.exe")
end

local function resetInstallPath(installPath)
    if installPath == nil or installPath == "" then
        installPath = DEFAULT_INSTALL_PATH
    end
    _dirCompany = cleanPath(installPath)
    _dirExeHome = _dirCompany .. "\\TaiJiMPC5"
end

local function deleteIfExists(path)
    if path ~= nil and path ~= "" and installx.FilePathExists(path) then
        installx.LogPrint("Delete: " .. path)
        return installx.FilePathDelete(path)
    end
    return true
end

-- Remove a directory only when it has no files or subdirectories left.
local function removeEmptyDir(path)
    if path == nil or path == "" or not installx.FilePathExists(path) then
        return
    end
    local files = installx.FilePathListFiles(path)
    if files ~= nil and #files == 0 then
        installx.LogPrint("Remove empty directory if empty: " .. path)
        installx.ProcessExecute('cmd.exe /c rmdir "' .. path .. '"', true, 10)
    end
end

-- Run an uninstall batch file only if it exists (safe no-op otherwise).
local function runUninstallBatch(batchPath, waitSec)
    if installx.FilePathExists(batchPath) then
        installx.LogPrint("RunUninstallBatch: " .. batchPath)
        RunBatchFile(batchPath, waitSec)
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

    local keepShared = HasTaijiMPC6()
    if not keepShared then
        local state = DataCollectorState(_dirCompany)
        if state == "conflict" or (state ~= "absent" and not RunDataCollectorBatch(_dirCompany, true)) then
            installx.LogPrint("TaiJiDataCollector: removal or ownership verification failed")
            return false
        end
    end
    if keepShared then
        installx.LogPrint("TaijiMPC6 or KeelHost/HostVM service detected under " .. _dirCompany .. "; keeping shared directories and registry")
    end

    -- 1. Stop running applications (only TaiJiMPC5's own executable, never TaiJiMPC6's).
    installx.ProcessStopAtPath(_dirExeHome .. "\\TaiJiMPC.exe")
    if not keepShared then
        installx.ProcessStopAtPath(_dirCompany .. "\\TaiJiOPCSim\\bin\\TaiJiOPCSim.exe")
    end

    -- 2. Stop and remove the HostVM5 Windows service only when its ImagePath belongs to this
    --    install root's HostVM5\KeelHost.exe or legacy HostVM5\HostVM.exe.
    local current = _dirCompany .. "\\TaijiHost5\\TaijiHost.exe"
    if samePath(serviceExecutable("TaijiHost5"), current) then
        installx.ProcessExecute("net.exe stop TaijiHost5", true, 30)
        if samePath(serviceExecutable("TaijiHost5"), current) then
            installx.ProcessExecute("sc.exe delete TaijiHost5", true, 15)
        end
    end
    installx.ProcessStopAtPath(current)
    deleteIfExists(current)
    local hostvm5Keel = _dirCompany .. "\\HostVM5\\KeelHost.exe"
    local hostvm5Legacy = _dirCompany .. "\\HostVM5\\HostVM.exe"
    local regExe = serviceExecutable("HostVM5")
    if regExe ~= nil then
        if HostVM5ServiceIsOurs() then
            local ctrlExe
            if installx.FilePathExists(regExe) then
                ctrlExe = regExe
            elseif installx.FilePathExists(hostvm5Keel) then
                ctrlExe = hostvm5Keel
            elseif installx.FilePathExists(hostvm5Legacy) then
                ctrlExe = hostvm5Legacy
            end
            if ctrlExe then
                if samePath(ctrlExe, hostvm5Legacy) then
                    installx.ProcessExecute("\"" .. ctrlExe .. "\" --stop HostVM5", true, 15)
                end
                installx.ProcessExecute("\"" .. ctrlExe .. "\" service stop HostVM5", true, 15)
                installx.ProcessExecute("\"" .. ctrlExe .. "\" service remove HostVM5", true, 15)
                if samePath(ctrlExe, hostvm5Legacy) then
                    installx.ProcessExecute("\"" .. ctrlExe .. "\" --uninstall HostVM5", true, 15)
                end
            else
                installx.ProcessExecute("net.exe stop HostVM5", true, 30)
                installx.ProcessExecute("sc.exe delete HostVM5", true, 15)
            end
        else
            installx.LogPrint("Skip HostVM5 service: belongs to another installation (" .. regExe .. ")")
        end
    end
    installx.ProcessStopAtPath(hostvm5Keel)
    if installx.FilePathExists(hostvm5Legacy) or (regExe ~= nil and samePath(regExe, hostvm5Legacy)) then
        installx.ProcessStopAtPath(hostvm5Legacy)
    end

    -- 3. Do NOT execute TaiJiOPCSim.exe -UnRegServer elevated: TaiJiOPCSim\ is Users-writable
    --    (executing a binary from it as Administrator would be an LPE, and -UnRegServer pops a
    --    modal MessageBox that keeps the exe locked). Its COM/DCOM keys are removed in step 6.

    -- 4. Uninstall the HASP runtime driver (reverse of haspdinst.exe -install).
    if not keepShared and installx.FilePathExists(_dirCompany .. "\\Common\\hasp\\haspdinst.exe") then
        installx.ProcessExecute("\"" .. _dirCompany .. "\\Common\\hasp\\haspdinst.exe\" -r -kp -nomsg", true, 30)
    end

    -- 5. Run uninstall counterparts of the install_*.bat scripts, when present.
    if not keepShared then
        runUninstallBatch(_dirCompany .. "\\TaiJiDataSvc\\uninstall_TaiJiDataSvc.bat", 30)
        runUninstallBatch(_dirCompany .. "\\TaijiPYSim\\uninstall_taijiopcsim.bat", 30)
    end

    -- 6. Remove TaiJiOPCSim's ProgID, COM class (32-bit view) and DCOM identity (AppID keys,
    --    shared by both views), written by RegisterTaiJiOPCSim() in Install.lua.
    if not keepShared then
        installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE,
            "SOFTWARE\\Classes", "TaiJi.OPC.Sim")
        installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE,
            "SOFTWARE\\Classes\\WOW6432Node\\CLSID", "{A48A6241-A024-4f99-B105-5DF8CCEA66BA}")
        installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE,
            "SOFTWARE\\Classes\\AppID", "{A48A6241-A024-4F99-B105-5DF8CCEA66BA}")
        installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE,
            "SOFTWARE\\Classes\\AppID", "TaiJiOPCSim.exe")
    end

    -- 7. Remove product registry entries. Keep Software\TaijiControl (InstallPath / PythonEnv /
    --    TaiJiMPC6 / KeelBase) when TaijiMPC6 or another product shares the tree.
    local hasTaijiMPC6Reg = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl\\TaiJiMPC6", "") ~= nil
    local hasKeelBaseReg = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl\\KeelBase", "") ~= nil
    if keepShared or hasTaijiMPC6Reg then
        installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl", "TaiJiMPC5")
        installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node\\TaijiControl", "TaiJiMPC5")
    elseif hasKeelBaseReg then
        installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl", "TaiJiMPC5")
        installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl", "PythonEnv")
        installx.RegDeleteValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl", "InstallPath")
        installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node", "TaijiControl")
    else
        installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE, "Software", "TaijiControl")
        installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node", "TaijiControl")
    end

    -- 8. Remove autostart entry (unless it belongs to TaiJiMPC6) and the Add/Remove-Programs entry.
    local runValue = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE,
        "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run", "TaijiMPC")
    if samePath(runValue, _dirExeHome .. "\\TaiJiMPC.exe") or (not keepShared and not hasTaijiMPC6Reg) then
        installx.RegDeleteValue(HRootKey.HKEY_LOCAL_MACHINE,
            "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run", "TaijiMPC")
    end
    installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE,
        "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall", "TaiJiMPC5")

    -- 9. Remove the Python environment changes (reverse of _FinishInstall).
    if not keepShared then
        removePathEntries(_dirCompany .. "\\WinPy313\\python", _dirCompany .. "\\WinPy313\\python\\Scripts")
        installx.RegDeleteValue(HRootKey.HKEY_LOCAL_MACHINE,
            "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment", "PYTHONHOME")
    end

    -- 10. Remove desktop and start-menu shortcuts; remove Programs\TaijiControl when now empty.
    local desktopDir = installx.FilePathGetSpecialLocation(CSIDL.COMMON_DESKTOPDIRECTORY)
    if desktopDir ~= nil and desktopDir ~= "" then
        deleteIfExists(desktopDir .. "\\TaiJiMPC5.lnk")
    end

    local startMenuDir = installx.FilePathGetSpecialLocation(CSIDL.COMMON_STARTMENU)
    if startMenuDir ~= nil and startMenuDir ~= "" then
        local menuGroupDir = startMenuDir .. "\\Programs\\TaijiControl"
        deleteIfExists(menuGroupDir .. "\\TaiJiMPC5.lnk")
        removeEmptyDir(menuGroupDir)
    end

    -- 11. Delete every install sub-directory except the one the running
    --      UnInstall.exe lives in (_dirExeHome); the native host removes that one.
    --      When TaijiMPC6 or its HostVM service shares _dirCompany, keep the shared directories.
    deleteIfExists(hostvm5Keel)
    deleteIfExists(hostvm5Legacy)
    if not keepShared then
        deleteIfExists(_dirCompany .. "\\WinPy313")
        deleteIfExists(_dirCompany .. "\\Win32")
        deleteIfExists(_dirCompany .. "\\TaiJiDataSvc")
        deleteIfExists(_dirCompany .. "\\TaiJiDataClient")
        deleteIfExists(_dirCompany .. "\\TaijiPYSim")
        deleteIfExists(_dirCompany .. "\\TaiJiOPCSim")
        deleteIfExists(_dirCompany .. "\\Common")
    end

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
