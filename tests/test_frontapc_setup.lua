-- Run from the repository root: lua tests/test_frontapc_setup.lua
-- FrontAPCSetup: default selection, the install path and service name, the check that the KeelHost
-- service belongs to this install path, the FrontSensor instance fragment, the OEM names (FrontAPC's
-- own registry vendor key, publisher, service display name and description, Start menu folder), the
-- shortcuts, and the uninstaller. The stubs follow tests/test_keelbase_setup.lua.
local ROOT = "C:\\TaijiControl"
local INSTALL = "C:\\FrontAPC"
local DESKTOP = "C:\\Users\\Public\\Desktop"
local START_MENU = "C:\\ProgramData\\Microsoft\\Windows\\Start Menu"
local MENU_DIR = START_MENU .. "\\Programs\\FrontAPC"
local SYSTEM = "C:\\Windows\\System32"
local DECK_SHORTCUT = DESKTOP .. "\\FrontAPC.lnk"
local MODELER_SHORTCUT = DESKTOP .. "\\FrontSensor Modeler.lnk"
local MENU_DECK = MENU_DIR .. "\\FrontAPC.lnk"
local MENU_MODELER = MENU_DIR .. "\\FrontSensor Modeler.lnk"
local MENU_UNINSTALL = MENU_DIR .. "\\Uninstall FrontAPC.lnk"
local HOST = INSTALL .. "\\Host"
local MB = 1024 * 1024
local SIZES = {[150] = 20, [151] = 6, [160] = 8, [161] = 8, [162] = 29, [163] = 19, [164] = 6}
local MARKERS = {
    ["Common.Runtime"] = "Uninstall\\UnInstall.exe",
    ["Common.OpcCore"] = "Redist\\opc\\GBDA_Install_Prereq_x64.msi",
    ["FrontAPC.Server"] = "Host\\modules\\FrontSensor\\kh_frontsensor.dll",
    ["FrontAPC.Python"] = "Host\\modules\\WinPy313\\python\\Lib\\encodings\\__init__.py",
    ["FrontAPC.KeelDeck"] = "Deck\\KeelDeck.exe",
    ["FrontAPC.Modeler"] = "Modeler\\FrontSensor.exe",
    ["FrontAPC.Tools"] = "Tools\\frontsensorctrl.exe",
}
local ITEM_OF_RES = {[150] = "Common.Runtime", [151] = "Common.OpcCore",
    [160] = "FrontAPC.Server", [161] = "FrontAPC.Python", [162] = "FrontAPC.KeelDeck",
    [163] = "FrontAPC.Modeler", [164] = "FrontAPC.Tools"}
local ALL = {"Common.Runtime", "Common.OpcCore", "FrontAPC.Server", "FrontAPC.Python",
    "FrontAPC.KeelDeck", "FrontAPC.Modeler", "FrontAPC.Tools"}
local PRODUCT_KEY = "software\\frontapc"
local COMPONENTS_KEY = PRODUCT_KEY .. "\\components"
local SHARED_KEY = "software\\taijicontrol"   -- another vendor's root: never written or removed
local VC_KEY = "software\\microsoft\\visualstudio\\14.0\\vc\\runtimes\\x64"
local UNINSTALL_KEY = "software\\microsoft\\windows\\currentversion\\uninstall\\frontapc"
local ENV_KEY = "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment"

local files, registry, args, commands, ui, unzipped, failed, errors, serviceStates, subvms, freeBytes, missing
local failServiceConfig
local unsafePaths    -- lowercased paths installx.FilePathSecure refuses
local stopErrors     -- executable path -> Win32 error
local hostSeedAttributes
local startedState   -- the state a service is in after "service start": a string, or one per second
local sleptMs, startedAtMs = 0, 0

local function lower(path) return path:lower() end

local function addFile(path) files[lower(path)] = path end

local function dirOf(path) return path:match("^(.*)\\[^\\]+$") end

