-- Run from the repository root: lua tests/test_taijimpc6_security.lua
-- TaijiMPC6 runs its components as SYSTEM (TaijiHost6/HostVM and the other services), elevated (the
-- uninstaller) or for every user (the client), from directories below C:\, where every user may
-- create files. StartSetup secures (installx.FilePathSecure) the directories of every component
-- of ours that is selected, before it stops or extracts anything; keelhost.d\ (or legacy hostvm.d\)
-- without any access for Users; never the root or the third-party components, whose hardening by
-- earlier versions it undoes; and
-- TaijiHost6's projects directories from keelhost.xml (or legacy HostVM\hostvm.xml on migration), or
-- in PostSetup once a fresh install has created keelhost.xml. A refused path stops the
-- installation. /path= chooses the install root.
local ROOT = "C:\\Test path\\中文"
local MB = 1024 * 1024
local SIZES = {[150] = 27, [151] = 68, [152] = 925, [160] = 73, [161] = 84,
               [170] = 235, [171] = 1, [181] = 31, [190] = 18}
local MARKERS = {
    ["Common.Runtime"] = "Common\\vcredist", ["Common.Ident"] = "Common\\Ident32",
    ["Common.WinPy313"] = "WinPy313", ["TaijiMPC.KeelHost"] = "TaijiHost6",
    ["TaijiMPC.TaijiMPC6"] = "TaiJiMPC6", ["DataService.Svr"] = "TaiJiDataSvc",
    ["DataService.Client"] = "TaiJiDataClient", ["TaijiSim.PYSim"] = "TaiJiPYSim",
    ["Tool.RUS"] = "Tools",
}
local SYSTEM = "C:\\Windows\\System32"
local DEFAULT_INFO = {projects_dir = "../TaiJiMPC_Projects", metadb_path = "../TaiJiMPC_Projects/subvm.db"}

local root, installed, missing, args, files, registry, commands, logs, errors, failed, unzipped, unzipDir
local rootExists, unsafe, hostInfo, chosenPath
local createWorks, restoreFails, rootHardened, dataShell = true, false, false, false
-- The state of each service this setup started or stopped (nil: never; read as no such service).
-- PostSetup confirms a host service it switched to TaijiHost.exe runs before the legacy files go.
local serviceStates = {}

