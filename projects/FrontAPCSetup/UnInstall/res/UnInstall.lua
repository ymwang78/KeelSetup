-- FrontAPC UnInstall script.
-- HRootKey, CSIDL, RunBatchFile, ErrorHint are provided by the framework base library.
--
-- The native host (CUninstallMainFrame) drives the UI, then calls:
--   OnInitialize()  -- when the window is ready
--   PreSetup()      -- after the user confirms (at once for /s), on the worker thread
-- The native host stops the installed KeelDeck, the offline modeler, frontsensorctrl and
-- frontsensor_paracmp before
-- PreSetup(), then removes the directory of the running UnInstall.exe (<InstallPath>\Uninstall)
-- after Lua cleanup. It removes the install path if nothing is left in it.
--
-- PreSetup() undoes the rest of projects/FrontAPCSetup/Install/Install.lua: FrontAPC's own KeelHost
-- service, the program directories of the components the install recorded (Host\, Deck\, Modeler\,
-- Tools\, Redist\), the shortcuts it recorded, the registry entries and the PATH entry when it
-- added it. Install.lua only installs into a directory that was empty (or held only Data\) or is
-- the recorded one, so what the record names is FrontAPC's. Every step is checked; the first that
-- fails stops PreSetup with the registry, the uninstall entry and the uninstaller in place, and
-- QueryByKey("UninstallError") tells the native host, which reports it (exit code 1) instead of
-- removing itself: running the uninstaller again retries. The instances' projects and data in Data\ (KeelHost's projects_dir) are never deleted,
-- nor are the OPC Core Components and the VC++ runtime, which other software may use. Nothing outside
-- the install path is touched: a service of the recorded name that runs another installation's
-- KeelHost stays as it is, and so do other products' installations.

local DEFAULT_PATH = "C:\\FrontAPC"
local DEFAULT_SERVICE = "FrontAPC"
local PRODUCT = "FrontAPC"
local VENDOR_KEY = "Software\\FrontAPC"  -- FrontAPC's own vendor key (OEM), nothing else under it
local PRODUCT_KEY = VENDOR_KEY
-- The shortcuts Install.lua records under PRODUCT_KEY, by value name.
local SHORTCUT_VALUES = {"DesktopShortcut", "DesktopModelerShortcut", "StartMenuDeckShortcut",
                         "StartMenuModelerShortcut", "StartMenuUninstallShortcut"}
local UNINSTALL_KEY = "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall"

local _dirInstall = DEFAULT_PATH
local _dirHost = DEFAULT_PATH .. "\\Host"
-- The directory that holds the running UnInstall.exe; the native host removes it.
local _dirExeHome = DEFAULT_PATH .. "\\Uninstall"
local _serviceName = DEFAULT_SERVICE

local _strResourceCN = {
    SETUP        = "FrontAPC 卸载程序",
    UNINSTALLING = "正在卸载",
    NO_RECORD    = "系统里没有 FrontAPC 的安装登记，卸载程序不删除任何东西",
    SERVICE_NOT_STOPPED = "FrontAPC 服务 %s 没有停下来（状态 %s），没有删除任何文件。请停止该服务后重新运行卸载",
    SERVICE_NOT_REMOVED = "无法删除 FrontAPC 服务 %s（状态 %s）。请关闭“服务”管理工具等打开它的程序后重新运行卸载",
    PROCESS_NOT_STOPPED = "无法关闭 %s（错误 %s）。请退出该程序后重新运行卸载",
    DELETE_FAILED = "无法删除 %s，可能有文件正被使用。请关闭相关程序后重新运行卸载",
}

local _strResourceEN = {
    SETUP        = "FrontAPC Uninstall",
    UNINSTALLING = "Uninstalling",
    NO_RECORD    = "FrontAPC has no installation record on this machine; the uninstaller deletes nothing",
    SERVICE_NOT_STOPPED = "The FrontAPC service %s did not stop (state %s); no file was deleted. Stop the service and run the uninstaller again",
    SERVICE_NOT_REMOVED = "Could not delete the FrontAPC service %s (state %s). Close programs that hold it open, such as the Services console, and run the uninstaller again",
    PROCESS_NOT_STOPPED = "Could not stop %s (error %s). Close the program and run the uninstaller again",
    DELETE_FAILED = "Could not delete %s; files may be in use. Close the programs and run the uninstaller again",
}

local _strResource = _strResourceCN

local function NonEmpty(value)
    if value == nil or value == true or value == false then return nil end
    value = tostring(value)
    if value == "" then return nil end
    return value
end

local function NormalizePath(path)
    local value = tostring(path or ""):gsub("/", "\\")
    value = value:gsub("\\+$", "")
    return value
end

