-- FrontAPC UnInstall script.
-- HRootKey, CSIDL, RunBatchFile, ErrorHint are provided by the framework base library.
--
-- The native host (CUninstallMainFrame) drives the UI, then calls:
--   OnInitialize()  -- when the window is ready
--   PreSetup()      -- after the user confirms (at once for /s), on the worker thread
-- Before PreSetup() the native host checks QueryByKey("RecordError") and that it runs from the
-- recorded install path (QueryByKey("InstallPath"), "" without a record); after it, it removes the
-- directory of the running UnInstall.exe (<InstallPath>\Uninstall), and the install path if nothing
-- is left in it.
--
-- PreSetup() undoes projects/FrontAPCSetup/Install/Install.lua, and only for a record that is
-- complete: the install path, Common.Runtime (every install records it), the install id matching
-- the marker file Install.lua writes into the install path, and no service name other than
-- FrontAPC (the only one Install.lua installs). A record short of any of them, or one that cannot be read, deletes
-- nothing: running setup again repairs it. Then, for the recorded components only: their programs
-- are stopped (KeelDeck, the modeler, the command-line tools, what runs from Host\), FrontAPC's own
-- KeelHost service is stopped and removed, their program directories (Host\, Deck\, Modeler\,
-- Tools\, Redist\) deleted; then the shortcuts it recorded, the PATH entry when it added it, the
-- registry entries and the marker. Every step is checked; the first that fails stops PreSetup with
-- the registry, the uninstall entry and the uninstaller in place, and QueryByKey("UninstallError")
-- tells the native host, which reports it (exit code 1) instead of removing itself: running the
-- uninstaller again retries. The instances' projects and data in Data\ (KeelHost's projects_dir) are never deleted,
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
local COMPONENTS_KEY = PRODUCT_KEY .. "\\Components"
local UNINSTALL_KEY = "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall"
local INSTALL_MARKER = "FrontAPC.install"  -- written by Install.lua: "FrontAPC <InstallId>"
local ENV_KEY = "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment"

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
    READ_FAILED  = "无法读取 FrontAPC 的安装登记 %s（错误 %s），卸载程序不删除任何东西。请以管理员身份重新运行卸载",
    INCOMPLETE   = "FrontAPC 的安装登记不完整或与安装目录不符（%s），卸载程序不删除任何东西。请重新运行 FrontAPC 安装程序修复后再卸载",
    OTHER_SERVICE = "FrontAPC 登记的服务名是 %s，本卸载程序只管理名为 FrontAPC 的服务，不删除任何东西。请用安装它的那个版本的卸载程序卸载",
    PATH_NOT_REMOVED = "无法从系统 PATH 中删除 %s。请检查权限后重新运行卸载",
    REGISTRY_NOT_REMOVED = "无法删除注册表 HKLM\\%s。请以管理员身份重新运行卸载",
}