local function lower(path) return path:lower() end
local function startsWith(text, prefix) return text:sub(1, #prefix):lower() == prefix:lower() end

local function exists(path)
    local key = lower(path)
    if files[key] ~= nil then return files[key] == true end
    if path:match("^%a:$") then return true end  -- a drive
    -- An installed item has everything below its marker directory, but no dot file (keelhost.d's
    -- .keelhost-fragments.pending marker) and no forbidden legacy files inside TaijiHost6\.
    if path:match("\\%.[^\\]*$") then return false end
    local leaf = path:match("([^\\]+)$")
    if leaf and ({["hostvm.exe"] = true, ["hostctrl.exe"] = true, ["hostvm.xml"] = true,
                  ["hostvm.default.xml"] = true, ["hostvm.d"] = true, ["install_python_env.bat"] = true})[leaf:lower()] then
        if startsWith(path, root .. "\\TaijiHost6\\") then return false end
    end
    if key == lower(root .. "\\WinPy313\\python\\Lib\\site-packages\\pyhostvm") then return false end
    for item, marker in pairs(MARKERS) do
        local base = root .. "\\" .. marker
        if installed[item] and (key == lower(base) or startsWith(path, base .. "\\")) then return true end
    end
    if key == lower(root) then
        if rootExists or next(installed) ~= nil then return true end
        for name, present in pairs(files) do
            if present and startsWith(name, root .. "\\") then return true end
        end
    end
    return false
end

HRootKey = {HKEY_LOCAL_MACHINE = 2}
CSIDL = {COMMON_DESKTOPDIRECTORY = 25, COMMON_STARTMENU = 22}
dofile("libsrc/InstallXpress/install_base.lua")
RunDataCollectorBatch = function(root)
    local key = lower("SYSTEM\\CurrentControlSet\\Services\\TaiJiDataCollector")
    registry[key] = {imagepath = root .. "\\TaiJiDataClient\\bin\\nssm.exe"}
    registry[key .. "\\parameters"] = {application = root .. "\\TaiJiDataClient\\DataCollector.exe"}
    serviceStates.taijidatacollector = "running"
    return RunBatchFile(root .. "\\TaiJiDataClient\\install_TaijiDataCollector.bat")
end
RunBatchFile = function(path) table.insert(commands, "bat " .. path) return true end
ErrorHint = function(message) table.insert(errors, message) end
installx = {
    PackageInfo = function(res)
        if missing[res] or SIZES[res] == nil then return nil end
        return {size = SIZES[res] * MB, entries = 10}
    end,
    FilePathExists = exists,
    -- Recorded as "secure <path>{<private subdirs>}", " private" when Users get no access at all.
    -- Recorded as "restore <path>[<subdirs>]".
    FilePathRestoreInheritance = function(path, subdirs)
        table.insert(commands, "restore " .. path .. "[" .. table.concat(subdirs or {}, ";") .. "]")
        if restoreFails then return 0, path, 5 end
        return 1, nil, 0
    end,
    -- Recorded as "open <path>", " file" for a file.
    FilePathAllowUsersModify = function(path, directory)
        table.insert(commands, "open " .. path .. (directory and "" or " file"))
        if unsafe[lower(path)] then return false, path, 4390 end
        files[lower(path)] = true
        return true
    end,
    FilePathSecure = function(path, usersCanRead, privateSubdirs)
        assert(type(usersCanRead) == "boolean", "usersCanRead for " .. path)
        assert(privateSubdirs == nil or type(privateSubdirs) == "table", "privateSubdirs for " .. path)
        local names = (privateSubdirs and #privateSubdirs > 0) and ("{" .. table.concat(privateSubdirs, ";") .. "}") or ""
        table.insert(commands, "secure " .. path .. names .. (usersCanRead and "" or " private"))
        if unsafe[lower(path)] then return false, path .. "\\junction", 4395 end
        files[lower(path)] = true
        return true
    end,
    HostVMInfoAttribute = function(path, name)
        assert(path == root .. "\\TaijiHost6\\keelhost.xml"
               or path == root .. "\\HostVM\\keelhost.xml"
               or path == root .. "\\HostVM\\hostvm.xml", path)
        if not exists(path) or hostInfo == nil then return nil end
        local value = hostInfo[name]
        if value == nil then return false end
        return value
    end,
    RegGetValue = function(_, path, name)
        local values = registry[lower(path)]
        if values == nil then return nil end
        if name == "" then return true end
        return values[lower(name)]
    end,
    RegQueryValue = function(_, path, name)
        local key = registry[lower(path)]
        if not key then return nil, 2, "key" end
        if not key[lower(name)] then return nil, 2, "value" end
        return key[lower(name)], "sz"
    end,
    RegSetValue = function(_, path, name, value)
        registry[lower(path)] = registry[lower(path)] or {}
        registry[lower(path)][lower(name)] = value
        return true
    end,
    RegDeleteValue = function() return true end,
    RegGetDefaultValue = function() return nil end,
    LogPrint = function(...) table.insert(logs, table.concat({...})) end,
    SysACP = function() return 936 end,
    SysGetArg = function(name) return args[name] end,
    SetupFailed = function(reason) failed = reason return true end,
    ServiceState = function(name) return serviceStates[lower(name)] end,
    RunAsAdmin = function() return true end,
    DiskFreeSpace = function() return 100 * 1024 * MB end,
    DuiVisible = function(_, visible) if visible == nil then return false end return true end,
    DuiText = function() return true end,
    DuiOptionSelect = function(_, selected, notify)
        if selected == nil then return false end
        assert(notify == false)
        return true
    end,
    DuiEnable = function() return true end,
    DuiAttribute = function() return true end,
    DuiTextColor = function() return true end,
    DuiTabSelect = function(_, index) if index == nil then return 0 end return true end,
    DuiSetBkImage = function() return true end,
    DuiWindowPos = function() return true end,
    DuiProgress = function() return true end,
    DuiMessage = function() return true end,
    ProcessExecute = function(command)
        table.insert(commands, "exec " .. command)
        local deleted = command:match("^sc%.exe delete (%S+)$")
        if deleted then registry["system\\currentcontrolset\\services\\" .. lower(deleted)] = nil end
        local action, name = command:match('service%s+(st%a+)%s+(%S+)$')
        if not action then action, name = command:match('^net%.exe%s+(st%a+)%s+(%S+)') end
        if action == "start" then serviceStates[lower(name)] = "running" end
        if action == "stop" then serviceStates[lower(name)] = "stopped" end
        local exe, svc = command:match('^"([^"]+)"%s+service%s+install%s+(%S+)')
        if exe and svc then
            registry["system\\currentcontrolset\\services\\" .. lower(svc)] = {
                imagepath = '"' .. exe .. '" daemon ' .. svc,
            }
        end
        return true
    end,
    -- ChangeServiceConfigW: the command line is stored as given.
    ServiceSetBinaryPath = function(name, binPath)
        table.insert(commands, "setbinpath " .. name .. " " .. binPath)
        local values = registry["system\\currentcontrolset\\services\\" .. lower(name)]
        if values == nil then return false, 1060 end
        values.imagepath = binPath
        return true
    end,
    ProcessKill = function(name) table.insert(commands, "kill " .. name) return true end,
    ProcessStopAtPath = function(path) table.insert(commands, "stoppath " .. path) return true, 0 end,
    FilePathMkdir = function() return true end,
    FilePathIsHardened = function(path) return path == root and rootHardened end,
    FilePathCreateInheriting = function(path)
        table.insert(commands, "create " .. path)
        if not createWorks then return false, path, 5 end
        if unsafe[lower(path)] then return false, path, 1307 end
        files[lower(path)] = true
        return true
    end,
    FilePathChoose = function() return chosenPath end,
    FilePathUnzip = function(resourceIDs, directory)
        table.insert(commands, "unzip " .. directory)
        unzipped, unzipDir = resourceIDs, directory
        return true
    end,
    FilePathCopy = function(_, destination) files[lower(destination)] = true return true, 0 end,
    FilePathMove = function(src, dst) files[lower(src)] = false files[lower(dst)] = true return true, 0 end,
    FilePathDelete = function(path) files[lower(path)] = false return true end,
    FileReadText = function() return nil, 2 end,
    FileWriteText = function() return true, 0 end,
    HostVMPyVmPaths = function() return {} end,
    FilePathListDirs = function(dir)
        if lower(dir) == lower(root .. "\\TaiJiDataSvc") and not dataShell then return {"bin", "data"} end
        return {}
    end,
    FilePathListFiles = function(dir)
        if lower(dir) == lower(root .. "\\TaijiHost6\\keelhost.d") then return {"100-tjsysid.xml"} end
        return {}
    end,
    FilePathGetSpecialLocation = function(id)
        if id == 0x25 then return SYSTEM end
        return "C:\\Users\\Public\\Desktop"
    end,
    FilePathCreateShortCut = function() return true end,
    FilePathCreateDirectory = function() return true end,
    HostVMSubvmNames = function() return {} end,
}

-- installed: items installed under the root; rootExists: the root is there (as it is once anything
-- is installed); keelhostXml: TaijiHost6\keelhost.xml exists (default: when TaijiHost6 is installed);
-- legacyHostVM: pre-migration HostVM\ directory + HostVM\hostvm.xml + HostVM service;
-- info: its hostvm_info attributes (nil: unreadable); unsafe: paths FilePathSecure refuses.
local function scenario(options)
    options = options or {}
    root = ROOT
    installed, missing, args, files, registry = {}, {}, options.args or {}, {}, {}
    commands, logs, errors, failed, unzipped, unzipDir = {}, {}, {}, nil, nil, nil
    serviceStates = {}
    rootExists = options.rootExists ~= false
    unsafe = {}
    hostInfo = DEFAULT_INFO
    if options.info ~= nil then hostInfo = options.info end
    if options.unreadable then hostInfo = nil end
    for _, key in ipairs(options.installed or {}) do installed[key] = true end
    for _, res in ipairs(options.missing or {}) do missing[res] = true end
    for _, path in ipairs(options.unsafe or {}) do unsafe[lower(path)] = true end
    if options.root then root = options.root else registry["software\\taijicontrol"] = {installpath = ROOT} end
    registry["software\\wow6432node\\microsoft\\visualstudio\\14.0\\vc\\runtimes\\x86"] = {installed = 1, major = 14, minor = 999, bld = 0}
    -- A VC++ runtime newer than any bundled one: vc_redist is left alone (tests/test_vc_runtime.lua).
    registry["software\\microsoft\\visualstudio\\14.0\\vc\\runtimes\\x64"] = {installed = 1, major = 14, minor = 999, bld = 0}
    files[lower(SYSTEM .. "\\icu.dll")] = true
    local keelhostXml = options.keelhostXml
    if keelhostXml == nil then keelhostXml = installed["TaijiMPC.KeelHost"] == true end
    if keelhostXml then files[lower(root .. "\\TaijiHost6\\keelhost.xml")] = true end
    if options.legacyHostVM then
        files[lower(root .. "\\HostVM")] = true
        files[lower(root .. "\\HostVM\\HostVM.exe")] = true
        files[lower(root .. "\\HostVM\\hostvm.xml")] = true
        files[lower(root .. "\\HostVM\\hostvm.d")] = true
        registry["system\\currentcontrolset\\services\\hostvm"] = {
            imagepath = "\"" .. root .. "\\HostVM\\HostVM.exe\" daemon HostVM",
        }
    end
    assert(loadfile("projects/TaijiMPC6/Install/Install.lua"))()
    OnInitialize()
end

local count = 0
local function check(condition, label)
    count = count + 1
    assert(condition, "case " .. count .. ": " .. label)
end

-- The secured paths in order, relative to the root ("." for the root itself), " private" marking
-- those without access for Users.
local function secured()
    local list = {}
    for _, command in ipairs(commands) do
        local path = command:match("^secure (.*)$")
        if path then
            if path == root then
                path = "."
            elseif startsWith(path, root .. "\\") then
                path = path:sub(#root + 2)
            end
            table.insert(list, path)
        end
    end
    return table.concat(list, ",")
end

local function count_of(text)
    local n = 0
    for _, command in ipairs(commands) do
        if command == text then n = n + 1 end
    end
    return n
end

local function indexOf(pattern)
    for i, command in ipairs(commands) do
        if command:find(pattern, 1, true) then return i end
    end
    return nil
end

-- Every secure comes before anything is stopped, run or extracted.
local function securedFirst()
    local lastSecure, firstOther = 0, nil
    for i, command in ipairs(commands) do
        if command:match("^secure ") or command:match("^restore ") or command:match("^open ") then
            lastSecure = i
        elseif command == "create " .. root then
            assert(lastSecure == 0, "root created first")
        elseif command:match("^create ") then
            lastSecure = i
        elseif firstOther == nil then
            firstOther = i
        end
    end
    return firstOther == nil or lastSecure < firstOther
end

-- keelhost.d\ is a private subdirectory of its component's call, so Users
-- can read them at no point; one that is not there yet is created by a call of its own, without
-- access for Users, before the archive fills it.
local ALL_DIRS = "Common,Uninstall,WinPy313,TaijiHost6{keelhost.d},TaijiHost6\\keelhost.d private,TaijiMPC6,Tools,"
    .. "TaiJiDataSvc\\data private"

-- A fresh install creates the root with the permissions Windows gives it, then secures the
-- directories of our own components (Common\ once, though two items fill it); all before anything
-- else happens. Of the third-party ones only TaiJiDataSvc\\data is, without access for Users.
scenario({rootExists = false})
StartSetup()
check(secured() == ALL_DIRS, "fresh: " .. secured())
check(securedFirst(), "secured before anything is stopped or extracted")
check(unzipped ~= nil and unzipDir == ROOT, "extracted into the root")
-- TaiJiMPC_Projects, keelhost.xml's default, is opened to Users before the service first creates it,
-- and never secured (the owner accepted that TaijiHost6 loads what they put there).
local OPENED = "open " .. ROOT .. "\\TaiJiMPC_Projects"
check(count_of(OPENED) == 1, "projects opened")
check(PostSetup() == true, "post setup")
check(secured():find("Projects", 1, true) == nil and count_of(OPENED) == 1, "projects not secured: " .. secured())
-- A site's own projects directory still is, once keelhost.xml names it, before the service starts.
scenario({rootExists = false, info = {projects_dir = "../MyProjects", metadb_path = "../TaiJiMPC_Projects/db/subvm.db"}})
StartSetup()
check(secured():find("Projects", 1, true) == nil, "no projects directory before keelhost.xml")
check(PostSetup() == true and count_of("secure " .. ROOT .. "\\MyProjects") == 1
      and secured():find("TaiJiMPC_Projects", 1, true) == nil, "own projects secured once: " .. secured())
check(indexOf("secure " .. ROOT .. "\\MyProjects") < indexOf("service install TaijiHost6"), "projects secured before the service is installed")

-- An existing root is left as it is: other products live there (KeelBase keeps Users out of its
-- Data\, which securing the root would reset).
scenario()
StartSetup()
check(secured() == ALL_DIRS, "existing root not secured: " .. secured())

-- The config.ini of an installed TaiJiDataClient, selected or not, is opened to Users once the archive
-- is extracted: that file alone, and only when it is there. A refusal does not stop the setup.
local CONFIG = ROOT .. "\\TaiJiDataClient\\config.ini"
for _, case in ipairs({{"DataService.Client", true}, {"Tool.RUS", true}, {"Tool.RUS", false}, {"DataService.Client", true, true}}) do
    local components, present, refused = case[1], case[2], case[3]
    scenario({installed = {"Common.Runtime", "DataService.Client"}, args = {components = components}, unsafe = refused and {CONFIG} or nil})
    files[lower(CONFIG)] = present
    StartSetup()
    check(unzipped ~= nil and count_of("open " .. CONFIG .. " file") == 0, components .. ": not before the extraction")
    check(PostSetup() == true and count_of("open " .. CONFIG .. " file") == (present and 1 or 0), components .. ": config.ini opened")
    for _, command in ipairs(commands) do
        check(not (command:match("^open ") or command:match("^secure ")) or not command:find("TaiJiDataClient", 1, true)
              or command == "open " .. CONFIG .. " file", "nothing else opened: " .. command)
    end
    check((table.concat(logs, "\n"):find("WARNING: Users cannot write " .. CONFIG, 1, true) ~= nil) == (refused == true), "refusal logged")
end

-- Every run undoes earlier versions' hardening of the third-party directories, selected or not, and
-- of nothing else; a failure is logged and the installation goes on.
local RESTORED = "TaiJiDataSvc[],TaiJiDataClient[log;log\\datacollector;log\\dataviewer],TaiJiPYSim[]"
local function restored()
    local list = {}
    for _, command in ipairs(commands) do
        local path = command:match("^restore (.*)$")
        if path then table.insert(list, path:sub(#root + 2)) end
    end
    return table.concat(list, ",")
end
for _, options in ipairs({{}, {rootExists = false}, {installed = {"Common.Runtime", "DataService.Svr"}, args = {components = "Tool.RUS"}}}) do
    scenario(options)
    StartSetup()
    check(restored() == RESTORED and securedFirst() and unzipped ~= nil, "third-party directories restored: " .. restored())
end
restoreFails = true
scenario()
StartSetup()
check(unzipped ~= nil and failed == nil and table.concat(logs, "\n"):find("WARNING: cannot restore", 1, true) ~= nil, "failed restore logged")
restoreFails = false

-- A root an earlier version hardened is opened after our installed directories, selected or not, and
-- the data directory are secured, and before the third-party ones are restored.
rootHardened = true
scenario({installed = {"Common.Runtime", "Common.WinPy313", "DataService.Svr"}, args = {components = "Tool.RUS"}})
StartSetup()
local opened = indexOf("restore " .. ROOT .. "[]")
check(opened ~= nil and indexOf("secure " .. ROOT .. "\\WinPy313") < opened
      and indexOf("secure " .. ROOT .. "\\TaiJiDataSvc\\data private") < opened
      and opened < indexOf("restore " .. ROOT .. "\\TaiJiDataSvc[]") and securedFirst(), "hardened root opened: " .. secured())
rootHardened = false

-- The empty TaiJiDataSvc a failed setup left does not count as installed.
dataShell = true
scenario({installed = {"Common.Runtime", "DataService.Svr"}, args = {components = "DataService.Svr"}})
StartSetup()
local withData = false
for _, id in ipairs(unzipped or {}) do withData = withData or id == 170 end
check(withData and count_of("secure " .. ROOT .. "\\TaiJiDataSvc\\data private") == 1, "data service installed on retry")
dataShell = false

-- A third-party directory this run fills that is a link or another user's stops it before anything
-- is stopped or extracted; one it does not fill does not matter.
for name, component in pairs({TaiJiDataSvc = "DataService.Svr", TaiJiDataClient = "DataService.Client", TaiJiPYSim = "TaijiSim.PYSim"}) do
    scenario({args = {s = true, components = component}, unsafe = {ROOT .. "\\" .. name}})
    StartSetup()
    check(failed ~= nil and failed:find(name, 1, true) and failed:find("1307", 1, true) and unzipped == nil
          and indexOf("kill ") == nil and indexOf("exec ") == nil, name .. " refused: " .. tostring(failed))
    scenario({args = {components = "Tool.RUS"}, unsafe = {ROOT .. "\\" .. name}})
    StartSetup()
    check(unzipped ~= nil, name .. " not filled")
end

-- A drive as the install root is never secured itself.
scenario({root = "E:", args = {path = "E:\\", components = "Tool.RUS"}})
StartSetup()
check(secured() == "Common,Uninstall,Tools", "drive root: " .. secured())
check(unzipDir == "E:", "drive root extracts into E: " .. tostring(unzipDir))

-- An upgrade secures ONLY selected components: unselected installed components (such as a kept
-- TaiJiDataSvc with tens of thousands of PostgreSQL files, or unselected TaijiHost6/PYSim) are
-- skipped completely and never scanned or rewritten.
scenario({installed = {"Common.Runtime", "TaijiMPC.KeelHost", "DataService.Svr"}, args = {components = "Tool.RUS"},
          info = {projects_dir = "../MyProjects", metadb_path = "../MyProjects/subvm.db"}})
StartSetup()
check(secured() == "Common,Uninstall,Tools", "upgrade secures selected only: " .. secured())
check(securedFirst(), "upgrade secured first")
commands = {}
check(PostSetup() == true and secured() == "", "PostSetup secures nothing more: " .. secured())
-- An unselected installed component this installer has no archive for is also skipped.
scenario({installed = {"Common.Runtime", "TaijiSim.PYSim"}, missing = {181}, args = {components = "Tool.RUS"}})
StartSetup()
check(secured() == "Common,Uninstall,Tools", "unselected installed component skipped: " .. secured())

-- Legacy site upgrading only Tool.RUS (not TaijiHost6): does not touch HostVM\ or create TaijiHost6\.
scenario({installed = {"Common.Runtime"}, legacyHostVM = true, args = {components = "Tool.RUS"},
          info = {projects_dir = "../LegacyProjects", metadb_path = "../LegacyProjects/subvm.db"}})
StartSetup()
check(secured() == "Common,Uninstall,Tools", "legacy site non-host upgrade skips HostVM: " .. secured())
check(securedFirst(), "legacy site non-host upgrade secured first")

-- Legacy site upgrading HostVM -> TaijiHost6 (R1-01): secures TaijiHost6{keelhost.d}, private keelhost.d\,
-- AND the legacy migration source HostVM{hostvm.d;keelhost.d} (without creating missing subdirs under
-- HostVM\) plus projects directory BEFORE stopping HostVM or copying anything, and not again in PostSetup.
-- Unselected installed WinPy313 (already has pykeelhost) is skipped.
scenario({installed = {"Common.Runtime", "Common.WinPy313", "Common.Ident"}, legacyHostVM = true,
          args = {components = "TaijiMPC.KeelHost"}})
StartSetup()
check(secured() == "Common,Uninstall,TaijiHost6{keelhost.d},TaijiHost6\\keelhost.d private,HostVM{hostvm.d;keelhost.d}",
      "legacy HostVM->TaijiHost6 upgrade secured: " .. secured())
check(indexOf("secure " .. ROOT .. "\\HostVM{hostvm.d;keelhost.d}") < indexOf("service stop HostVM"), "HostVM secured before stop")
check(indexOf(OPENED) < indexOf("service stop HostVM"), "projects before the stop")
check(securedFirst(), "legacy HostVM->TaijiHost6 upgrade secured first")
check(PostSetup() == true and count_of(OPENED) == 1 and secured():find("Projects", 1, true) == nil, "projects opened once")

-- Refused legacy HostVM\ (planted file / junction) aborts HostVM -> TaijiHost6 migration BEFORE stopping
-- services or extracting anything (never launders untrusted files into SYSTEM-private TaijiHost6\).
scenario({args = {s = true, components = "TaijiMPC.KeelHost"},
          installed = {"Common.Runtime", "Common.WinPy313", "Common.Ident"},
          legacyHostVM = true, unsafe = {ROOT .. "\\HostVM"}})
StartSetup()
check(failed ~= nil and failed:find(ROOT .. "\\HostVM\\junction", 1, true) ~= nil and failed:find("4395", 1, true) ~= nil,
      "refused legacy HostVM reported: " .. tostring(failed))
check(indexOf("service stop") == nil and indexOf("kill ") == nil and unzipped == nil,
      "refused legacy HostVM stops before services or extraction")

-- TaijiHost6 upgraded: the projects directory is secured before TaijiHost6 is stopped, and not again later.
scenario({installed = {"Common.Runtime", "Common.WinPy313", "Common.Ident", "TaijiMPC.KeelHost"},
          args = {components = "TaijiMPC.KeelHost"}})
registry["system\\currentcontrolset\\services\\taijihost6"] = {
    imagepath = "\"" .. ROOT .. "\\TaijiHost6\\TaijiHost.exe\" daemon TaijiHost6",
}
StartSetup()
check(indexOf(OPENED) < indexOf("service stop TaijiHost6"), "projects before the stop")
check(securedFirst(), "TaijiHost6 upgrade secured first")
check(PostSetup() == true and count_of(OPENED) == 1 and secured():find("Projects", 1, true) == nil, "projects opened once")

-- Where keelhost.xml puts the projects: relative to TaijiHost6\, absolute, slashes either way. Only
-- directories below the install root are secured, Users may read them (decided on #20), and left
-- out (and logged) are one elsewhere, which belongs to the site; one that is, holds or lies in a
-- component's directory (or legacy HostVM\), which is secured with its component (securing it again
-- would undo keelhost.d\'s or data\'s DACL; Codex and Cursor on #20); and one that overlaps
-- KeelBase's recorded install path, where Users read would undo the DACL of its Data\.
local function projectsFor(info, keelbase)
    scenario({installed = {"Common.Runtime", "Common.WinPy313", "Common.Ident", "TaijiMPC.KeelHost"},
              args = {components = "TaijiMPC.KeelHost"}, info = info})
    if keelbase then registry["software\\taijicontrol\\keelbase"] = {installpath = keelbase} end
    StartSetup()
    local list = {}
    for path in secured():gmatch("[^,]+") do
        if not ({Common = true, Uninstall = true, ["TaijiHost6{keelhost.d}"] = true})[path] then
            table.insert(list, path)
        end
    end
    return table.concat(list, ",")
end
local function logged(text)
    for _, line in ipairs(logs) do
        if line:find(text, 1, true) then return true end
    end
    return false
end
check(projectsFor({projects_dir = "..\\P1", metadb_path = "../Meta/subvm.db"}) == "P1,Meta", "two directories")
check(projectsFor({projects_dir = "../P/", metadb_path = "..\\p\\subvm.db"}) == "P", "same directory once")
check(projectsFor({projects_dir = ROOT .. "\\Abs"}) == "Abs", "absolute below the root")
check(projectsFor({projects_dir = "./../Dot"}) == "Dot", "dot components")
check(projectsFor({projects_dir = "projects", metadb_path = "projects/subvm.db"}) == "", "inside TaijiHost6\\ already secured")
check(projectsFor({projects_dir = ".", metadb_path = "subvm.db"}) == "" and logged("overlaps"), "TaijiHost6\\ itself not secured again")
check(projectsFor({projects_dir = "../TaijiHost6/"}) == "", "TaijiHost6\\ by another spelling")
check(projectsFor({projects_dir = "keelhost.d"}) == "", "keelhost.d")
check(projectsFor({projects_dir = "../HostVM"}) == "", "legacy HostVM\\ not weakened")
check(projectsFor({projects_dir = "../TaiJiDataSvc"}) == "", "another component")
check(projectsFor({projects_dir = "../TaiJiDataSvc/data"}) == "", "another component's private directory")
check(projectsFor({projects_dir = "../TaijiMPC6/projects"}) == "", "inside another component")
check(projectsFor({projects_dir = "../WinPy313"}) == "", "a component that is not installed")
local KEELBASE = ROOT .. "\\KeelBase"
check(projectsFor({projects_dir = "../KeelBase/Data"}, KEELBASE) == "" and logged("which its own setup secures"),
      "KeelBase's Data\\ stays without Users")
check(projectsFor({projects_dir = "../KeelBase"}, KEELBASE) == "", "KeelBase's install path")
check(projectsFor({projects_dir = "../keelbase/Data/projects"}, KEELBASE .. "\\") == "", "inside it, any case and spelling")
check(projectsFor({projects_dir = "../Products"}, ROOT .. "/Products/KeelBase") == "", "a directory that holds it")
check(projectsFor({projects_dir = "../KeelBaseProjects"}, KEELBASE) == "KeelBaseProjects", "only a real overlap")
check(projectsFor({projects_dir = "../MyProjects"}, "Data") == "MyProjects", "a recorded path that is not absolute is ignored")
check(projectsFor({projects_dir = "../MyProjects"}, "C:") == "MyProjects", "so is a bare drive, which is not KeelBase's path")
-- Without KeelBase installed (nothing recorded) the directory is the site's projects directory.
check(projectsFor({projects_dir = "../KeelBase/Data"}) == "KeelBase\\Data", "no KeelBase recorded")
check(projectsFor({projects_dir = "D:\\Elsewhere"}) == "" and logged("D:\\Elsewhere is outside"), "outside the root logged")
check(projectsFor({projects_dir = "..\\..\\Up"}) == "" and logged("is outside"), "above the root")
check(projectsFor({projects_dir = "\\\\server\\share\\p"}) == "", "UNC")
check(projectsFor({projects_dir = "D:relative"}) == "", "drive-relative")
check(projectsFor({}) == "", "no attributes")
check(projectsFor({projects_dir = "../taijimpc_projects/", metadb_path = "../TaiJiMPC_Projects/db/subvm.db"}) == ""
      and logged("is open to Users"), "TaiJiMPC_Projects or below it")
check(projectsFor({projects_dir = "../taijiopcsim/", metadb_path = "../TaiJiOPCSim/ojp/subvm.db"}) == ""
      and logged("is open to Users"), "TaiJiOPCSim or below it")
scenario({installed = {"Common.Runtime", "Common.WinPy313", "Common.Ident", "TaijiMPC.KeelHost"},
          args = {components = "TaijiMPC.KeelHost"}, unreadable = true})
StartSetup()
check(unzipped ~= nil and logged("Cannot read projects_dir"), "unreadable keelhost.xml does not stop the install")

-- A refused path (a junction, a directory another user created) stops everything: nothing after it
-- is secured, nothing stopped or extracted, and a silent install fails naming the path and error.
scenario({args = {s = true}, unsafe = {ROOT .. "\\TaijiHost6"}, installed = {"TaijiMPC.KeelHost", "Common.Runtime"}})
StartSetup()
check(failed ~= nil and failed:find(ROOT .. "\\TaijiHost6\\junction", 1, true) ~= nil and failed:find("4395", 1, true) ~= nil,
      "message names it: " .. tostring(failed))
-- (The upgrade selects TaijiHost6's missing dependencies: WinPy313 comes before it.)
check(secured() == "Common,Uninstall,WinPy313,TaijiHost6{keelhost.d}", "nothing secured after the refusal: " .. secured())
check(indexOf("kill ") == nil and indexOf("exec ") == nil and unzipped == nil, "nothing stopped or extracted")
createWorks = false
scenario({args = {s = true}, rootExists = false})
StartSetup()
check(failed ~= nil and secured() == "" and unzipped == nil, "root that cannot be created")
createWorks = true
-- So does a refused new private subdirectory (another user created it after all).
scenario({args = {s = true}, rootExists = false, unsafe = {ROOT .. "\\TaijiHost6\\keelhost.d"}})
StartSetup()
check(failed ~= nil and failed:find("keelhost.d", 1, true) ~= nil and unzipped == nil
      and secured() == "Common,Uninstall,WinPy313,TaijiHost6{keelhost.d},TaijiHost6\\keelhost.d private",
      "refused keelhost.d: " .. secured())
scenario({args = {s = true}, installed = {"Common.Runtime", "TaijiMPC.KeelHost"}, unsafe = {ROOT .. "\\MyProjects"},
          info = {projects_dir = "../MyProjects"}})
StartSetup()
check(failed ~= nil and failed:find("MyProjects", 1, true) ~= nil and indexOf("service stop") == nil
      and unzipped == nil, "refused projects directory stops before TaijiHost6")
-- TaiJiMPC_Projects never stops the setup, whoever made it; the hardening of an earlier one is undone,
-- also when TaijiHost6 is not selected.
for _, components in ipairs({"TaijiMPC.KeelHost", "Tool.RUS"}) do
    scenario({args = {s = true, components = components}, installed = {"Common.Runtime", "Common.WinPy313", "Common.Ident"},
              unsafe = {ROOT .. "\\TaiJiMPC_Projects"}})
    files[lower(ROOT .. "\\TaiJiMPC_Projects")] = true
    StartSetup()
    check(failed == nil and unzipped ~= nil and logged("WARNING: Users may not be able to save"), components .. ": another user's projects")
    check(indexOf("restore " .. ROOT .. "\\TaiJiMPC_Projects[]") < indexOf(OPENED) and securedFirst(), components .. ": hardening undone first")
    check(PostSetup() == true and secured():find("Projects", 1, true) == nil, components .. ": not secured")
end
scenario({args = {s = true, components = "Tool.RUS"}, installed = {"Common.Runtime"}})
StartSetup()
check(indexOf(OPENED) == nil and unzipped ~= nil, "not created without TaijiHost6 and the client")
scenario({args = {s = true, components = "TaijiMPC.TaijiMPC6"}, rootExists = false})
StartSetup()
check(count_of(OPENED) == 1 and not ComponentSelected("TaijiMPC.KeelHost"), "created for the client alone")

-- TaiJiOPCSim: never secured (even when upgrading a hardened root), never created when absent,
-- and when present (e.g. from MPC5 5.3.43.48 or older MPC6), always restored and opened to Users
-- regardless of which components are selected. A link/refusal is logged and does not stop setup.
local OPCSIM = ROOT .. "\\TaiJiOPCSim"
local OPCSIM_OPENED = "open " .. OPCSIM
scenario({args = {s = true, components = "Tool.RUS"}, installed = {"Common.Runtime"}})
StartSetup()
check(count_of(OPCSIM_OPENED) == 0 and count_of("restore " .. OPCSIM .. "[]") == 0
      and secured():find("TaiJiOPCSim", 1, true) == nil, "TaiJiOPCSim not created when absent")
for _, components in ipairs({"TaijiMPC.KeelHost", "Tool.RUS"}) do
    rootHardened = true
    scenario({args = {s = true, components = components}, installed = {"Common.Runtime", "Common.WinPy313", "Common.Ident"}})
    files[lower(OPCSIM)] = true
    StartSetup()
    check(failed == nil and unzipped ~= nil, components .. ": existing TaiJiOPCSim allowed")
    check(secured():find("TaiJiOPCSim", 1, true) == nil, components .. ": TaiJiOPCSim never re-hardened")
    local rootRestored = indexOf("restore " .. ROOT .. "[]")
    check(rootRestored ~= nil and indexOf("secure " .. ROOT .. "\\WinPy313") < rootRestored
          and rootRestored < indexOf("restore " .. OPCSIM .. "[]"),
          components .. ": hardened root restored after own dirs and before TaiJiOPCSim")
    check(indexOf("restore " .. OPCSIM .. "[]") < indexOf(OPCSIM_OPENED), components .. ": TaiJiOPCSim restored before open")
    check(count_of(OPCSIM_OPENED) == 1, components .. ": TaiJiOPCSim opened")
    rootHardened = false
end
scenario({args = {s = true, components = "Tool.RUS"}, installed = {"Common.Runtime"}, unsafe = {OPCSIM}})
files[lower(OPCSIM)] = true
StartSetup()
check(failed == nil and unzipped ~= nil and logged("WARNING: Users cannot write " .. OPCSIM),
      "refused TaiJiOPCSim logged without stopping MPC6 setup")
-- On a fresh install a site's projects directory is refused in PostSetup: setup fails before the
-- service is installed.
scenario({rootExists = false, unsafe = {ROOT .. "\\MyProjects"}, info = {projects_dir = "../MyProjects"}})
StartSetup()
check(PostSetup() == false and errors[#errors]:find("MyProjects", 1, true) ~= nil, "PostSetup refusal reported")
check(indexOf("service install TaijiHost6") == nil and indexOf("service start TaijiHost6") == nil, "service not installed")

-- /path= picks the root (trailing and forward slashes normalized), ahead of the recorded one.
scenario({root = "D:\\Scratch\\Sub", rootExists = false, args = {path = "D:/Scratch/Sub/", components = "Tool.RUS"}})
check(QueryByKey("InstallPath") == "D:\\Scratch\\Sub", "path normalized: " .. tostring(QueryByKey("InstallPath")))
StartSetup()
check(secured() == "Common,Uninstall,Tools" and unzipDir == "D:\\Scratch\\Sub", "/path used: " .. secured())
-- A /path that is not an absolute path on a local drive stops a silent install before anything.
for _, bad in ipairs({"relative\\dir", "\\\\server\\share", "D:relative"}) do
    scenario({args = {s = true, path = bad}})
    StartSetup()
    check(failed ~= nil and failed:find(bad, 1, true) ~= nil and secured() == "" and unzipped == nil,
          "bad /path " .. bad .. ": " .. tostring(failed))
    check(QueryByKey("InstallPath") == ROOT, "bad /path replaced by the recorded root")
end

-- A path chosen on the page is the one secured.
scenario({args = {components = "Tool.RUS"}})
chosenPath = "D:\\Chosen"
OnButtonClick("browfilebtn")
root, rootExists = "D:\\Chosen", false
StartSetup()
check(secured() == "Common,Uninstall,Tools" and unzipDir == "D:\\Chosen", "chosen path: " .. secured())
-- One that is not on a local drive is refused there and the path stays (as in KeelBaseSetup).
scenario({args = {components = "Tool.RUS"}})
chosenPath = "\\\\server\\share"
OnButtonClick("browfilebtn")
check(QueryByKey("InstallPath") == ROOT and errors[#errors]:find("\\\\server\\share", 1, true) ~= nil, "chosen UNC path refused")
-- A good path chosen on the page replaces a bad /path, and its error with it (#20 review); a bad
-- /components still stops the install until the selection is changed.
scenario({args = {path = "relative", components = "Tool.RUS"}})
chosenPath = "D:\\Chosen"
OnButtonClick("browfilebtn")
root, rootExists = "D:\\Chosen", false
StartSetup()
check(unzipped ~= nil and unzipDir == "D:\\Chosen", "bad /path replaced on the page")
scenario({args = {path = "relative", components = "Tool.RUS,Nonsense"}})
chosenPath = "D:\\Chosen"
OnButtonClick("browfilebtn")
root, rootExists = "D:\\Chosen", false
StartSetup()
check(unzipped == nil and errors[#errors]:find("Nonsense", 1, true) ~= nil
      and errors[#errors]:find("relative", 1, true) == nil, "bad /components still refused: " .. tostring(errors[#errors]))

-- Async preparation flow: when installx.RunAsyncPrepare is present, StartSetup switches to the
-- progress page IMMEDIATELY before SecureInstallDirectories/StopSelectedComponents run; running
-- PrepareInstall afterwards executes security checks, stops services, and queues extraction.
do
    local events = {}
    local queuedFunc = nil
    local origDuiVisible = installx.DuiVisible
    local origDuiProgress = installx.DuiProgress
    installx.DuiVisible = function(name, v)
        if name == "installprogress" and v == true then table.insert(events, "show_progress") end
        return origDuiVisible(name, v)
    end
    installx.DuiProgress = function(name, val, text)
        table.insert(events, "progress:" .. tostring(val))
        return origDuiProgress(name, val, text)
    end
    installx.RunAsyncPrepare = function(fnName)
        queuedFunc = fnName
        table.insert(events, "queue:" .. fnName)
        return true
    end
    scenario({args = {components = "Tool.RUS"}})
    StartSetup()
    check(queuedFunc == "PrepareInstall", "StartSetup schedules PrepareInstall asynchronously")
    check(secured() == "" and unzipped == nil, "StartSetup does not block UI thread with secure or unzip")
    check(events[1] == "show_progress" and events[2] == "progress:2" and events[3] == "queue:PrepareInstall",
          "progress page shown before queuing async prepare: " .. table.concat(events, ","))
    check(_G[queuedFunc]() == true, "PrepareInstall succeeds")
    check(secured() == "Common,Uninstall,Tools" and unzipped ~= nil, "PrepareInstall secured selected dirs and queued unzip")

    -- Refusal inside async PrepareInstall returns false and aborts before extraction.
    queuedFunc = nil
    scenario({args = {s = true, components = "Tool.RUS"}, unsafe = {ROOT .. "\\Tools"}})
    StartSetup()
    check(queuedFunc == "PrepareInstall", "async prepare queued for unsafe path test")
    check(_G[queuedFunc]() == false and failed ~= nil and unzipped == nil,
          "unsafe path in async PrepareInstall returns false and aborts before extraction")

    installx.RunAsyncPrepare = nil
    installx.DuiVisible = origDuiVisible
    installx.DuiProgress = origDuiProgress
end

print("TaijiMPC6 directory security: " .. count .. " cases passed")