local function SamePath(a, b)
    return a ~= nil and b ~= nil and NormalizePath(a):lower() == NormalizePath(b):lower()
end

local function Join(dir, name)
    if dir:sub(-1) == "\\" then return dir .. name end
    return dir .. "\\" .. name
end

local function resetInstallPath(installPath)
    _dirInstall = NormalizePath(NonEmpty(installPath) or DEFAULT_PATH)
    if _dirInstall:match("^%a:$") then _dirInstall = _dirInstall .. "\\" end
    _dirHost = Join(_dirInstall, "Host")
    _dirExeHome = Join(_dirInstall, "Uninstall")
end

local function regGet(path, name)
    return installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, path, name)
end

-- True when path is gone afterwards.
local function deleteIfExists(path)
    if path ~= nil and path ~= "" and installx.FilePathExists(path) then
        installx.LogPrint("Delete: " .. path)
        installx.FilePathDelete(path)
        return not installx.FilePathExists(path)
    end
    return true
end

-- Remove the given entries from the system PATH (reverse of Install's SysPathAdd). RegSetValue
-- keeps PATH a REG_EXPAND_SZ.
local function removePathEntries(...)
    local envKey = "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment"
    local pathValue = regGet(envKey, "Path")
    if pathValue == nil or pathValue == "" then
        return
    end

    local removals = {}
    for _, path in ipairs({ ... }) do
        removals[NormalizePath(path):lower()] = true
    end

    local kept, removed = {}, false
    for entry in tostring(pathValue):gmatch("([^;]+)") do
        if removals[NormalizePath(entry):lower()] then
            removed = true
        elseif entry ~= "" then
            table.insert(kept, entry)
        end
    end

    if removed then
        installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, envKey, "Path", table.concat(kept, ";"))
    end
end

local function serviceKey(name)
    return "SYSTEM\\CurrentControlSet\\Services\\" .. name
end

-- The executable a service runs, from its ImagePath, or nil when there is no such service.
local function serviceExecutable(name)
    local image = NonEmpty(regGet(serviceKey(name), "ImagePath"))
    if image == nil then return nil end
    local quoted = image:match('^%s*"([^"]+)"')
    if quoted then return quoted end
    return image:match("^%s*(.-%.[eE][xX][eE])") or image
end