local _strResourceEN = {
    SETUP        = "FrontAPC Uninstall",
    UNINSTALLING = "Uninstalling",
    NO_RECORD    = "FrontAPC has no installation record on this machine; the uninstaller deletes nothing",
    SERVICE_NOT_STOPPED = "The FrontAPC service %s did not stop (state %s); no file was deleted. Stop the service and run the uninstaller again",
    SERVICE_NOT_REMOVED = "Could not delete the FrontAPC service %s (state %s). Close programs that hold it open, such as the Services console, and run the uninstaller again",
    PROCESS_NOT_STOPPED = "Could not stop %s (error %s). Close the program and run the uninstaller again",
    DELETE_FAILED = "Could not delete %s; files may be in use. Close the programs and run the uninstaller again",
    READ_FAILED  = "Could not read the FrontAPC installation record %s (error %s); the uninstaller deletes nothing. Run it again as an administrator",
    INCOMPLETE   = "The FrontAPC installation record is incomplete or does not match the install path (%s); the uninstaller deletes nothing. Run FrontAPC setup again to repair it, then uninstall",
    OTHER_SERVICE = "FrontAPC is recorded with the service name %s, but this uninstaller only manages a service named FrontAPC and deletes nothing. Uninstall with the uninstaller of the version that installed it",
    PATH_NOT_REMOVED = "Could not remove %s from the system PATH. Check the permissions and run the uninstaller again",
    REGISTRY_NOT_REMOVED = "Could not delete HKLM\\%s. Run the uninstaller again as an administrator",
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

-- The value (non-empty, as a string); nil and false when it is not there; nil and the Win32 error
-- when it cannot be read (it may be there).
local function regQuery(path, name)
    local value, code = installx.RegQueryValue(HRootKey.HKEY_LOCAL_MACHINE, path, name)
    if value ~= nil then return NonEmpty(value), nil end
    if code == 2 then return nil, false end
    return nil, code or "?"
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

local function pathHasEntry(dir)
    for entry in tostring(regGet(ENV_KEY, "Path") or ""):gmatch("([^;]+)") do
        if SamePath(entry, dir) then return true end
    end
    return false
end

-- Removes dir from the system PATH (reverse of Install's SysPathAdd); true when it is gone
-- afterwards. RegSetValue keeps PATH a REG_EXPAND_SZ.
local function removePathEntry(dir)
    local pathValue = regGet(ENV_KEY, "Path")
    if type(pathValue) ~= "string" then return not pathHasEntry(dir) end
    local kept, removed = {}, false
    for entry in pathValue:gmatch("([^;]+)") do
        if SamePath(entry, dir) then
            removed = true
        else
            table.insert(kept, entry)
        end
    end
    if removed then
        installx.LogPrint("Remove " .. dir .. " from PATH")
        installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, ENV_KEY, "Path", table.concat(kept, ";"))
    end
    return not pathHasEntry(dir)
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

-- Program directories by the component that puts them there. Uninstall\ is the native host's.
local COMPONENT_DIRS = {
    {"FrontAPC.Server", "Host"}, {"FrontAPC.Python", "Host"}, {"FrontAPC.KeelDeck", "Deck"},
    {"FrontAPC.Modeler", "Modeler"}, {"FrontAPC.Tools", "Tools"},
    {"Common.Runtime", "Redist"}, {"Common.OpcCore", "Redist"},
}
-- The programs of a component that may run from the install path; Host\'s once the service has
-- stopped.
local CLIENT_PROGRAMS = {
    {"FrontAPC.KeelDeck", "Deck\\KeelDeck.exe"}, {"FrontAPC.Modeler", "Modeler\\FrontSensor.exe"},
    {"FrontAPC.Tools", "Tools\\frontsensorctrl.exe"}, {"FrontAPC.Tools", "Tools\\frontsensor_paracmp.exe"},
}
local HOST_PROGRAMS = {"KeelHost.exe", "HostVM.exe", "modules\\FrontSensor\\frontsensor_scripthost.exe"}

local _recordPath = nil   -- the recorded install path, nil without a record
local _recordError = nil  -- why the record cannot be used, nil when it is complete
local _components = {}    -- recorded component keys -> true

-- Reads the record and checks that it is complete and describes the install path: the install
-- path, Common.Runtime, the install id matching the marker in the install path, and no service
-- name other than FrontAPC. Sets _recordError otherwise.
local function readRecord()
    _recordPath, _recordError, _components = nil, nil, {}
    local path, code = regQuery(PRODUCT_KEY, "InstallPath")
    if code then
        _recordError = string.format(_strResource.READ_FAILED, "InstallPath", tostring(code))
        return
    end
    if path == nil then
        _recordError = _strResource.NO_RECORD
        return
    end
    _recordPath = path
    resetInstallPath(path)

    for _, entry in ipairs(COMPONENT_DIRS) do
        local value, err = regQuery(COMPONENTS_KEY, entry[1])
        if err then
            _recordError = string.format(_strResource.READ_FAILED, "Components\\" .. entry[1], tostring(err))
            return
        end
        _components[entry[1]] = value ~= nil
    end
    if not _components["Common.Runtime"] then
        _recordError = string.format(_strResource.INCOMPLETE, "Components\\Common.Runtime")
        return
    end

    local id, idError = regQuery(PRODUCT_KEY, "InstallId")
    if idError then
        _recordError = string.format(_strResource.READ_FAILED, "InstallId", tostring(idError))
        return
    end
    local marker = Join(_dirInstall, INSTALL_MARKER)
    if id == nil or installx.FileReadText(marker) ~= PRODUCT .. " " .. id .. "\n" then
        _recordError = string.format(_strResource.INCOMPLETE, id == nil and "InstallId" or marker)
        return
    end

    -- The service is always FrontAPC (Install.lua refuses /service=). A record naming another one
    -- comes from an early build that allowed it: removing Host\ would leave that service behind, so
    -- nothing is deleted. A missing or unreadable name is no problem: it can only be FrontAPC.
    _serviceName = DEFAULT_SERVICE
    local name = regQuery(PRODUCT_KEY, "ServiceName")
    if name ~= nil and name:lower() ~= DEFAULT_SERVICE:lower() then
        _recordError = string.format(_strResource.OTHER_SERVICE, name)
        return
    end
    if ServiceIsOurs() and not _components["FrontAPC.Server"] then
        _recordError = string.format(_strResource.INCOMPLETE, "Components\\FrontAPC.Server")
    end
end

function OnInitialize()
    local acp = installx.SysACP()
    if acp == 936 then
        _strResource = _strResourceCN
    else
        _strResource = _strResourceEN
    end
    readRecord()
    installx.LogPrint("UnInstall OnInitialize, install path: " .. tostring(_recordPath) .. ", service: "
                      .. _serviceName .. (_recordError and (", " .. _recordError) or ""))
end

local _failure = nil  -- the message of the step that failed, for the native host

local function fail(message)
    _failure = message
    installx.LogPrint("UnInstall failed: " .. message)
end

local function stopProgram(path)
    local stopped, code = installx.ProcessStopAtPath(path)
    if not stopped then
        return false, string.format(_strResource.PROCESS_NOT_STOPPED, path, tostring(code))
    end
    return true
end

function PreSetup()
    installx.LogPrint("UnInstall PreSetup begin")
    _failure = nil
    readRecord()
    if _recordError then
        return fail(_recordError)
    end

    -- 1. The client programs of the recorded components.
    for _, entry in ipairs(CLIENT_PROGRAMS) do
        if _components[entry[1]] then
            local stopped, problem = stopProgram(Join(_dirInstall, entry[2]))
            if not stopped then return fail(problem) end
        end
    end

    -- 2. FrontAPC's KeelHost service: stopped, each confirmed by the service control manager. A
    --    service of the recorded name that runs another installation stays.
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

    -- 3. Whatever still runs from Host\ (a worker or script host left behind), then the service.
    local dirs, seen = {}, {}
    for _, entry in ipairs(COMPONENT_DIRS) do
        if _components[entry[1]] and not seen[entry[2]] then
            seen[entry[2]] = true
            table.insert(dirs, Join(_dirInstall, entry[2]))
        end
    end
    if seen["Host"] then
        for _, relative in ipairs(HOST_PROGRAMS) do
            local stopped, problem = stopProgram(Join(_dirHost, relative))
            if not stopped then return fail(problem) end
        end
    end
    if ServiceIsOurs() then
        hostCommand("service remove " .. _serviceName, 60)
        local removed, now = waitService(_serviceName, 10, function(s) return s == nil end)
        if not removed then
            return fail(string.format(_strResource.SERVICE_NOT_REMOVED, _serviceName, tostring(now)))
        end
    end

    -- 4. The program directories of the recorded components. Data\ stays.
    for _, dir in ipairs(dirs) do
        if not deleteIfExists(dir) then
            return fail(string.format(_strResource.DELETE_FAILED, dir))
        end
    end

    -- 5. The shortcuts this setup recorded (a file of the same name it did not create stays), the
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

    -- 6. PATH, only when this setup added the entry.
    local tools = Join(_dirInstall, "Tools")
    if regGet(PRODUCT_KEY, "ToolsPathAdded") == "1" and not removePathEntry(tools) then
        return fail(string.format(_strResource.PATH_NOT_REMOVED, tools))
    end

    -- 7. The registration: the uninstall entry first, FrontAPC's key last, so that a failure leaves
    --    the record that lets the uninstaller run again. Each is confirmed gone.
    local hklm = HRootKey.HKEY_LOCAL_MACHINE
    local entryKey = UNINSTALL_KEY .. "\\" .. PRODUCT
    installx.RegDeleteKey(hklm, UNINSTALL_KEY, PRODUCT)
    local _, entryLeft = regQuery(entryKey, "UninstallString")
    if entryLeft ~= false then
        return fail(string.format(_strResource.REGISTRY_NOT_REMOVED, entryKey))
    end
    installx.RegDeleteKey(hklm, "Software", PRODUCT)
    local _, productLeft = regQuery(PRODUCT_KEY, "InstallPath")
    local _, componentsLeft = regQuery(COMPONENTS_KEY, "Common.Runtime")
    if productLeft ~= false or componentsLeft ~= false then
        return fail(string.format(_strResource.REGISTRY_NOT_REMOVED, PRODUCT_KEY))
    end

    -- 8. The install marker, last: once the record is gone it proves nothing, and a marker left
    --    behind does not keep setup from installing here again.
    if not deleteIfExists(Join(_dirInstall, INSTALL_MARKER)) then
        installx.LogPrint("Could not delete " .. Join(_dirInstall, INSTALL_MARKER))
    end

    installx.LogPrint("UnInstall PreSetup done, exe home left for native cleanup: " .. _dirExeHome)
end

function PostSetup()
end

function OnButtonClick(btnName)
end

function QueryByKey(keyName)
    if keyName == "InstallPath" then
        return _recordPath and _dirInstall or ""  -- the native host reads a string: never nil
    elseif keyName == "AppHome" then
        return _dirExeHome
    elseif keyName == "RecordError" then
        return _recordError or ""
    elseif keyName == "UninstallError" then
        return _failure or ""
    end
end