local function exists(path)
    local key = lower(path)
    if files[key] then return true end
    for file in pairs(files) do
        if file:sub(1, #key + 1) == key .. "\\" then return true end
    end
    return false
end

local function setReg(path, name, value)
    registry[lower(path)] = registry[lower(path)] or {}
    registry[lower(path)][name:lower()] = value
end

local function getReg(path, name)
    local values = registry[lower(path)]
    if values == nil then return nil end
    if name == "" then return true end
    return values[name:lower()]
end

local function service(name, state, exe)
    setReg("SYSTEM\\CurrentControlSet\\Services\\" .. name, "ImagePath", "\"" .. exe .. "\" daemon " .. name)
    serviceStates[name] = state
end

HRootKey = {HKEY_CLASSES_ROOT = 0, HKEY_LOCAL_MACHINE = 2}
CSIDL = {COMMON_DESKTOPDIRECTORY = 25, COMMON_STARTMENU = 22}
RunBatchFile = function(path) table.insert(commands, "bat " .. path) return true end
ErrorHint = function(message) table.insert(errors, message) end
installx = {
    PackageInfo = function(res)
        if missing[res] or SIZES[res] == nil then return nil end
        return {size = SIZES[res] * MB, entries = 10}
    end,
    FilePathExists = exists,
    RegGetValue = function(root, path, name) return getReg(path, name) end,
    RegGetDefaultValue = function() return nil end,
    RegSetValue = function(root, path, name, value)
        assert(type(value) == "string", "only strings are written: " .. name)
        table.insert(commands, "reg " .. path .. "|" .. name .. "=" .. value)
        setReg(path, name, value)
        return true
    end,
    RegDeleteValue = function(root, path, name)
        table.insert(commands, "regdel " .. path .. "|" .. name)
        if registry[lower(path)] then registry[lower(path)][name:lower()] = nil end
        return true
    end,
    RegDeleteKey = function(root, path, key)
        table.insert(commands, "regdelkey " .. path .. "\\" .. key)
        local prefix = lower(path .. "\\" .. key)
        for existing in pairs(registry) do
            if existing == prefix or existing:sub(1, #prefix + 1) == prefix .. "\\" then registry[existing] = nil end
        end
        return true
    end,
    LogPrint = function() end,
    SysACP = function() return 936 end,
    SysGetArg = function(name) return args[name] end,
    SysPathAdd = function(path) table.insert(commands, "path " .. path) return true end,
    SetupFailed = function(reason) failed = reason return true end,
    ServiceState = function(name)
        local state = serviceStates[name]
        if type(state) == "table" then
            return state[math.min(#state, (sleptMs - startedAtMs) // 1000 + 1)]
        end
        return state
    end,
    Sleep = function(ms) sleptMs = sleptMs + ms end,
    RunAsAdmin = function() return true end,
    DiskFreeSpace = function() return freeBytes end,
    DuiVisible = function(name, visible)
        if visible == nil then return ui.visible[name] == true end
        ui.visible[name] = visible
        return true
    end,
    DuiText = function(name, text) ui.text[name] = text return true end,
    DuiOptionSelect = function(name, selected, notify)
        if selected == nil then return ui.selected[name] == true end
        assert(notify == false, "Install.lua must not re-enter OnSelChanged: " .. name)
        ui.selected[name] = selected
        return true
    end,
    DuiEnable = function(name, enabled) ui.enabled[name] = enabled return true end,
    DuiAttribute = function() return true end,
    DuiTextColor = function() return true end,
    DuiTabSelect = function(name, index)
        if index == nil then return ui.tab end
        ui.tab = index
        return true
    end,
    DuiSetBkImage = function() return true end,
    DuiWindowPos = function() return true end,
    DuiProgress = function(name, percent) ui.percent = percent return true end,
    DuiMessage = function() return true end,
    ProcessExecute = function(command)
        table.insert(commands, "exec " .. command)
        local verb, name = command:match("\" service (%a+) ([%w%._%-]+)$")
        if verb == "start" then serviceStates[name], startedAtMs = startedState, sleptMs end
        if verb == "stop" then serviceStates[name] = "stopped" end
        if not failServiceConfig then
            local exe, svc = command:match('^"([^"]+)"%s+service%s+install%s+([%w%._%-]+)$')
            if exe and svc then
                setReg("SYSTEM\\CurrentControlSet\\Services\\" .. svc, "ImagePath", '"' .. exe .. '" daemon ' .. svc)
            else
                local scSvc, scBin = command:match('^sc%.exe%s+config%s+([%w%._%-]+)%s+binPath=%s+"(.+)"$')
                if scSvc and scBin then
                    scBin = scBin:gsub('\\"', '"')
                    setReg("SYSTEM\\CurrentControlSet\\Services\\" .. scSvc, "ImagePath", scBin)
                end
            end
        end
        return 0
    end,
    ProcessStopAtPath = function(path)
        table.insert(commands, "stop " .. path)
        local code = stopErrors[path]
        return code == nil, code or 0
    end,
    FilePathMkdir = function(path)
        -- Only the Start menu folder: the install path is created by FilePathSecure.
        assert(path == MENU_DIR, "unexpected mkdir " .. path)
        table.insert(commands, "mkdir " .. path)
        return true
    end,
    FilePathSecure = function(path, usersCanRead, private)
        table.insert(commands, "secure " .. path .. " users=" .. tostring(usersCanRead)
                     .. (private and " private=" .. table.concat(private, ",") or ""))
        if unsafePaths[lower(path)] then return false, path .. "\\junction", 4395 end
        return true
    end,
    FilePathChoose = function() return nil end,
    FilePathUnzip = function(resourceIDs, directory)
        assert(directory == INSTALL, directory)
        table.insert(commands, "unzip " .. directory)
        unzipped = resourceIDs
        return true
    end,
    FilePathCopy = function(source, destination, failIfExists)
        if not files[lower(source)] then return false, 2 end
        if failIfExists and files[lower(destination)] then return false, 80 end
        table.insert(commands, "copy " .. source .. " -> " .. destination)
        addFile(destination)
        return true, 0
    end,
    FilePathMove = function(source, destination)
        if not exists(source) then return false, 2 end
        table.insert(commands, "move " .. source .. " -> " .. destination)
        local srcKey = lower(source)
        local moved = {}
        for k, orig in pairs(files) do
            if k == srcKey then
                moved[k] = destination
            elseif k:sub(1, #srcKey + 1) == srcKey .. "\\" then
                moved[k] = destination .. orig:sub(#source + 1)
            end
        end
        for k, newPath in pairs(moved) do
            files[k] = nil
            addFile(newPath)
        end
        return true, 0
    end,
    HostVMInfoAttribute = function(path, name)
        assert(path == HOST .. "\\keelhost.default.xml", path)
        return hostSeedAttributes[name]
    end,
    FilePathDelete = function(path)
        table.insert(commands, "delete " .. path)
        local key = lower(path)
        for file in pairs(files) do
            if file == key or file:sub(1, #key + 1) == key .. "\\" then files[file] = nil end
        end
        return true
    end,
    FilePathListFiles = function(directory)
        local list = {}
        for _, path in pairs(files) do
            if lower(dirOf(path) or "") == lower(directory) then table.insert(list, path:match("[^\\]+$")) end
        end
        return list
    end,
    FilePathGetSpecialLocation = function(csidl)
        if csidl == CSIDL.COMMON_DESKTOPDIRECTORY then return DESKTOP end
        if csidl == CSIDL.COMMON_STARTMENU then return START_MENU end
        if csidl == 0x0025 then return SYSTEM end
        error("unexpected CSIDL " .. tostring(csidl))
    end,
    FilePathListDirs = function() return {} end,
    FilePathCreateShortCut = function(path, target, workdir, description)
        assert(target:sub(1, #INSTALL + 1) == INSTALL .. "\\" and dirOf(target) == workdir,
               "shortcut points at this installation: " .. target)
        table.insert(commands, "shortcut " .. path .. " -> " .. target .. " (" .. description .. ")")
        addFile(path)
        return true
    end,
    HostVMSubvmNames = function(path)
        local names = subvms[lower(path)]
        if names == false then return nil end
        return names or {}
    end,
}

-- options.installed: items whose marker exists under INSTALL; options.recorded: items this setup
-- recorded for options.recordedPath (default INSTALL); options.services: name -> {state, exe};
-- options.sharedRoot: Software\TaijiControl\InstallPath (default ROOT, false for none).
local function reset(options)
    options = options or {}
    files, registry, args, commands = {}, {}, options.args or {}, {}
    hostSeedAttributes = options.hostSeedAttributes or {projects_dir = "../Data", vmport = "7840"}
    unzipped, failed, errors, serviceStates, subvms, missing = nil, nil, {}, {}, {}, {}
    failServiceConfig = options.failServiceConfig == true
    unsafePaths, startedState = {}, options.startedState or "running"
    stopErrors = options.stopErrors or {}
    for _, path in ipairs(options.unsafe or {}) do unsafePaths[lower(path)] = true end
    ui = {visible = {}, text = {}, selected = {}, enabled = {}, tab = 0}
    freeBytes = 100 * 1024 * MB
    for _, key in ipairs(options.installed or {}) do addFile(INSTALL .. "\\" .. MARKERS[key]) end
    for _, res in ipairs(options.missing or {}) do missing[res] = true end
    if options.sharedRoot ~= false then setReg(SHARED_KEY, "InstallPath", options.sharedRoot or ROOT) end
    if options.recorded then
        setReg(PRODUCT_KEY, "InstallPath", options.recordedPath or INSTALL)
        for _, key in ipairs(options.recorded) do setReg(COMPONENTS_KEY, key, "3.0.0.0") end
    end
    if options.existingShortcut then
        addFile(DECK_SHORTCUT)
        if options.existingShortcut == "owned" then
            setReg(PRODUCT_KEY, "DesktopShortcut", DECK_SHORTCUT)
        end
    end
    if options.serviceName then setReg(PRODUCT_KEY, "ServiceName", options.serviceName) end
    for name, spec in pairs(options.services or {}) do service(name, spec[1], spec[2]) end
    if options.vcRuntime then
        setReg(VC_KEY, "Installed", 1)
        local major, minor, build = options.vcRuntime:match("(%d+)%.(%d+)%.(%d+)")
        setReg(VC_KEY, "Major", tonumber(major))
        setReg(VC_KEY, "Minor", tonumber(minor))
        setReg(VC_KEY, "Bld", tonumber(build))
    end
end

local function install(options)
    reset(options)
    assert(loadfile("projects/FrontAPCSetup/Install/Install.lua"))()
    OnInitialize()
end

local count = 0
local function check(condition, label)
    count = count + 1
    assert(condition, "case " .. count .. ": " .. label)
end

local function selection()
    local list = {}
    for _, key in ipairs(ALL) do
        if ComponentSelected(key) then table.insert(list, key) end
    end
    return table.concat(list, ",")
end

-- Index of the first command containing text, or nil.
local function commandAt(text)
    for i, command in ipairs(commands) do
        if command:find(text, 1, true) then return i end
    end
end

local SERVICE_COMMAND = "KeelHost.exe\" service"

-- Extracts what StartSetup chose and runs PostSetup as the framework does after extraction: the
-- archives' files appear under INSTALL.
local function runSetup()
    commands = {}
    StartSetup()
    if unzipped == nil then return false end
    for _, res in ipairs(unzipped) do
        addFile(INSTALL .. "\\" .. MARKERS[ITEM_OF_RES[res]])
        if res == 162 then addFile(INSTALL .. "\\Deck\\KeelDeck.exe") end
        if res == 163 then addFile(INSTALL .. "\\Modeler\\FrontSensor.exe") end
        if res == 160 then
            addFile(HOST .. "\\KeelHost.exe")
            addFile(HOST .. "\\keelhost.default.xml")
            addFile(HOST .. "\\keelhost.d\\020-frontsensor.xml.template")
            subvms[lower(HOST .. "\\keelhost.d\\020-frontsensor.xml.template")] = {"fs01"}
        end
    end
    return PostSetup()
end


----------------------------------------------------------------------------------------------------
-- Selection, path and service name

install()
check(selection() == table.concat(ALL, ","), "first install selects all components: " .. selection())
check(ui.text["pathedit"] == INSTALL, "default install path C:\\FrontAPC: " .. tostring(ui.text["pathedit"]))
check(ui.enabled["item_Common_Runtime"] == false and ui.selected["item_Common_Runtime"] == true, "runtime locked")
OnSelChanged("item_FrontAPC_Server", false)
check(not ComponentSelected("FrontAPC.Python"), "turning off the server deselects its Python runtime")
OnSelChanged("item_FrontAPC_Python", true)
check(ComponentSelected("FrontAPC.Server"), "selecting Python adds the server")

-- The other vendor's root (Software\TaijiControl\InstallPath) does not move FrontAPC's default.
install({sharedRoot = "D:\\TaijiControl"})
check(ui.text["pathedit"] == INSTALL, "shared root of another vendor ignored")
install({recorded = {"Common.Runtime"}, recordedPath = "E:\\FrontAPC root"})
check(ui.text["pathedit"] == "E:\\FrontAPC root", "recorded FrontAPC path wins over the default")
install({args = {components = "FrontAPC.Modeler", s = true}})
check(selection() == "Common.Runtime,FrontAPC.Modeler", "modeler alone: " .. selection())
check(runSetup() == true and commandAt(SERVICE_COMMAND) == nil, "modeler-only installation does not touch the service")

-- A service of that name that runs another installation's KeelHost is refused, not taken over.
install({args = {s = true}, services = {FrontAPC = {"running", "D:\\Other\\Host\\KeelHost.exe"}}})
check(runSetup() == false and unzipped == nil and failed ~= nil, "foreign FrontAPC service refused")

----------------------------------------------------------------------------------------------------
-- Full install: service, fragment, OEM names, shortcuts, registry

install({args = {s = true}})
check(runSetup() == true, "full silent install: " .. tostring(failed) .. " " .. table.concat(errors, ";"))
check(exists(HOST .. "\\keelhost.xml") and exists(HOST .. "\\keelhost.d\\020-frontsensor.xml"),
      "keelhost.xml seeded and the fs01 fragment created")
local installAt, startAt = commandAt("service install FrontAPC"), commandAt("service start FrontAPC")
local displayAt = commandAt('"' .. SYSTEM .. '\\sc.exe" config "FrontAPC" DisplayName= "FrontAPC Server"')
local describeAt = commandAt('"' .. SYSTEM .. '\\sc.exe" description "FrontAPC" "FrontAPC soft-sensor online server')
check(installAt and displayAt and describeAt and startAt and installAt < displayAt and describeAt < startAt,
      "service installed, given FrontAPC's display name and description (System32 sc.exe), then started")
check(getReg(PRODUCT_KEY, "InstallPath") == INSTALL and getReg(PRODUCT_KEY, "ServiceName") == "FrontAPC",
      "FrontAPC's own vendor key HKLM\\Software\\FrontAPC")
check(commandAt("reg Software\\TaijiControl") == nil and getReg(SHARED_KEY, "InstallPath") == ROOT,
      "nothing written under another vendor's key")
check(getReg(UNINSTALL_KEY, "Publisher") == "FrontAPC" and getReg(UNINSTALL_KEY, "DisplayName") == "FrontAPC",
      "uninstall entry: FrontAPC as publisher and name")
check(getReg(UNINSTALL_KEY, "UninstallString") == "\"" .. INSTALL .. "\\Uninstall\\UnInstall.exe\"", "uninstall entry quoted")
for _, key in ipairs(ALL) do
    check(getReg(COMPONENTS_KEY, key) ~= nil, "component recorded: " .. key)
end
check(commandAt("mkdir " .. MENU_DIR) and getReg(PRODUCT_KEY, "StartMenuDir") == MENU_DIR, "Start menu folder Programs\\FrontAPC")
for value, path in pairs({DesktopShortcut = DECK_SHORTCUT, DesktopModelerShortcut = MODELER_SHORTCUT,
                          StartMenuDeckShortcut = MENU_DECK, StartMenuModelerShortcut = MENU_MODELER,
                          StartMenuUninstallShortcut = MENU_UNINSTALL}) do
    check(exists(path) and getReg(PRODUCT_KEY, value) == path, "shortcut created and recorded: " .. value)
end
check(commandAt("shortcut " .. DECK_SHORTCUT .. " -> " .. INSTALL .. "\\Deck\\KeelDeck.exe (FrontAPC)"),
      "the KeelDeck shortcut is FrontAPC's")

-- A second FrontAPC service (/service=) shows its name in the display name.
install({args = {s = true, service = "FrontAPC2"}})
check(runSetup() == true and commandAt('config "FrontAPC2" DisplayName= "FrontAPC Server (FrontAPC2)"'),
      "display name of a second service")

-- A shortcut that is not FrontAPC's is left alone and not recorded.
install({args = {components = "FrontAPC.KeelDeck", s = true}, existingShortcut = "foreign"})
check(runSetup() == true and commandAt("shortcut " .. DECK_SHORTCUT) == nil and getReg(PRODUCT_KEY, "DesktopShortcut") == nil,
      "foreign desktop shortcut kept")

-- An existing fs01 declaration elsewhere: no second fragment.
install({args = {s = true}})
addFile(HOST .. "\\keelhost.d\\030-site.xml")
subvms[lower(HOST .. "\\keelhost.d\\030-site.xml")] = {"fs01"}
check(runSetup() == true and not exists(HOST .. "\\keelhost.d\\020-frontsensor.xml"), "fs01 declared by the site: no fragment")

----------------------------------------------------------------------------------------------------
-- Uninstall

local function uninstall(options)
    reset(options)
    addFile(HOST .. "\\KeelHost.exe")
    addFile(HOST .. "\\keelhost.xml")
    addFile(HOST .. "\\keelhost.d\\020-frontsensor.xml")
    addFile(INSTALL .. "\\Redist\\vc_redist.x64.exe")
    addFile(INSTALL .. "\\Data\\fs01\\_config.zssm")
    for value, path in pairs(options.shortcuts or {}) do
        addFile(path)
        setReg(PRODUCT_KEY, value, path)
    end
    if options.shortcuts then setReg(PRODUCT_KEY, "StartMenuDir", MENU_DIR) end
    setReg(ENV_KEY, "Path", "C:\\Windows;" .. INSTALL .. "\\Tools\\;C:\\Tools")
    assert(loadfile("projects/FrontAPCSetup/UnInstall/res/UnInstall.lua"))()
    OnInitialize()
    commands = {}
    PreSetup()
end

local OWN_SHORTCUTS = {DesktopShortcut = DECK_SHORTCUT, DesktopModelerShortcut = MODELER_SHORTCUT,
                       StartMenuDeckShortcut = MENU_DECK, StartMenuModelerShortcut = MENU_MODELER,
                       StartMenuUninstallShortcut = MENU_UNINSTALL}
uninstall({installed = ALL, recorded = ALL, services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"},
           HostVM = {"running", ROOT .. "\\KeelHost\\KeelHost.exe"}}, shortcuts = OWN_SHORTCUTS})
local stopAt, removeAt = commandAt("service stop FrontAPC"), commandAt("service remove FrontAPC")
check(stopAt and removeAt and stopAt < removeAt, "own service stopped and removed")
check(commandAt("HostVM") == nil, "the HostVM service of another product untouched")
for _, dir in ipairs({"Host", "Deck", "Modeler", "Tools", "Redist"}) do
    check(not exists(INSTALL .. "\\" .. dir), "removed " .. dir)
end
check(exists(INSTALL .. "\\Data\\fs01\\_config.zssm"), "instance data kept")
for value, path in pairs(OWN_SHORTCUTS) do
    check(not exists(path), "own shortcut removed: " .. value)
end
check(commandAt("delete " .. MENU_DIR), "empty Start menu folder removed")
check(registry[PRODUCT_KEY] == nil and registry[COMPONENTS_KEY] == nil and registry[UNINSTALL_KEY] == nil,
      "FrontAPC's registry entries removed")
check(commandAt("regdelkey Software\\FrontAPC") and commandAt("regdelkey Software\\TaijiControl") == nil
      and getReg(SHARED_KEY, "InstallPath") == ROOT, "another vendor's key untouched")
check(getReg(ENV_KEY, "Path") == "C:\\Windows;C:\\Tools", "PATH entry removed: " .. tostring(getReg(ENV_KEY, "Path")))
-- A shortcut path recorded outside the public desktop and Start menu is not deleted.
uninstall({installed = ALL, recorded = ALL, shortcuts = {DesktopShortcut = "D:\\Elsewhere\\FrontAPC.lnk"}})
check(exists("D:\\Elsewhere\\FrontAPC.lnk"), "recorded shortcut outside the shortcut folders kept")
-- A service of that name that runs another installation's KeelHost is not touched.
uninstall({installed = ALL, recorded = ALL, services = {FrontAPC = {"running", "D:\\Other\\Host\\KeelHost.exe"}}})
check(commandAt(SERVICE_COMMAND) == nil and not exists(HOST), "other installation's service untouched")

print("FrontAPCSetup: " .. count .. " cases passed")