-- The service runs the KeelHost of this install path (and not another installation's).
function ServiceIsOurs()
    local exe = serviceExecutable(_serviceName)
    if exe == nil then return false end
    return SamePath(exe, Join(_dirHost, "KeelHost.exe")) or SamePath(exe, Join(_dirHost, "HostVM.exe"))
end

-- Polls the service control manager until done(state) or about `seconds` have passed.
local function waitService(name, seconds, done)
    local state
    for _ = 1, seconds do
        state = installx.ServiceState(name)
        if done(state) then return true, state end
        installx.Sleep(1000)
    end
    state = installx.ServiceState(name)
    return done(state), state
end

local function hostCommand(args, waitSec)
    local keelhost = Join(_dirHost, "KeelHost.exe")
    local legacy = Join(_dirHost, "HostVM.exe")
    local exe = installx.FilePathExists(keelhost) and keelhost
        or (installx.FilePathExists(legacy) and legacy)
        or keelhost
    installx.LogPrint(exe .. " " .. args)
    installx.ProcessExecute("\"" .. exe .. "\" " .. args, true, waitSec)
end

function OnInitialize()
    resetInstallPath(regGet(PRODUCT_KEY, "InstallPath"))
    _serviceName = NonEmpty(regGet(PRODUCT_KEY, "ServiceName")) or DEFAULT_SERVICE

    local acp = installx.SysACP()
    if acp == 936 then
        _strResource = _strResourceCN
    else
        _strResource = _strResourceEN
    end

    installx.LogPrint("UnInstall OnInitialize, install path: " .. _dirInstall .. ", service: " .. _serviceName)
end

-- Program directories by the component that puts them there. Uninstall\ is the native host's.
local COMPONENT_DIRS = {
    {"FrontAPC.Server", "Host"}, {"FrontAPC.Python", "Host"}, {"FrontAPC.KeelDeck", "Deck"},
    {"FrontAPC.Modeler", "Modeler"}, {"FrontAPC.Tools", "Tools"},
    {"Common.Runtime", "Redist"}, {"Common.OpcCore", "Redist"},
}
-- What may run from Host\ once the service has stopped.
local HOST_PROGRAMS = {"KeelHost.exe", "HostVM.exe", "modules\\FrontSensor\\frontsensor_scripthost.exe"}

local _failure = nil  -- the message of the step that failed, for the native host

local function fail(message)
    _failure = message
    installx.LogPrint("UnInstall failed: " .. message)
end

local function recordedComponent(key)
    return NonEmpty(regGet(PRODUCT_KEY .. "\\Components", key)) ~= nil
end

function PreSetup()
    installx.LogPrint("UnInstall PreSetup begin")
    _failure = nil
    if NonEmpty(regGet(PRODUCT_KEY, "InstallPath")) == nil then
        return fail(_strResource.NO_RECORD)
    end

    -- 1. FrontAPC's KeelHost service: stopped, then removed, each confirmed by the service control
    --    manager. A service of the recorded name that runs another installation stays.
    if ServiceIsOurs() then
        local state = installx.ServiceState(_serviceName)
        if state ~= nil and state ~= "stopped" then
            if state ~= "unknown" then hostCommand("service stop " .. _serviceName, 120) end
            local stopped, now = waitService(_serviceName, 30, function(s) return s == nil or s == "stopped" end)
            if not stopped then
                return fail(string.format(_strResource.SERVICE_NOT_STOPPED, _serviceName, tostring(now)))
            end
        end
    end

    -- 2. Whatever still runs from Host\ (a worker or script host left behind).
    local dirs, seen = {}, {}
    for _, entry in ipairs(COMPONENT_DIRS) do
        if recordedComponent(entry[1]) and not seen[entry[2]] then
            seen[entry[2]] = true
            table.insert(dirs, Join(_dirInstall, entry[2]))
        end
    end
    if seen["Host"] then
        for _, relative in ipairs(HOST_PROGRAMS) do
            local path = Join(_dirHost, relative)
            local stopped, code = installx.ProcessStopAtPath(path)
            if not stopped then
                return fail(string.format(_strResource.PROCESS_NOT_STOPPED, path, tostring(code)))
            end
        end
    end

    if ServiceIsOurs() then
        hostCommand("service remove " .. _serviceName, 60)
        local removed, now = waitService(_serviceName, 10, function(s) return s == nil end)
        if not removed then
            return fail(string.format(_strResource.SERVICE_NOT_REMOVED, _serviceName, tostring(now)))
        end
    end

    -- 3. The program directories of the recorded components. Data\ stays.
    for _, dir in ipairs(dirs) do
        if not deleteIfExists(dir) then
            return fail(string.format(_strResource.DELETE_FAILED, dir))
        end
    end

    -- 4. The shortcuts this setup recorded (a file of the same name it did not create stays), the
    --    Start menu folder once it is empty. A shortcut is only deleted when the recorded path still
    --    is the standard one, under the public desktop or Start menu.
    local desktop = NonEmpty(installx.FilePathGetSpecialLocation(CSIDL.COMMON_DESKTOPDIRECTORY))
    local startMenu = NonEmpty(installx.FilePathGetSpecialLocation(CSIDL.COMMON_STARTMENU))
    local function underShellFolder(path)
        for _, folder in ipairs({desktop, startMenu}) do
            if folder and NormalizePath(path):lower():sub(1, #NormalizePath(folder) + 1) == NormalizePath(folder):lower() .. "\\" then
                return true
            end
        end
        return false
    end
    for _, value in ipairs(SHORTCUT_VALUES) do
        local path = NonEmpty(regGet(PRODUCT_KEY, value))
        if path and path:lower():match("%.lnk$") and underShellFolder(path) and not deleteIfExists(path) then
            return fail(string.format(_strResource.DELETE_FAILED, path))
        end
    end
    local menuDir = NonEmpty(regGet(PRODUCT_KEY, "StartMenuDir"))
    if menuDir and startMenu and SamePath(menuDir, Join(startMenu, "Programs\\" .. PRODUCT)) then
        local left = installx.FilePathListFiles(menuDir)
        local subdirs = installx.FilePathListDirs and installx.FilePathListDirs(menuDir) or {}
        if left ~= nil and #left == 0 and (subdirs == nil or #subdirs == 0) then
            deleteIfExists(menuDir)
        end
    end

    -- 5. PATH, only when this setup added the entry; then the registration.
    if regGet(PRODUCT_KEY, "ToolsPathAdded") == "1" then
        removePathEntries(Join(_dirInstall, "Tools"))
    end
    installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE, "Software", "FrontAPC")
    installx.RegDeleteKey(HRootKey.HKEY_LOCAL_MACHINE, UNINSTALL_KEY, PRODUCT)

    installx.LogPrint("UnInstall PreSetup done, exe home left for native cleanup: " .. _dirExeHome)
end

function PostSetup()
end

function OnButtonClick(btnName)
end

function QueryByKey(keyName)
    if keyName == "InstallPath" then
        return _dirInstall
    elseif keyName == "AppHome" then
        return _dirExeHome
    elseif keyName == "UninstallError" then
        return _failure or ""  -- the native host reads a string: never nil
    end
end
