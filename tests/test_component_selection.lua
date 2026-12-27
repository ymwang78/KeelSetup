-- Run from the repository root: lua tests/test_component_selection.lua
-- The TaijiMPC6 component page: default selection, dependencies across groups, the three group
-- states, /components (including legacy TaijiMPC.HostVM alias), which archives StartSetup extracts
-- in which order, fresh TaijiHost6 install, legacy HostVM->TaijiHost6 upgrade preserving the HostVM
-- service name, idempotent second upgrade, foreign/HostVM5 isolation, and TaijiMPC6 UnInstall
-- dual-name service ownership verification.
local ROOT = "C:\\Test path\\中文"
local MB = 1024 * 1024
local SIZES = {[150] = 27, [151] = 68, [152] = 925, [160] = 73, [161] = 84,
               [170] = 235, [171] = 1, [181] = 31, [190] = 18}
-- The marker directory of each item under ROOT (an installed item has it).
local MARKERS = {
    ["Common.Runtime"] = "Common\\vcredist", ["Common.Ident"] = "Common\\Ident32",
    ["Common.WinPy313"] = "WinPy313", ["TaijiMPC.KeelHost"] = "TaijiHost6",
    ["TaijiMPC.TaijiMPC6"] = "TaiJiMPC6", ["DataService.Svr"] = "TaiJiDataSvc",
    ["DataService.Client"] = "TaiJiDataClient", ["TaijiSim.PYSim"] = "TaiJiPYSim",
    ["Tool.RUS"] = "Tools",
}
local SYSTEM = "C:\\Windows\\System32"

local installed, missing, args, files, fileText, dirFiles, dirSubdirs, registry, commands, logs, ui, unzipped, failed, errors, chosenPath, serviceStates, unreadable
local failServiceConfig, failWritePath, pyVmPaths
-- procEnv: this installer's own environment, which ProcessExecute expands %VAR% in, in the whole
-- command, as InstallXpress.cpp does with ExpandEnvironmentStringsW. setBinPath: what
-- ServiceSetBinaryPath does instead of storing the command line as given ({error = code}, or a
-- function(name, binPath) returning the text stored, or nil and an error). imagePathKind: the
-- registry type RegQueryValue reports for an ImagePath (default "expand_sz").
local procEnv, setBinPath, imagePathKind
local freeBytes = 100 * 1024 * MB

local failStartService, failStopService, failUnzip, serviceStateSeq
-- stopPendingService: its stop is accepted but stays "stop_pending"; queryErrors: the Win32 error
-- installx.ServiceState reports with "unknown".
local stopPendingService, queryErrors
local function lower(path) return tostring(path or ""):lower() end
-- CommandLineToArgvW (the post-2008 CRT rules), written independently of Install.lua's tokenizer.
local function argv(cmd)
    local out, i, n = {}, 1, #cmd
    while true do
        while i <= n and cmd:sub(i, i):match("[ \t]") do i = i + 1 end
        if i > n then return out end
        local buf, inQuote = {}, false
        while i <= n do
            local c = cmd:sub(i, i)
            if c == "\\" then
                local j = i
                while j <= n and cmd:sub(j, j) == "\\" do j = j + 1 end
                local k = j - i
                if cmd:sub(j, j) == '"' then
                    table.insert(buf, string.rep("\\", k // 2))
                    if k % 2 == 1 then table.insert(buf, '"'); i = j + 1 else i = j end
                else
                    table.insert(buf, string.rep("\\", k)); i = j
                end
            elseif c == '"' then
                if inQuote and cmd:sub(i + 1, i + 1) == '"' then table.insert(buf, '"'); i = i + 2
                else inQuote = not inQuote; i = i + 1 end
            elseif not inQuote and c:match("[ \t]") then
                break
            else
                table.insert(buf, c); i = i + 1
            end
        end
        table.insert(out, table.concat(buf))
    end
end
local function startsWith(text, prefix)
    return text:sub(1, #prefix):lower() == prefix:lower()
end

HRootKey = {HKEY_LOCAL_MACHINE = 2}
-- This machine's own KEELHOST_MODULE_PATH must not leak into the module scan.
local realGetenv = os.getenv
os.getenv = function(k)
    if k == "KEELHOST_MODULE_PATH" then return nil end
    return realGetenv(k)
end
CSIDL = {COMMON_DESKTOPDIRECTORY = 25, COMMON_STARTMENU = 22}
dofile("libsrc/InstallXpress/install_base.lua")
RunDataCollectorBatch = function(root, remove)
    if not remove then
        local key = ("SYSTEM\\CurrentControlSet\\Services\\TaiJiDataCollector"):lower()
        registry[key] = {imagepath = root .. "\\TaiJiDataClient\\bin\\nssm.exe"}
        registry[key .. "\\parameters"] = {application = root .. "\\TaiJiDataClient\\DataCollector.exe"}
        serviceStates.TaiJiDataCollector = "running"
    end
    return RunBatchFile(root .. "\\TaiJiDataClient\\install_TaijiDataCollector.bat")
end
RunBatchFile = function(path) table.insert(commands, "bat " .. path) return true end
ErrorHint = function(message) table.insert(errors, message) end
installx = {
    PackageInfo = function(res)
        if missing[res] or SIZES[res] == nil then return nil, "missing" end
        if unreadable[res] then return nil, "unreadable" end
        return {size = SIZES[res] * MB, entries = 10}
    end,
    FilePathExists = function(path)
        local key = lower(path)
        if files[key] ~= nil then return files[key] == true end
        if path:match("\\%.[^\\]*$") then return false end
        local leaf = path:match("([^\\]+)$")
        if leaf and ({["hostvm.exe"] = true, ["hostctrl.exe"] = true, ["hostvm.xml"] = true,
                      ["hostvm.default.xml"] = true, ["hostvm.d"] = true, ["install_python_env.bat"] = true})[leaf:lower()] then
            if startsWith(path, ROOT .. "\\TaijiHost6\\") then return false end
        end
        if key == lower(ROOT .. "\\WinPy313\\python\\Lib\\site-packages\\pyhostvm") then return false end
        for itemKey, marker in pairs(MARKERS) do
            local base = ROOT .. "\\" .. marker
            if installed[itemKey] and (key == lower(base) or startsWith(path, base .. "\\")) then
                return true
            end
        end
        return false
    end,
    RegGetValue = function(root, path, name)
        local values = registry[lower(path)]
        if values == nil then return nil end
        if name == "" then return true end
        return values[lower(name)]
    end,
    -- Strings are REG_SZ, numbers REG_DWORD; ImagePath as sc.exe and the SCM store it.
    RegQueryValue = function(root, path, name)
        local values = registry[lower(path)]
        if values == nil then return nil, 2, "key" end
        local v = values[lower(name)]
        if v == nil then return nil, 2, "value" end
        if type(v) == "table" then return v, "multi_sz" end
        if type(v) == "number" then return v, "dword" end
        if type(v) == "boolean" then return v and 1 or 0, "dword" end
        return v, lower(name) == "imagepath" and (imagePathKind or "expand_sz") or "sz"
    end,
    -- A directory is one the test lists, or an existing path without an extension.
    FilePathProbe = function(path)
        local key = lower(path)
        if dirSubdirs[key] ~= nil or dirFiles[key] ~= nil then return "dir" end
        if installx.FilePathExists(path) then
            return path:match("%.[^\\]+$") and "file" or "dir"
        end
        return false, 2
    end,
    -- `TaijiHost.exe version` of the TaijiHost.exe this setup installed.
    ProcessCaptureOutput = function(command, waitSec)
        if command == "net.exe start TaiJiDataCollector" then
            return installx.ProcessExecute(command, true, waitSec) and 0 or 1
        end
        table.insert(commands, "capture " .. command)
        if command == '"' .. ROOT .. '\\TaijiHost6\\TaijiHost.exe" version' then
            return 0, "3.26.12.2\r\n", false, 0, false
        end
        return nil, 2
    end,
    SetServiceEnvironment = function(name, values)
        registry[lower("SYSTEM\\CurrentControlSet\\Services\\" .. name)].environment = values
        return true
    end,
    RegSetValue = function(root, path, name, value)
        table.insert(commands, "reg " .. path .. "|" .. name .. "=" .. tostring(value))
        registry[lower(path)] = registry[lower(path)] or {}
        registry[lower(path)][lower(name)] = value
        return true
    end,
    RegDeleteValue = function(root, path, name)
        table.insert(commands, "regdel " .. path .. "|" .. name)
        local values = registry[lower(path)]
        if values then values[lower(name)] = nil end
        return true
    end,
    RegDeleteKey = function() return true end,
    RegGetDefaultValue = function() return nil end,
    LogPrint = function(...)
        if logs then table.insert(logs, table.concat({...})) end
    end,
    SysACP = function() return 936 end,
    SysGetArg = function(name) return args[name] end,
    SetupFailed = function(reason) failed = reason return true end,
    ServiceState = function(name)
        local seq = serviceStateSeq and serviceStateSeq[name]
        local state = serviceStates[name]
        if seq and #seq > 0 then
            state = table.remove(seq, 1)
            serviceStates[name] = state
        end
        -- As installx.ServiceState: "unknown" comes with the Win32 error of the failed query.
        if state == "unknown" then
            return "unknown", (queryErrors and queryErrors[name]) or 5
        end
        return state
    end,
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
    DuiAttribute = function(name, attribute, value) ui.attributes[name .. "." .. attribute] = value return true end,
    DuiTextColor = function(name, color) ui.colors[name] = color return true end,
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
        command = command:gsub("%%([^%%]+)%%", function(name) return procEnv and procEnv[name:upper()] end)
        table.insert(commands, "exec " .. command)
        local deleted = command:match("^sc%.exe delete (%S+)$")
        if deleted then
            registry[lower("SYSTEM\\CurrentControlSet\\Services\\" .. deleted)] = nil
            serviceStates[deleted] = nil
        end
        local stopSvc = command:match('^net%.exe%s+stop%s+(%S+)')
            or command:match('^"[^"]+"%s+service%s+stop%s+(%S+)')
        if stopSvc then
            if failStopService and lower(failStopService) == lower(stopSvc) then
                return false
            end
            if stopPendingService and lower(stopPendingService) == lower(stopSvc) then
                serviceStates[stopSvc] = "stop_pending"
                return false
            end
            serviceStates[stopSvc] = "stopped"
        end
        local startSvc = command:match('^net%.exe%s+start%s+(%S+)')
            or command:match('^"[^"]+"%s+service%s+start%s+(%S+)')
        if startSvc then
            if failStartService and lower(failStartService) == lower(startSvc) then
                return false
            end
            if not (serviceStateSeq and serviceStateSeq[startSvc] and #serviceStateSeq[startSvc] > 0) then
                serviceStates[startSvc] = "running"
            end
        end
        if not failServiceConfig then
            local exe, svc = command:match('^"([^"]+)"%s+service%s+install%s+(%S+)')
            if exe and svc then
                serviceStates[svc] = serviceStates[svc] or "stopped"
                registry[lower("SYSTEM\\CurrentControlSet\\Services\\" .. svc)] = {
                    imagepath = '"' .. exe .. '" daemon ' .. svc,
                }
            else
                -- sc.exe reads its arguments as CommandLineToArgvW does: binPath= is the next one.
                local scSvc, scRest = command:match('^sc%.exe%s+config%s+(%S+)%s+binPath=%s+(.+)$')
                local scArgs = scRest and argv(scRest)
                local scBin = scArgs and #scArgs == 1 and scArgs[1] or nil
                if scSvc and scBin then
                    local key = lower("SYSTEM\\CurrentControlSet\\Services\\" .. scSvc)
                    registry[key] = registry[key] or {}
                    registry[key].imagepath = scBin
                end
            end
        end
        return true
    end,
    -- ChangeServiceConfigW: the command line is stored as given, nothing expanded. With
    -- failServiceConfig it is accepted but does not take effect (it reads back unchanged).
    ServiceSetBinaryPath = function(name, binPath)
        table.insert(commands, "setbinpath " .. name .. " " .. binPath)
        local key = lower("SYSTEM\\CurrentControlSet\\Services\\" .. name)
        if registry[key] == nil then return false, 1060 end
        if type(setBinPath) == "table" then return false, setBinPath.error end
        if failServiceConfig then return true end
        local stored, err = binPath, nil
        if type(setBinPath) == "function" then stored, err = setBinPath(name, binPath) end
        if stored == nil then return false, err end
        registry[key].imagepath = stored
        return true
    end,
    ProcessKill = function(name) table.insert(commands, "kill " .. name) return true end,
    ProcessStopAtPath = function(path) table.insert(commands, "stoppath " .. path) return true, 0 end,
    FilePathMkdir = function() return true end,
    -- Which directories get secured is tests/test_taijimpc6_security.lua's business.
    FilePathCreateInheriting = function() return true end,
    FilePathIsHardened = function() return false end,
    FilePathRestoreInheritance = function() return 0, nil, 0 end,
    FilePathAllowUsersModify = function() return true end,
    FilePathSecure = function(path) table.insert(commands, "secure " .. path) return true end,
    HostVMInfoAttribute = function(path, name, element)
        local body = fileText[lower(path)]
        if type(body) ~= "string" then return false end
        local tag = element or "hostvm_info"
        local elem = body:match("<" .. tag .. "%s([^>]*)>")
        if not elem then return false end
        local val = elem:match(name .. '%s*=%s*"([^"]*)"')
        if val == nil then return false end
        return val
    end,
    HostVMPyVmPaths = function(path) return pyVmPaths[lower(path)] or {} end,
    FileReadText = function(path)
        if fileText[lower(path)] ~= nil then return fileText[lower(path)], 0 end
        return nil, 2
    end,
    FileWriteText = function(path, content)
        if failWritePath and lower(path) == lower(failWritePath) then
            return false, 5
        end
        table.insert(commands, "write " .. path)
        fileText[lower(path)] = content
        files[lower(path)] = true
        return true, 0
    end,
    FilePathChoose = function() return chosenPath end,
    FilePathUnzip = function(resourceIDs, directory)
        assert(directory == ROOT, directory)
        if failUnzip then return false end
        unzipped = resourceIDs
        return true
    end,
    FilePathCopy = function(src, dst, failIfExists)
        table.insert(commands, "copy " .. src .. " -> " .. dst)
        if failIfExists and files[lower(dst)] then return false, 80 end
        files[lower(dst)] = true
        if fileText[lower(src)] ~= nil then fileText[lower(dst)] = fileText[lower(src)] end
        local parent, leaf = dst:match("^(.*)\\([^\\]+)$")
        if parent and dirFiles[lower(parent)] then
            table.insert(dirFiles[lower(parent)], leaf)
        end
        return true, 0
    end,
    FilePathMove = function(src, dst)
        table.insert(commands, "move " .. src .. " -> " .. dst)
        files[lower(src)] = false
        files[lower(dst)] = true
        if fileText[lower(src)] ~= nil then
            fileText[lower(dst)] = fileText[lower(src)]
            fileText[lower(src)] = nil
        end
        return true, 0
    end,
    FilePathDelete = function(path)
        table.insert(commands, "delete " .. path)
        files[lower(path)] = false
        return true
    end,
    FilePathListFiles = function(dir)
        local listed = dirFiles[lower(dir)]
        if listed ~= nil then return listed end
        if lower(dir) == lower(ROOT .. "\\TaijiHost6\\keelhost.d") then
            return {"100-tjsysid.xml"}
        end
        return {}
    end,
    FilePathListDirs = function(dir)
        if lower(dir) == lower(ROOT .. "\\TaiJiDataSvc") then return {"bin", "data"} end
        return dirSubdirs[lower(dir)] or {}
    end,
    FilePathGetSpecialLocation = function(id)
        if id == 0x25 then return SYSTEM end
        return "C:\\Users\\Public\\Desktop"
    end,
    FilePathCreateShortCut = function(link) table.insert(commands, "shortcut " .. link) return true end,
    FilePathCreateDirectory = function(path)
        local key = lower(path)
        if files[key] == true then return false end
        files[key] = true
        return true
    end,
    HostVMSubvmNames = function(path, isFragment)
        local body = fileText[lower(path)]
        if type(body) == "string" then
            if not isFragment then
                -- Mirror XmlLite validation for tests that supply XML text: reject truncated/malformed XML.
                local closed = body:match("</hostvm_server>") or body:match("</hostvm>")
                if not closed then return nil end
            else
                local names = {}
                for vmname in body:gmatch('vmname="([^"]+)"') do
                    table.insert(names, vmname)
                end
                return names
            end
        end
        return {}
    end,
}

local function registerService(name, state, imagePath)
    local key = lower("SYSTEM\\CurrentControlSet\\Services\\" .. name)
    registry[key] = registry[key] or {}
    if name == "TaiJiDataCollector" then
        registry[key .. "\\parameters"] = {application = ROOT .. "\\TaiJiDataClient\\DataCollector.exe"}
    end
    if imagePath then
        registry[key].imagepath = imagePath
    elseif name == "TaijiHost6" then
        registry[key].imagepath = "\"" .. ROOT .. "\\TaijiHost6\\TaijiHost.exe\" daemon TaijiHost6"
    elseif name == "HostVM" then
        registry[key].imagepath = "\"" .. ROOT .. "\\HostVM\\HostVM.exe\" daemon HostVM"
    elseif name == "TaiJiDataCollector" then
        registry[key].imagepath = "\"" .. ROOT .. "\\TaiJiDataClient\\bin\\nssm.exe\""
    elseif name == "TaiJiOPCSim" then
        registry[key].imagepath = ROOT .. "\\TaiJiPYSim\\opcserver_win_i386\\taiji-opcsim-server.exe -s"
    elseif name == "TaiJiDataSvc" then
        registry[key].imagepath = "\"" .. ROOT .. "\\TaiJiDataSvc\\bin\\pg_ctl.exe\" runservice -N \"TaiJiDataSvc\""
    end
    serviceStates[name] = state
end

-- installedKeys: items installed under ROOT; missingRes: archives this installer lacks.
local function scenario(options)
    options = options or {}
    installed, missing, args, files, fileText, dirFiles, dirSubdirs = {}, {}, options.args or {}, {}, {}, {}, {}
    registry, commands, logs, unzipped, failed, errors = {}, {}, {}, nil, nil, {}
    failServiceConfig, failWritePath, pyVmPaths = options.failServiceConfig == true, options.failWritePath, {}
    procEnv, setBinPath, imagePathKind = options.procEnv or {}, nil, nil
    failStartService, failStopService, failUnzip = options.failStartService, options.failStopService, options.failUnzip == true
    stopPendingService, queryErrors = options.stopPendingService, options.queryErrors or {}
    serviceStateSeq = {}
    for name, seq in pairs(options.serviceStateSeq or {}) do
        local copy = {}
        for _, st in ipairs(seq) do table.insert(copy, st) end
        serviceStateSeq[name] = copy
    end
    ui = {visible = {}, text = {}, selected = {}, enabled = {}, attributes = {}, colors = {}, tab = 0}
    freeBytes = 100 * 1024 * MB
    for _, key in ipairs(options.installed or {}) do installed[key] = true end
    for _, res in ipairs(options.missing or {}) do missing[res] = true end
    unreadable = {}
    for _, res in ipairs(options.unreadable or {}) do unreadable[res] = true end
    -- services: registered and running; stoppedServices: registered but stopped;
    -- serviceSpecs: {name = {state, imagePath}} for custom ImagePath testing.
    serviceStates = {}
    for _, service in ipairs(options.services or {}) do
        registerService(service, "running")
    end
    for _, service in ipairs(options.stoppedServices or {}) do
        registerService(service, "stopped")
    end
    for name, spec in pairs(options.serviceSpecs or {}) do
        registerService(name, spec[1], spec[2])
    end
    registry["software\\taijicontrol"] = {installpath = ROOT}
    registry["software\\wow6432node\\microsoft\\visualstudio\\14.0\\vc\\runtimes\\x86"] = {installed = 1, major = 14, minor = 999, bld = 0}
    -- A VC++ runtime newer than any bundled one: vc_redist is left alone (tests/test_vc_runtime.lua).
    registry["software\\microsoft\\visualstudio\\14.0\\vc\\runtimes\\x64"] = {installed = 1, major = 14, minor = 999, bld = 0}
    files[lower(SYSTEM .. "\\icu.dll")] = true
    if options.keelhostXml ~= false then
        files[lower(ROOT .. "\\TaijiHost6\\keelhost.xml")] = true
    end
    for _, p in ipairs(options.files or {}) do
        files[lower(p)] = true
    end
    for _, p in ipairs(options.absentFiles or {}) do
        files[lower(p)] = false
    end
    for p, content in pairs(options.fileText or {}) do
        files[lower(p)] = true
        fileText[lower(p)] = content
    end
    for p, list in pairs(options.pyVmPaths or {}) do
        pyVmPaths[lower(p)] = list
    end
    for d, list in pairs(options.dirFiles or {}) do
        local copy = {}
        for i, name in ipairs(list) do copy[i] = name end
        dirFiles[lower(d)] = copy
    end
    for d, list in pairs(options.dirSubdirs or {}) do
        local copy = {}
        for i, name in ipairs(list) do copy[i] = name end
        dirSubdirs[lower(d)] = copy
    end
    assert(loadfile("projects/TaijiMPC6/Install/Install.lua"))()
    OnInitialize()
end

local count = 0
local function check(condition, label)
    count = count + 1
    assert(condition, "case " .. count .. ": " .. label)
end

local ALL = {"Common.Runtime", "Common.Ident", "Common.WinPy313", "TaijiMPC.KeelHost", "TaijiMPC.TaijiMPC6",
             "DataService.Svr", "DataService.Client", "TaijiSim.PYSim", "Tool.RUS"}
local function selection()
    local list = {}
    for _, key in ipairs(ALL) do
        if ComponentSelected(key) then table.insert(list, key) end
    end
    return table.concat(list, ",")
end
local function hasCommand(pattern)
    for _, command in ipairs(commands) do
        if command:find(pattern, 1, true) then return true end
    end
    return false
end
-- The index of the first command containing `pattern`, math.huge when there is none.
local function firstIndex(pattern)
    for index, command in ipairs(commands) do
        if command:find(pattern, 1, true) then return index end
    end
    return math.huge
end

-- Fresh install: everything is selected, the page shows it, and the biggest archive goes first.
scenario({keelhostXml = false})
check(selection() == table.concat(ALL, ","), "fresh install selects all: " .. selection())
for _, group in ipairs({"Common", "TaijiMPC", "DataService", "TaijiSim", "Tool"}) do
    check(ComponentGroupState(group) == "all", group .. " all")
    check(ui.selected["grp_" .. group] == true, group .. " checkbox")
end
check(ui.enabled["item_Common_Runtime"] == false and ui.selected["item_Common_Runtime"] == true, "runtime locked")
check(ui.attributes["item_Common_Runtime.tooltip"]:find("加密狗驱动", 1, true)
      and not ui.attributes["item_Common_Ident.tooltip"]:find("加密狗驱动", 1, true),
      "the Chinese runtime tooltip lists the driver")
check(ui.text["item_Common_WinPy313"]:find("925 MB", 1, true) ~= nil, "size in label: " .. ui.text["item_Common_WinPy313"])
check(ui.text["item_TaijiMPC_KeelHost"]:find("TaijiHost6", 1, true) ~= nil, "TaijiHost6 label: " .. ui.text["item_TaijiMPC_KeelHost"])
local plan = ComponentPlan()
check(#plan == 9 and plan[1].res == 152 and plan[2].res == 170 and plan[#plan].res == 171, "biggest first")

-- Deselecting the Common group keeps the required runtime and takes what needs the deselected
-- Python and identification components with it: TaijiHost6, the data collector and PYSim.
OnSelChanged("grp_Common", false)
check(selection() == "Common.Runtime,TaijiMPC.TaijiMPC6,DataService.Svr,Tool.RUS",
      "common off: " .. selection())
check(ComponentGroupState("Common") == "partial" and ComponentGroupState("TaijiMPC") == "partial", "partial states")
check(ui.selected["grp_Common"] == false and ui.attributes["grp_Common.foreimage"] ~= "", "partial checkbox drawn")
check(ui.attributes["grp_Tool.foreimage"] == "", "full group has no partial mark")
check(ui.text["comphintlab"]:find("TaijiHost6", 1, true) ~= nil, "hint names TaijiHost6: " .. ui.text["comphintlab"])
-- Selecting TaijiHost6 brings both dependencies back.
OnSelChanged("item_TaijiMPC_KeelHost", true)
check(ComponentSelected("Common.WinPy313") and ComponentSelected("Common.Ident"), "deps selected")
check(ComponentGroupState("Common") == "all", "common all again")
check(ui.text["comphintlab"]:find("Python 3.13", 1, true) ~= nil, "hint names the deps: " .. ui.text["comphintlab"])
-- The required runtime cannot be deselected.
OnSelChanged("item_Common_Runtime", false)
check(ComponentSelected("Common.Runtime") and ui.selected["item_Common_Runtime"] == true, "runtime stays")
-- A group click on a partial or empty group fills it, on a full group clears it.
check(ComponentGroupState("TaijiSim") == "none", "PYSim left with Python")
OnSelChanged("grp_TaijiSim", true)
check(ComponentGroupState("TaijiSim") == "all" and ComponentSelected("TaijiSim.PYSim"), "group filled")
OnSelChanged("grp_TaijiSim", false)
check(not ComponentSelected("TaijiSim.PYSim"), "group off")
check(ui.selected["grp_TaijiSim"] == false and ui.attributes["grp_TaijiSim.foreimage"] == "", "empty group")
OnSelChanged("grp_TaijiSim", true)
check(ComponentSelected("TaijiSim.PYSim"), "group on")

-- Upgrade: the installed components are selected, and the TaijiMPC group whatever is installed of it.
-- An installed TaiJiDataSvc keeps its database:
-- never selected, its checkbox disabled. Deselecting the installed Python keeps KeelHost.
scenario({installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313", "TaijiMPC.KeelHost", "DataService.Svr"}})
check(selection() == "Common.Runtime,Common.Ident,Common.WinPy313,TaijiMPC.KeelHost,TaijiMPC.TaijiMPC6",
      "upgrade: " .. selection())
check(ui.enabled["item_DataService_Svr"] == false and ui.selected["item_DataService_Svr"] == false, "svr kept")
check(SelectComponent("DataService.Svr", true) == false and not ComponentSelected("DataService.Svr"), "svr locked")
check(ComponentGroupState("DataService") == "none", "kept svr does not count")
OnSelChanged("grp_DataService", true)
check(ComponentSelected("DataService.Client") and ComponentGroupState("DataService") == "all", "client via group")
OnSelChanged("item_Common_WinPy313", false)
check(ComponentSelected("TaijiMPC.KeelHost") and not ComponentSelected("Common.WinPy313"), "installed dep satisfies TaijiHost6")
check(ui.text["item_TaijiMPC_KeelHost"]:find("已安装", 1, true) ~= nil, "installed label")

-- What TaijiMPC5 leaves on a machine without any TaijiMPC6: both items of the group are selected on
-- the page, next to the installed components and nothing else, and can still be deselected.
local MPC5_SITE = {"Common.Runtime", "Common.Ident", "Common.WinPy313", "DataService.Svr", "DataService.Client"}
scenario({installed = MPC5_SITE})
check(selection() == "Common.Runtime,Common.Ident,Common.WinPy313,TaijiMPC.KeelHost,TaijiMPC.TaijiMPC6,DataService.Client",
      "after TaijiMPC5: " .. selection())
check(ui.selected["item_TaijiMPC_KeelHost"] == true and ui.selected["item_TaijiMPC_TaijiMPC6"] == true
      and ui.selected["grp_TaijiMPC"] == true, "TaijiMPC checkboxes drawn")
check(not ComponentSelected("TaijiSim.PYSim") and not ComponentSelected("Tool.RUS"), "the rest stays as installed")
OnSelChanged("item_TaijiMPC_TaijiMPC6", false)
check(not ComponentSelected("TaijiMPC.TaijiMPC6") and ComponentSelected("TaijiMPC.KeelHost"), "client deselected")
OnSelChanged("grp_TaijiMPC", true)
OnSelChanged("grp_TaijiMPC", false)
check(ComponentGroupState("TaijiMPC") == "none", "group deselected")
StartSetup()
for _, res in ipairs(unzipped) do check(res ~= 160 and res ~= 161, "deselected component extracted: " .. res) end
-- An upgrade with either one of the two, or with both.
for _, one in ipairs({{"TaijiMPC.KeelHost"}, {"TaijiMPC.TaijiMPC6"}, {"TaijiMPC.KeelHost", "TaijiMPC.TaijiMPC6"}}) do
    scenario({installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313", table.unpack(one)}})
    check(ComponentGroupState("TaijiMPC") == "all", "upgrade with " .. table.concat(one, ",") .. ": " .. selection())
end
-- With the client alone, TaijiHost6 brings what it needs; deselecting it leaves that selected, as ever.
scenario({installed = {"Common.Runtime", "TaijiMPC.TaijiMPC6"}})
check(selection() == "Common.Runtime,Common.Ident,Common.WinPy313,TaijiMPC.KeelHost,TaijiMPC.TaijiMPC6",
      "upgrade with the client only: " .. selection())
OnSelChanged("item_TaijiMPC_KeelHost", false)
check(selection() == "Common.Runtime,Common.Ident,Common.WinPy313,TaijiMPC.TaijiMPC6", "TaijiHost6 deselected: " .. selection())
-- A silent install without /components keeps its selection: everything on a new machine, only the
-- installed components on any other. /components decides alone, silent or not.
scenario({args = {s = true}, keelhostXml = false})
check(selection() == table.concat(ALL, ","), "silent fresh install: " .. selection())
scenario({installed = MPC5_SITE, args = {s = true}})
check(selection() == "Common.Runtime,Common.Ident,Common.WinPy313,DataService.Client", "silent after TaijiMPC5: " .. selection())
scenario({installed = {"Common.Runtime", "TaijiMPC.TaijiMPC6"}, args = {s = true}})
check(selection() == "Common.Runtime,TaijiMPC.TaijiMPC6", "silent upgrade: " .. selection())
for _, silent in ipairs({false, true}) do
    scenario({installed = MPC5_SITE, args = {s = silent or nil, components = "Tool.RUS"}})
    check(selection() == "Common.Runtime,Tool.RUS", "/components only: " .. selection())
end

-- An installer without WinPy313.7z hides it, and TaijiHost6 cannot be selected on a machine without it.
scenario({missing = {152}})
check(ui.visible["item_Common_WinPy313"] == false and not ComponentSelected("Common.WinPy313"), "hidden")
check(not ComponentSelected("TaijiMPC.KeelHost"), "TaijiHost6 not selectable without Python: " .. selection())
check(SelectComponent("TaijiMPC.KeelHost", true) == false, "TaijiHost6 refused")
-- ... but it can where Python is already installed.
scenario({missing = {152}, installed = {"Common.WinPy313", "TaijiMPC.KeelHost"}})
check(ComponentSelected("TaijiMPC.KeelHost"), "TaijiHost6 with installed Python")

-- An installer without Ident.7z still installs TaijiHost6, on a machine with or without the worker.
scenario({missing = {151}})
check(ui.visible["item_Common_Ident"] == false and not ComponentSelected("Common.Ident")
      and ComponentSelected("TaijiMPC.KeelHost"), "TaijiHost6 without the identification archive: " .. selection())
scenario({missing = {151}, args = {components = "TaijiMPC.KeelHost"},
          files = {ROOT .. "\\Common\\hasp\\haspdinst.exe"}})
check(#errors == 0 and selection() == "Common.Runtime,Common.WinPy313,TaijiMPC.KeelHost",
      "/components without the identification archive: " .. selection())
StartSetup()
check(PostSetup() == true, "TaijiHost6 setup without the identification archive")
check(hasCommand('exec "' .. ROOT .. '\\Common\\hasp\\haspdinst.exe" -install -nomsg'),
      "TaijiHost6 installs the driver without identification")

scenario({missing = {151}, args = {components = "TaijiMPC.KeelHost"},
          absentFiles = {ROOT .. "\\Common\\hasp\\haspdinst.exe"}})
StartSetup()
check(PostSetup() == true and #errors == 0, "an older package without the driver still installs")
check(not hasCommand("haspdinst.exe") and table.concat(logs, "\n"):find("haspdinst.exe", 1, true),
      "missing driver installer is logged and skipped")

scenario({args = {components = "Common.Ident"}, files = {ROOT .. "\\Common\\hasp\\haspdinst.exe"}})
check(selection() == "Common.Runtime,Common.Ident", "identification alone: " .. selection())
StartSetup()
check(PostSetup() == true and hasCommand("haspdinst.exe"), "identification alone installs the driver")

scenario({missing = {151, 170}})
check(ComponentSelected("TaijiMPC.KeelHost") and not ComponentSelected("DataService.Svr"),
      "neither identification nor data server: " .. selection())
scenario({missing = {170}})
check(ComponentSelected("Common.Ident") and ComponentSelected("TaijiMPC.KeelHost")
      and not ComponentSelected("DataService.Svr"), "only the data server missing: " .. selection())
check(ui.visible["item_DataService_Svr"] == false and ComponentSelected("DataService.Client"),
      "the data server is hidden, the client stays: " .. selection())
-- A package that is there but cannot be read is not the same as one left out.
scenario({unreadable = {151}})
check(not ComponentSelected("Common.Ident") and not ComponentSelected("TaijiMPC.KeelHost"),
      "unreadable identification archive: " .. selection())
check(SelectComponent("TaijiMPC.KeelHost", true) == false, "TaijiHost6 refused while identification is unreadable")
-- It is a damaged installer: a silent install fails and names the component.
scenario({unreadable = {151}, args = {s = true}})
StartSetup()
check(failed ~= nil and failed:find("Common.Ident", 1, true) ~= nil and unzipped == nil,
      "silent install fails on an unreadable archive: " .. tostring(failed))
-- Picking other components does not clear it.
scenario({unreadable = {170}, args = {components = "Nonsense"}})
OnSelChanged("item_Tool_RUS", false)
StartSetup()
check(unzipped == nil and errors[#errors]:find("DataService.Svr", 1, true) ~= nil
      and errors[#errors]:find("Nonsense", 1, true) == nil,
      "still refused after a click, the bad argument cleared: " .. tostring(errors[#errors]))
-- An installed component whose archive cannot be read is reported all the same.
scenario({unreadable = {151}, installed = {"Common.Ident"}, args = {s = true}})
StartSetup()
check(failed ~= nil and failed:find("Common.Ident", 1, true) ~= nil and unzipped == nil,
      "installed component with an unreadable archive: " .. tostring(failed))

-- /components: exactly the named groups and items plus what they need and the required runtime.
scenario({args = {components = "TaijiMPC, dataservice.client"}})
check(selection() == "Common.Runtime,Common.Ident,Common.WinPy313,TaijiMPC.KeelHost,TaijiMPC.TaijiMPC6,DataService.Client",
      "/components: " .. selection())
-- Legacy /components=TaijiMPC.HostVM alias maps cleanly onto TaijiMPC.KeelHost (with its deps).
scenario({args = {components = "TaijiMPC.HostVM"}})
check(#errors == 0 and selection() == "Common.Runtime,Common.Ident,Common.WinPy313,TaijiMPC.KeelHost",
      "legacy /components=TaijiMPC.HostVM alias: " .. selection())
-- Case-insensitive alias with missing archive fails cleanly naming TaijiMPC.KeelHost.
scenario({missing = {160}, args = {components = "taijimpc.hostvm", s = true}})
check(#errors == 1 and errors[1]:find("TaijiMPC.KeelHost", 1, true) ~= nil, "legacy alias missing archive reported")
-- An unknown name stops a silent install instead of leaving it waiting.
scenario({args = {components = "TaijiSim.PYSim,Nonsense", s = true}})
check(#errors == 1 and errors[1]:find("Nonsense", 1, true), "unknown name reported")
StartSetup()
check(failed ~= nil and unzipped == nil, "silent install refused")
-- Retired TaijiSim.OPCSim (or OPCSim) prompts the user to use PySim (TaijiSim.PYSim) instead.
scenario({args = {components = "TaijiSim.OPCSim", s = true}})
check(#errors == 1 and errors[1]:find("PySim (TaijiSim.PYSim)", 1, true) ~= nil,
      "retired OPCSim prompts replacement: " .. tostring(errors[1]))
StartSetup()
check(failed ~= nil and failed:find("PySim (TaijiSim.PYSim)", 1, true) ~= nil and unzipped == nil,
      "silent install refused for retired OPCSim")
scenario({args = {components = "OPCSim", s = true}})
check(#errors == 1 and errors[1]:find("PySim (TaijiSim.PYSim)", 1, true) ~= nil,
      "retired OPCSim short name prompts replacement: " .. tostring(errors[1]))
-- A bare runtime is no installation.
scenario({args = {components = "Common.Runtime"}})
StartSetup()
check(unzipped == nil and #errors == 1, "nothing selected refused")

-- StartSetup extracts the selected archives, biggest first, and stops only what they hold open.
scenario({installed = {"Common.Runtime", "Common.WinPy313", "Common.Ident", "TaijiMPC.KeelHost", "TaijiMPC.TaijiMPC6"},
          files = {ROOT .. "\\Common\\hasp\\haspdinst.exe"},
          services = {"TaijiHost6"}, args = {components = "Common.WinPy313,TaijiSim.PYSim"}})
StartSetup()
check(table.concat(unzipped, ",") == "152,181,150", "archives: " .. table.concat(unzipped, ","))
check(hasCommand("service stop TaijiHost6") and not hasCommand("service remove TaijiHost6"), "TaijiHost6 only stopped")
check(hasCommand("stoppath " .. ROOT .. "\\TaiJiPYSim\\pySim.exe") and not hasCommand("kill ")
      and not hasCommand("TaiJiMPC.exe"), "client left running")
-- Progress runs by unpacked bytes over the three archives.
OnUnzipProgress(152, 10, 0, 925 * MB, 491 * MB)
check(ui.percent == 5 + math.floor(87 * 491 / 983), "progress " .. tostring(ui.percent))
OnUnzipProgress(150, 10, 0, 27 * MB, 492 * MB)
check(ui.percent == 92, "progress end " .. tostring(ui.percent))
commands = {}
check(PostSetup() == true, "post setup")
check(hasCommand("service start TaijiHost6") and not hasCommand("service install TaijiHost6"), "TaijiHost6 restarted, not reinstalled")
check(hasCommand("GBDA_Install_Prereq_x86.msi") and not hasCommand("GBDA_Install_Prereq_x64.msi"), "OPC x86 only")
check(not hasCommand("haspdinst.exe") and not hasCommand("shortcut "), "no HASP, no shortcuts")
check(not hasCommand("install_python_env.bat"), "obsolete install_python_env.bat is never run")
local components = registry[("Software\\TaijiControl\\TaiJiMPC6\\Components"):lower()]
check(components["common.winpy313"] and components["taijisim.pysim"] and components["common.runtime"]
      and components["taijimpc.keelhost"] == nil, "components recorded")
local uninstall = registry[("Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\TaiJiMPC6"):lower()]
check(uninstall.uninstallstring == ROOT .. "\\Uninstall\\UnInstall.exe", "uninstaller path")
check(uninstall.displayicon == ROOT .. "\\TaiJiMPC6\\TaiJiMPC.exe", "installed client keeps its icon")

-- Fresh TaijiHost6 install: creates keelhost.xml from keelhost.default.xml, installs & starts TaijiHost6
-- service, never touches HostVM, never calls install_python_env.bat.
scenario({installed = {"TaijiSim.PYSim"}, services = {"TaiJiOPCSim"}, keelhostXml = false,
          args = {components = "TaijiMPC,DataService.Client,TaijiSim.PYSim"}})
files[lower(ROOT .. "\\Common\\hasp\\haspdinst.exe")] = true
files[lower(ROOT .. "\\Uninstall\\UnInstall.exe")] = true
files[lower(ROOT .. "\\TaiJiMPC6\\UnInstall.exe")] = true
files[lower(ROOT .. "\\TaijiHost6\\keelhost.default.xml")] = true
StartSetup()
check(hasCommand("net.exe stop TaiJiOPCSim")
      and hasCommand("stoppath " .. ROOT .. "\\TaiJiPYSim\\opcserver_win_i386\\taiji-opcsim-server.exe")
      and not hasCommand("kill "), "stopped for upgrade")
check(not hasCommand("HostVM"), "fresh install never references HostVM service")
commands = {}
check(PostSetup() == true, "fresh TaijiHost6 post setup")
check(hasCommand("copy " .. ROOT .. "\\TaijiHost6\\keelhost.default.xml -> " .. ROOT .. "\\TaijiHost6\\keelhost.xml"),
      "keelhost.xml created from keelhost.default.xml")
check(hasCommand("TaijiHost6\\TaijiHost.exe\" service install TaijiHost6")
      and hasCommand("TaijiHost6\\TaijiHost.exe\" service start TaijiHost6"), "TaijiHost6 service installed & started")
check(not hasCommand("install_python_env.bat"), "no install_python_env.bat")
check(hasCommand("haspdinst.exe") and hasCommand("shortcut "), "HASP and shortcuts")
check(hasCommand("GBDA_Install_Prereq_x64.msi") and hasCommand("GBDA_Install_Prereq_x86.msi"), "both OPC halves")
check(hasCommand("bat " .. ROOT .. "\\TaiJiDataClient\\install_TaijiDataCollector.bat"), "collector registered")
check(hasCommand("net.exe start TaiJiOPCSim") and not hasCommand("install_taijiopcsim.bat"), "PYSim restarted")
check(not hasCommand("install_TaiJiDataSvc.bat"), "data server untouched")
check(hasCommand("delete " .. ROOT .. "\\TaiJiMPC6\\UnInstall.exe"), "stale uninstaller removed")

check(hasCommand("sc.exe config TaijiHost6 DisplayName= TaijiHost6"), "new service display name")

-- Previous MPC6 releases shipped KeelHost. Copy site data before extraction.
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    serviceSpecs = {KeelHost = {"running", '"' .. ROOT .. '\\KeelHost\\KeelHost.exe" daemon KeelHost'}},
    files = {ROOT .. "\\KeelHost\\KeelHost.exe", ROOT .. "\\KeelHost\\keelhost.xml"},
    dirFiles = {[ROOT .. "\\KeelHost"] = {"KeelHost.exe", "keelhost.xml", "site.py", "custom.pyd", "site.dll"}},
    args = {components = "TaijiMPC.KeelHost"},
})
registry[lower("SYSTEM\\CurrentControlSet\\Services\\KeelHost")].environment =
    {"OTHER=a=b", "KEELHOST_MODULE_PATH=D:\\Site Mods"}
StartSetup()
check(files[lower(ROOT .. "\\TaijiHost6\\custom.pyd")] and files[lower(ROOT .. "\\TaijiHost6\\site.dll")],
      "preserve native extensions")
check(hasCommand("service stop KeelHost") and files[lower(ROOT .. "\\TaijiHost6\\site.py")]
    and not files[lower(ROOT .. "\\TaijiHost6\\KeelHost.exe")], "migrate site data only")
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
check(PostSetup() and hasCommand("service start TaijiHost6") and hasCommand("sc.exe delete KeelHost")
    and files[lower(ROOT .. "\\KeelHost\\keelhost.xml")], "KeelHost registration retired after start")

local migratedEnv = registry[lower("SYSTEM\\CurrentControlSet\\Services\\TaijiHost6")].environment
check(migratedEnv and migratedEnv[1] == "OTHER=a=b" and migratedEnv[2] == "KEELHOST_MODULE_PATH=D:\\Site Mods",
      "preserve the complete service environment")

do
    scenario({installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
        services = {"HostVM"}, files = {ROOT .. "\\HostVM\\HostVM.exe"},
        args = {components = "TaijiMPC.KeelHost"}})
    StartSetup()
    files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
    local execute = installx.ProcessExecute
    installx.ProcessExecute = function(command, ...)
        if command == "sc.exe delete HostVM" then return true end -- command ran, SCM refused deletion
        return execute(command, ...)
    end
    check(PostSetup() == false and files[lower(ROOT .. "\\HostVM\\HostVM.exe")]
        and serviceStates.HostVM == "stopped" and serviceStates.TaijiHost6 == "running",
        "failed deletion leaves the old program and does not restart a competing service")
    installx.ProcessExecute = execute
end

-- Legacy site first upgrade: existing HostVM service (pointing to HostVM\HostVM.exe), HostVM\hostvm.xml,
-- and HostVM\hostvm.d\100-tjsysid.xml. Installer detects it as installed, preserves "HostVM" service
-- name, migrates config & fragments to TaijiHost6\, removes HostVM\HostVM.exe, re-registers "HostVM"
-- pointing to TaijiHost6\TaijiHost.exe, and starts "HostVM".
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    services = {"HostVM"},
    files = {
        ROOT .. "\\HostVM\\HostVM.exe",
        ROOT .. "\\HostVM\\hostctrl.exe",
        ROOT .. "\\HostVM\\hostvm.xml",
        ROOT .. "\\HostVM\\hostvm.d",
        ROOT .. "\\HostVM\\hostvm.d\\100-tjsysid.xml",
        ROOT .. "\\HostVM\\hostvm.d\\200-custom.xml",
    },
    dirFiles = {
        [ROOT .. "\\HostVM\\hostvm.d"] = {"100-tjsysid.xml", "200-custom.xml"},
        [ROOT .. "\\TaijiHost6\\keelhost.d"] = {"100-tjsysid.xml.template"},
    },
})
check(ComponentSelected("TaijiMPC.KeelHost"), "legacy HostVM site auto-selects TaijiMPC.KeelHost on upgrade")
check(ActiveHostServiceName() == "TaijiHost6", "legacy site switches to TaijiHost6")
StartSetup()
check(hasCommand("HostVM\\HostVM.exe\" service stop HostVM"), "stops legacy HostVM service via old binary")
check(hasCommand("stoppath " .. ROOT .. "\\HostVM\\HostVM.exe"), "stops legacy HostVM process by path")
-- Simulate extraction of KeelHost.7z
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
files[lower(ROOT .. "\\TaijiHost6\\keelhost.default.xml")] = true
commands = {}
check(PostSetup() == true, "legacy site migration PostSetup succeeds")
check(hasCommand("copy " .. ROOT .. "\\HostVM\\hostvm.xml -> " .. ROOT .. "\\TaijiHost6\\keelhost.xml"),
      "migrated HostVM\\hostvm.xml -> TaijiHost6\\keelhost.xml")
check(hasCommand("copy " .. ROOT .. "\\HostVM\\hostvm.d\\100-tjsysid.xml -> " .. ROOT .. "\\TaijiHost6\\keelhost.d\\100-tjsysid.xml"),
      "migrated 100-tjsysid.xml fragment")
check(hasCommand("copy " .. ROOT .. "\\HostVM\\hostvm.d\\200-custom.xml -> " .. ROOT .. "\\TaijiHost6\\keelhost.d\\200-custom.xml"),
      "migrated 200-custom.xml fragment")
check(hasCommand("delete " .. ROOT .. "\\HostVM\\HostVM.exe")
      and hasCommand("delete " .. ROOT .. "\\HostVM\\hostctrl.exe"),
      "removed legacy HostVM executables")
check(hasCommand("service install TaijiHost6") and hasCommand("service start TaijiHost6"),
      "registered and started TaijiHost6")
check(firstIndex("service start TaijiHost6") < firstIndex("sc.exe delete HostVM"), "old service removed after start")
check(registry[lower("SYSTEM\\CurrentControlSet\\Services\\TaijiHost6")].imagepath
      == '"' .. ROOT .. '\\TaijiHost6\\TaijiHost.exe" daemon TaijiHost6', "new service ImagePath")
check(hasCommand("regdel Software\\TaijiControl\\TaiJiMPC6\\Components|TaijiMPC.HostVM"),
      "R1-12: legacy Components\\TaijiMPC.HostVM registry key cleaned up")

-- Legacy site config priority: when both HostVM\keelhost.xml and HostVM\hostvm.xml exist,
-- HostVM\keelhost.xml wins; likewise HostVM\keelhost.d\ wins over HostVM\hostvm.d\.
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    services = {"HostVM"},
    files = {
        ROOT .. "\\HostVM\\HostVM.exe",
        ROOT .. "\\HostVM\\keelhost.xml",
        ROOT .. "\\HostVM\\hostvm.xml",
        ROOT .. "\\HostVM\\keelhost.d",
        ROOT .. "\\HostVM\\hostvm.d",
    },
    dirFiles = {
        [ROOT .. "\\HostVM\\keelhost.d"] = {"100-tjsysid.xml"},
        [ROOT .. "\\HostVM\\hostvm.d"] = {"100-tjsysid.xml", "200-extra.xml"},
        [ROOT .. "\\TaijiHost6\\keelhost.d"] = {"100-tjsysid.xml.template"},
    },
})
StartSetup()
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
files[lower(ROOT .. "\\TaijiHost6\\keelhost.default.xml")] = true
commands = {}
check(PostSetup() == true, "priority migration PostSetup succeeds")
check(hasCommand("copy " .. ROOT .. "\\HostVM\\keelhost.xml -> " .. ROOT .. "\\TaijiHost6\\keelhost.xml"),
      "HostVM\\keelhost.xml takes priority over HostVM\\hostvm.xml")
check(hasCommand("copy " .. ROOT .. "\\HostVM\\keelhost.d\\100-tjsysid.xml -> " .. ROOT .. "\\TaijiHost6\\keelhost.d\\100-tjsysid.xml"),
      "HostVM\\keelhost.d\\100-tjsysid.xml takes priority")
check(not hasCommand("copy " .. ROOT .. "\\HostVM\\hostvm.d\\100-tjsysid.xml"),
      "HostVM\\hostvm.d\\100-tjsysid.xml does not overwrite")
check(hasCommand("copy " .. ROOT .. "\\HostVM\\hostvm.d\\200-extra.xml -> " .. ROOT .. "\\TaijiHost6\\keelhost.d\\200-extra.xml"),
      "non-overlapping fragment from HostVM\\hostvm.d migrated too")

-- Second upgrade of an already-migrated legacy site (idempotent!):
-- Service "HostVM" already points to TaijiHost6\TaijiHost.exe, TaijiHost6\keelhost.xml and
-- TaijiHost6\keelhost.d\100-tjsysid.xml exist, while old HostVM\hostvm.xml backup remains on disk.
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313", "TaijiMPC.KeelHost"},
    serviceSpecs = {
        TaijiHost6 = {"running", "\"" .. ROOT .. "\\TaijiHost6\\TaijiHost.exe\" daemon TaijiHost6"},
    },
    files = {
        ROOT .. "\\HostVM\\hostvm.xml",
        ROOT .. "\\HostVM\\hostvm.d",
        ROOT .. "\\TaijiHost6\\keelhost.xml",
        ROOT .. "\\TaijiHost6\\keelhost.default.xml",
    },
    dirFiles = {
        [ROOT .. "\\HostVM\\hostvm.d"] = {"100-old.xml"},
        [ROOT .. "\\TaijiHost6\\keelhost.d"] = {"100-tjsysid.xml", "100-tjsysid.xml.template"},
    },
})
check(ActiveHostServiceName() == "TaijiHost6", "migrated site keeps HostVM service migration on second upgrade")
StartSetup()
check(hasCommand("TaijiHost6\\TaijiHost.exe\" service stop TaijiHost6"), "stops HostVM via TaijiHost.exe")
check(not hasCommand("--stop TaijiHost6"), "no legacy --stop on already-migrated site")
commands = {}
check(PostSetup() == true, "second upgrade PostSetup succeeds")
check(not hasCommand("copy "), "second upgrade never overwrites keelhost.xml or re-copies old fragments")
check(not hasCommand("service remove HostVM") and not hasCommand("service install HostVM"),
      "second upgrade does not recreate already-migrated HostVM service")
check(hasCommand("TaijiHost6\\TaijiHost.exe\" service start TaijiHost6"), "restarts HostVM service")

-- Foreign "HostVM" service (in another directory) or "HostVM5" service must NEVER be claimed or touched.
for _, foreign in ipairs({
    {"HostVM", "\"D:\\Other\\HostVM\\HostVM.exe\" daemon HostVM"},
    {"HostVM5", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
}) do
    scenario({
        keelhostXml = false,
        serviceSpecs = {[foreign[1]] = {"running", foreign[2]}},
        args = {components = "TaijiMPC.KeelHost"},
    })
    check(ActiveHostServiceName() == "TaijiHost6", "foreign/HostVM5 does not hijack service name: " .. foreign[1])
    StartSetup()
    files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
    files[lower(ROOT .. "\\TaijiHost6\\keelhost.default.xml")] = true
    check(not hasCommand("stop " .. foreign[1]) and not hasCommand("remove " .. foreign[1]),
          "foreign/HostVM5 not stopped: " .. foreign[1])
    commands = {}
    check(PostSetup() == true, "post setup with " .. foreign[1])
    check(hasCommand("service install TaijiHost6") and hasCommand("service start TaijiHost6"),
          "installs own TaijiHost6 service alongside " .. foreign[1])
    check(not hasCommand("remove " .. foreign[1]) and not hasCommand("install " .. foreign[1]),
          "foreign/HostVM5 untouched in PostSetup: " .. foreign[1])
end

-- Without the client the finish page offers neither starting it nor autostart, and Add/Remove
-- Programs shows the uninstaller's icon. The data collector only launches DataCollector.py, so
-- it brings WinPy313 along, and PythonEnv is written before its service starts.
scenario({args = {components = "DataService"}})
StartSetup()
check(table.concat(unzipped, ",") == "152,170,150,171", "data service archives: " .. table.concat(unzipped, ","))
commands = {}
check(PostSetup() == true, "post setup 3")
check(ui.visible["runbtn"] == false and ui.selected["runbtn"] == false and ui.visible["pyenvbtn"] ~= false, "finish page")
uninstall = registry[("Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\TaiJiMPC6"):lower()]
check(uninstall.displayicon == ROOT .. "\\Uninstall\\UnInstall.exe", "uninstaller icon")
check(hasCommand("install_TaiJiDataSvc.bat") and not hasCommand("TaijiHost.exe") and not hasCommand("HostVM.exe"), "no host touched")
local function position(pattern)
    for index, command in ipairs(commands) do
        if command:find(pattern, 1, true) then return index end
    end
    return math.huge
end
local pythonEnvAt = position("reg Software\\TaijiControl\\PythonEnv|PythonPath=" .. ROOT .. "\\WinPy313\\python")
check(pythonEnvAt < position("install_TaijiDataCollector.bat"), "PythonEnv before the collector starts")
check(not hasCommand("install_python_env.bat"), "no install_python_env.bat in DataService install")
-- PYSim's pySim.exe is a launcher of pySim.py as well.
scenario({args = {components = "TaijiSim.PYSim"}})
check(selection() == "Common.Runtime,Common.WinPy313,TaijiSim.PYSim", "PYSim needs Python: " .. selection())

-- Upgrading only WinPy313 pauses what loads it: the installed data collector's service and its
-- Python launchers, and pySim.exe. The collector service starts again; PYSim's OPC server does not
-- load Python and keeps running.
scenario({installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client", "TaijiSim.PYSim"},
          services = {"TaiJiDataCollector", "TaiJiOPCSim"}, args = {components = "Common.WinPy313"}})
StartSetup()
check(table.concat(unzipped, ",") == "152,150", "python only: " .. table.concat(unzipped, ","))
check(hasCommand("net.exe stop TaiJiDataCollector") and hasCommand("stoppath " .. ROOT .. "\\TaiJiDataClient\\DataCollector.exe")
      and hasCommand("stoppath " .. ROOT .. "\\TaiJiDataClient\\DataViewer.exe")
      and hasCommand("stoppath " .. ROOT .. "\\TaiJiDataClient\\tsdbAdmin.exe"), "collector paused")
check(hasCommand("stoppath " .. ROOT .. "\\TaiJiPYSim\\pySim.exe") and not hasCommand("net.exe stop TaiJiOPCSim")
      and not hasCommand("taiji-opcsim-server.exe"), "pySim paused, OPC server left running")
check(not hasCommand("kill "), "no process stopped by its bare image name")
commands = {}
check(PostSetup() == true, "post setup python only")
check(hasCommand("net.exe start TaiJiDataCollector") and not hasCommand("install_TaijiDataCollector.bat"), "collector restarted")
check(not hasCommand("net.exe start TaiJiOPCSim"), "OPC server not restarted")
-- A pause restores the state before it: a collector service and a TaijiHost6 an administrator had
-- stopped are not started (their launchers still go, they hold the files).
scenario({installed = {"Common.Runtime", "Common.WinPy313", "Common.Ident", "TaijiMPC.KeelHost", "DataService.Client"},
          stoppedServices = {"TaiJiDataCollector", "TaijiHost6"}, args = {components = "Common.WinPy313"}})
StartSetup()
check(not hasCommand("net.exe stop TaiJiDataCollector") and hasCommand("stoppath " .. ROOT .. "\\TaiJiDataClient\\DataViewer.exe"),
      "stopped collector not stopped again")
commands = {}
check(PostSetup() == true, "post setup with stopped services")
check(not hasCommand("net.exe start TaiJiDataCollector") and not hasCommand("service start TaijiHost6"),
      "stopped services stay stopped")
-- Running ones come back.
scenario({installed = {"Common.Runtime", "Common.WinPy313", "Common.Ident", "TaijiMPC.KeelHost", "DataService.Client"},
          services = {"TaiJiDataCollector", "TaijiHost6"}, args = {components = "Common.WinPy313"}})
StartSetup()
commands = {}
PostSetup()
check(hasCommand("net.exe start TaiJiDataCollector") and hasCommand("service start TaijiHost6"), "running services restarted")
-- Without a WinPy313 upgrade nothing of the collector is touched.
scenario({installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
          services = {"TaiJiDataCollector"}, args = {components = "Tool.RUS"}})
StartSetup()
check(not hasCommand("TaiJiDataCollector") and not hasCommand("DataCollector.exe"), "collector left running")
commands = {}
PostSetup()
check(not hasCommand("TaiJiDataCollector"), "collector not restarted")

-- TaijiHost6 browses the local DA servers through OpcEnum, which only the x86 package installs.
scenario({args = {components = "TaijiMPC.KeelHost"}})
StartSetup()
commands = {}
check(PostSetup() == true, "post setup 4")
check(hasCommand("GBDA_Install_Prereq_x86.msi") and hasCommand("GBDA_Install_Prereq_x64.msi"), "TaijiHost6 gets both OPC halves")

-- An explicitly requested component this installer cannot install fails a silent install
-- instead of being dropped; an installed one stays as it is and counts as satisfied.
scenario({missing = {160}, args = {components = "TaijiMPC.KeelHost,Tool.RUS", s = true}})
check(#errors == 1 and errors[1]:find("TaijiMPC.KeelHost", 1, true) ~= nil, "unavailable reported: " .. tostring(errors[1]))
StartSetup()
check(failed ~= nil and unzipped == nil, "silent install refused for a missing archive")
scenario({missing = {160}, installed = {"Common.WinPy313", "Common.Ident", "TaijiMPC.KeelHost"},
          args = {components = "TaijiMPC.KeelHost,Tool.RUS", s = true}})
check(#errors == 0, "installed TaijiHost6 satisfies the request")
StartSetup()
check(failed == nil and table.concat(unzipped, ",") == "150,190", "kept TaijiHost6: " .. table.concat(unzipped or {}, ","))
-- The same for a dependency: TaijiHost6's Python missing from the installer and from the machine.
scenario({missing = {152}, args = {components = "TaijiMPC.KeelHost", s = true}})
StartSetup()
check(failed ~= nil and unzipped == nil, "unsatisfiable dependency refused")

-- Changing the install path re-checks dependencies: Python and Identification were installed at
-- the old path, so deselecting them kept TaijiHost6; at an empty path TaijiHost6 needs them again.
scenario({installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313", "TaijiMPC.KeelHost"}})
OnSelChanged("item_Common_WinPy313", false)
OnSelChanged("item_Common_Ident", false)
check(ComponentSelected("TaijiMPC.KeelHost") and not ComponentSelected("Common.WinPy313"), "kept by installed deps")
chosenPath = "D:\\Empty"
OnButtonClick("browfilebtn")
check(ComponentSelected("Common.WinPy313") and ComponentSelected("Common.Ident") and ComponentSelected("TaijiMPC.KeelHost"),
      "deps selected again at the new path: " .. selection())
check(ui.text["comphintlab"]:find("TaijiHost6", 1, true) ~= nil, "hint after path change: " .. tostring(ui.text["comphintlab"]))
-- Where the installer lacks WinPy313, TaijiHost6 cannot stay selected at the new path.
scenario({missing = {152}, installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313", "TaijiMPC.KeelHost"}})
check(ComponentSelected("TaijiMPC.KeelHost"), "TaijiHost6 with Python installed at the old path")
OnButtonClick("browfilebtn")
check(not ComponentSelected("TaijiMPC.KeelHost"), "TaijiHost6 dropped at the new path: " .. selection())
check(select(2, ui.text["comphintlab"]:gsub("TaijiHost6", "")) == 1, "told once: " .. ui.text["comphintlab"])
-- The other way round, the new path having Python, TaijiHost6 gets its default, unless the user or
-- /components chose already.
chosenPath = ROOT
for _, case in ipairs({{}, {click = "item_Tool_RUS"}, {args = {components = "Tool.RUS"}}}) do
    scenario({missing = {152}, installed = {"Common.WinPy313"}, args = case.args})
    local there = installed
    installed = {}
    LoadComponents()
    if case.args then ApplyComponentArg(case.args.components) end
    check(not ComponentSelected("TaijiMPC.KeelHost"), "no Python at the old path")
    if case.click then OnSelChanged(case.click, false) end
    installed = there
    OnButtonClick("browfilebtn")
    check(ComponentSelected("TaijiMPC.KeelHost") == (next(case) == nil), "TaijiHost6 at the new path: " .. selection())
end
chosenPath = nil

-- The page is step two: the main page's big button opens it, its own button starts the install,
-- and "Back" returns. The license checkbox gates the first step.
scenario()
OnSelChanged("protcheckbtn", false)
check(ui.enabled["nextbtn"] == false, "license gates the next button")
OnSelChanged("protcheckbtn", true)
OnButtonClick("nextbtn")
check(ui.tab == 2 and ui.visible["sureportlayout"] == false and unzipped == nil, "next shows the component page")
OnButtonClick("compbackbtn")
check(ui.tab == 0 and ui.visible["sureportlayout"] == true, "back returns to the main page")
OnButtonClick("nextbtn")
OnButtonClick("starinstallbtn")
check(unzipped ~= nil and ui.tab == 0 and ui.visible["nextbtn"] == false and ui.visible["installprogress"] == true,
      "install from the page shows the progress on the main page")
-- A start that fails is reported on the page, in red, and the page stays; the next change puts the
-- hint back in its own colour.
scenario({args = {components = "Common.Runtime"}})
OnButtonClick("nextbtn")
OnButtonClick("starinstallbtn")
check(unzipped == nil and ui.tab == 2 and ui.text["comphintlab"] == "请至少选择一个组件"
      and ui.colors["comphintlab"] == 0xFFFF0000, "nothing selected shown on the page")
OnSelChanged("item_Tool_RUS", true)
check(ui.colors["comphintlab"] == 0xFF5DA5FF and ui.text["comphintlab"] ~= "请至少选择一个组件", "hint restored")
scenario()
freeBytes = 50 * MB
OnButtonClick("nextbtn")
OnButtonClick("starinstallbtn")
check(unzipped == nil and ui.text["comphintlab"]:find("安装位置空间不足", 1, true) ~= nil, "space shortage shown on the page")
-- Silent installs never see the page and fail rather than wait.
scenario({args = {s = true}})
freeBytes = 50 * MB
StartSetup()
check(failed ~= nil and failed:find("安装位置空间不足", 1, true) ~= nil and unzipped == nil, "silent space shortage fails")

----------------------------------------------------------------------------------------------------
-- TaijiMPC6 UnInstall dual-name service ownership verification (TaijiHost6 + legacy HostVM)
----------------------------------------------------------------------------------------------------
local function runUninstall(opts)
    installed, missing, args, files, dirFiles = {}, {}, {}, {}, {}
    registry, commands, unzipped, failed, errors, serviceStates = {}, {}, nil, nil, {}, {}
    registry["software\\taijicontrol"] = {installpath = ROOT}
    for name, spec in pairs(opts.serviceSpecs or {}) do
        registerService(name, spec[1], spec[2])
    end
    for _, p in ipairs(opts.files or {}) do
        files[lower(p)] = true
    end
    registry["software\\taijicontrol\\taijimpc6"] = {haspruntime = opts.ownDriver}
    assert(loadfile("projects/TaijiMPC6/UnInstall/res/UnInstall.lua"))()
    OnInitialize()
    return PreSetup()
end

-- Same wrapper, wrong wrapped executable. Refuse both setup and teardown before touching it.
do
    local name = "TaiJiDataCollector"
    local key = lower("SYSTEM\\CurrentControlSet\\Services\\" .. name .. "\\Parameters")
    local opts = {installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
                  services = {name}, args = {components = "DataService.Client"}}
    scenario(opts)
    registry[key].application = "D:\\Other\\DataCollector.exe"
    StartSetup()
    check(not unzipped and not hasCommand("net.exe stop " .. name), "collector Application conflict blocks stop")
    scenario(opts)
    StartSetup()
    registry[key].application = "D:\\Other\\DataCollector.exe"
    check(OnInstallAborted() == false and not hasCommand("net.exe start " .. name),
          "collector Application changed while paused, no restore")
    scenario({installed = opts.installed, stoppedServices = {name}, args = opts.args})
    StartSetup()
    local capture = installx.ProcessCaptureOutput
    installx.ProcessCaptureOutput = function(command, wait)
        if command == "net.exe start " .. name then return 1 end
        return capture(command, wait)
    end
    check(PostSetup() == false, "originally stopped collector failed to start")
    installx.ProcessCaptureOutput = capture
    -- Not configured yet, its program exits and NSSM pauses: stopped for the upgrade like a running
    -- one, and "paused" again after the start is what running means for it.
    scenario(opts)
    serviceStates[name] = "paused"
    StartSetup()
    check(unzipped and hasCommand("net.exe stop " .. name), "paused collector stopped for the upgrade")
    installx.ProcessCaptureOutput = function(command, wait)
        if command ~= "net.exe start " .. name then return capture(command, wait) end
        serviceStates[name] = "paused"
        return 2, "", false, 0, false
    end
    check(PostSetup() ~= false and serviceStates[name] == "paused" and #PendingPausedServices() == 0,
          "unconfigured collector does not fail setup")
    scenario(opts)
    serviceStates[name] = "paused"
    StartSetup()
    installx.ProcessCaptureOutput = function(command, wait)
        if command ~= "net.exe start " .. name then return capture(command, wait) end
        serviceStates[name] = "running"
        return nil, 258
    end
    check(PostSetup() == false, "collector start command timed out")
    installx.ProcessCaptureOutput = capture
    -- The same service paused only for a new WinPy313, or for a setup that is aborted, starts again.
    local execute = installx.ProcessExecute
    for _, finish in ipairs({PostSetup, OnInstallAborted}) do
        scenario({installed = opts.installed, services = {name}, args = {components = "Common.WinPy313"}})
        serviceStates[name] = "paused"
        StartSetup()
        check(serviceStates[name] == "stopped", "paused collector stopped for WinPy313")
        installx.ProcessExecute = function(command, ...)
            local ok = execute(command, ...)
            if command == "net.exe start " .. name then serviceStates[name] = "paused" end
            return ok
        end
        check(finish() ~= false and serviceStates[name] == "paused" and #PendingPausedServices() == 0,
              "paused collector restored")
        installx.ProcessExecute = execute
    end
    local original = RunDataCollectorBatch
    local called = false
    RunDataCollectorBatch = function() called = true return false end
    check(runUninstall({serviceSpecs = {[name] = {"running", '"D:\\Other\\nssm.exe"'}}}) == false
          and not called, "do not run uninstall script for a foreign collector")
    check(runUninstall({serviceSpecs = {[name] = {"running"}}}) == false and called
          and not hasCommand("uninstall_TaiJiDataSvc"), "failed collector removal stops cleanup")
    -- The uninstaller leaves the collector's directory permissions alone: a file an ordinary user
    -- created there would make FilePathSecure refuse and the removal fail.
    RunDataCollectorBatch = function() called = true return true end
    called = false
    check(runUninstall({serviceSpecs = {[name] = {"running"}}}) ~= false and called and not hasCommand("secure "),
          "uninstall does not secure TaiJiDataClient")
    RunDataCollectorBatch = original
end

-- The driver installer is unpacked on every machine, and other software may use the driver. Remove it only
-- when setup put it on a machine that had none, and keep it for a TaijiMPC5 that shares the directory.
do
    local driver, host = ROOT .. "\\Common\\hasp\\haspdinst.exe", ROOT .. "\\TaijiHost6\\TaijiHost.exe"
    for _, case in ipairs({
        {{driver}, false, "simulator only"},
        {{driver, host}, true, "installed by setup", "10.33"},
        {{driver, host}, false, "TaijiHost6, driver was there before"},
        {{driver, ROOT .. "\\Common\\Ident32"}, false, "identification, driver was there before"},
        {{host}, false, "no driver installer", "10.33"},
        {{driver, host, ROOT .. "\\TaijiHost5\\TaijiHost.exe"}, false, "shared with TaijiMPC5", "10.33"},
    }) do
        check(runUninstall({files = case[1], ownDriver = case[4]}) ~= false, "uninstall runs: " .. case[3])
        check(hasCommand('haspdinst.exe" -r -kp -nomsg') == case[2], "driver removal: " .. case[3])
    end
end

-- Uninstalling a fresh TaijiHost6 site removes owned TaijiHost6 service & directory, leaves HostVM5 untouched.
runUninstall({
    serviceSpecs = {
        TaijiHost6 = {"running", "\"" .. ROOT .. "\\TaijiHost6\\TaijiHost.exe\" daemon TaijiHost6"},
        HostVM5 = {"running", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
    },
    files = {ROOT .. "\\TaijiHost6", ROOT .. "\\TaijiHost6\\TaijiHost.exe", ROOT .. "\\HostVM5"},
})
check(hasCommand("TaijiHost6\\TaijiHost.exe\" service stop TaijiHost6")
      and hasCommand("TaijiHost6\\TaijiHost.exe\" service remove TaijiHost6"), "uninstall removes owned TaijiHost6 service")
check(hasCommand("delete " .. ROOT .. "\\TaijiHost6"), "uninstall deletes TaijiHost6 dir")
check(not hasCommand("HostVM5"), "uninstall never touches HostVM5")
check(not hasCommand("kill HostVM.exe") and not hasCommand("kill TaijiHost.exe"), "uninstall never kills by bare name")

-- Uninstalling a migrated legacy site removes owned HostVM service (pointing to KeelHost\KeelHost.exe)
-- and deletes both KeelHost\ and HostVM\.
runUninstall({
    serviceSpecs = {
        HostVM = {"running", "\"" .. ROOT .. "\\KeelHost\\KeelHost.exe\" daemon HostVM"},
    },
    files = {ROOT .. "\\KeelHost", ROOT .. "\\KeelHost\\KeelHost.exe", ROOT .. "\\HostVM"},
})
check(hasCommand("KeelHost\\KeelHost.exe\" service stop HostVM")
      and hasCommand("KeelHost\\KeelHost.exe\" service remove HostVM"), "uninstall removes migrated HostVM service")
check(hasCommand("delete " .. ROOT .. "\\KeelHost") and files[lower(ROOT .. "\\HostVM")],
      "uninstall leaves the legacy data directory")

-- Uninstalling refuses to stop or remove foreign TaijiHost6 / HostVM services belonging to another root.
runUninstall({
    serviceSpecs = {
        TaijiHost6 = {"running", "\"D:\\Other\\TaijiHost6\\TaijiHost.exe\" daemon TaijiHost6"},
        HostVM = {"running", "\"D:\\Other\\HostVM\\HostVM.exe\" daemon HostVM"},
    },
    files = {ROOT .. "\\TaijiHost6"},
})
check(not hasCommand("service stop") and not hasCommand("service remove") and not hasCommand("sc.exe delete"),
      "uninstall never touches foreign TaijiHost6 or HostVM services")

----------------------------------------------------------------------------------------------------
-- Round 1 review coverage (R1-02, R1-06, R1-07, R1-09, R1-11, R1-12)
----------------------------------------------------------------------------------------------------

-- R1-02: Legacy site upgrading via /components=TaijiMPC.HostVM when existing WinPy313 lacks
-- pykeelhost\tj010_start.py MUST automatically force Common.WinPy313 selection!
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    services = {"HostVM"},
    files = {ROOT .. "\\HostVM\\HostVM.exe", ROOT .. "\\HostVM\\hostvm.xml"},
    absentFiles = {ROOT .. "\\WinPy313\\python\\Lib\\site-packages\\pykeelhost\\tj010_start.py"},
    args = {components = "TaijiMPC.HostVM"},
})
check(ComponentSelected("TaijiMPC.KeelHost") and ComponentSelected("Common.WinPy313"),
      "R1-02: legacy WinPy313 without pykeelhost forces Common.WinPy313 when upgrading HostVM")
-- GUI unchecking Common.WinPy313 deselects TaijiMPC.KeelHost when WinPy313 lacks pykeelhost.
OnSelChanged("item_Common_WinPy313", false)
check(not ComponentSelected("TaijiMPC.KeelHost"),
      "R1-02: deselecting WinPy313 drops TaijiHost6 when installed WinPy313 lacks pykeelhost")

-- R2-02: Existing WinPy313 WITHOUT pykeelhost\tj010_start.py and missing WinPy313.7z fails closed;
-- while existing WinPy313 WITH BOTH pykeelhost AND coexisting pyhostvm is accepted (no false reject).
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    missing = {152},
    files = {
        ROOT .. "\\HostVM\\HostVM.exe",
        ROOT .. "\\HostVM\\hostvm.xml",
        ROOT .. "\\WinPy313\\python\\Lib\\site-packages\\pyhostvm",
    },
    absentFiles = {ROOT .. "\\WinPy313\\python\\Lib\\site-packages\\pykeelhost\\tj010_start.py"},
    args = {components = "TaijiMPC.HostVM", s = true},
})
StartSetup()
check(failed ~= nil and unzipped == nil,
      "R2-02: WinPy313 missing pykeelhost with missing WinPy313.7z fails closed")

scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    missing = {152},
    files = {
        ROOT .. "\\HostVM\\HostVM.exe",
        ROOT .. "\\HostVM\\hostvm.xml",
        ROOT .. "\\WinPy313\\python\\Lib\\site-packages\\pyhostvm",
    },
    args = {components = "TaijiMPC.HostVM", s = true},
})
StartSetup()
check(failed == nil and unzipped ~= nil,
      "R2-02: WinPy313 with pykeelhost + coexisting pyhostvm satisfies TaijiHost6 dependency")

-- R1-11: Un-migrated legacy site upgrading ONLY Common.WinPy313 stops & restarts HostVM via
-- HostVM\HostVM.exe (not TaijiHost6\TaijiHost.exe).
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    services = {"HostVM"},
    files = {ROOT .. "\\HostVM\\HostVM.exe", ROOT .. "\\HostVM\\hostvm.xml"},
    args = {components = "Common.WinPy313"},
})
StartSetup()
check(hasCommand("HostVM\\HostVM.exe\" service stop HostVM"), "R1-11: stops legacy HostVM for WinPy313 upgrade")
commands = {}
check(PostSetup() == true, "R1-11: WinPy313-only PostSetup on legacy site succeeds")
check(hasCommand("HostVM\\HostVM.exe\" service start HostVM") and not hasCommand("TaijiHost6\\TaijiHost.exe"),
      "R1-11: restarts legacy HostVM via HostVM\\HostVM.exe")

-- R1-11: Legacy HostVM\ files with NO "HostVM" service registered -> ActiveHostServiceName()=="HostVM"
-- and freshly installs "HostVM" pointing to TaijiHost6\TaijiHost.exe.
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    files = {ROOT .. "\\HostVM\\hostvm.xml", ROOT .. "\\TaijiHost6\\keelhost.default.xml"},
    args = {components = "TaijiMPC.KeelHost"},
})
check(ActiveHostServiceName() == "TaijiHost6", "R1-11: file-only legacy site preserves HostVM service name")
StartSetup()
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
commands = {}
check(PostSetup() == true, "R1-11: file-only legacy site PostSetup succeeds")
check(hasCommand("TaijiHost6\\TaijiHost.exe\" service install TaijiHost6")
      and hasCommand("TaijiHost6\\TaijiHost.exe\" service start TaijiHost6"),
      "R1-11: installs and starts HostVM pointing to TaijiHost.exe")

-- R1-09: Foreign "TaijiHost6" service pointing outside root fails closed in StartSetup() BEFORE
-- securing, stopping, or extracting anything!
scenario({
    keelhostXml = false,
    serviceSpecs = {
        TaijiHost6 = {"running", "\"D:\\Other\\TaijiHost6\\TaijiHost.exe\" daemon TaijiHost6"},
    },
    args = {components = "TaijiMPC.KeelHost", s = true},
})
StartSetup()
check(failed ~= nil and failed:find("TaijiHost6", 1, true) ~= nil and failed:find("D:\\Other\\TaijiHost6\\TaijiHost.exe", 1, true) ~= nil,
      "R1-09: foreign TaijiHost6 service fails closed: " .. tostring(failed))
check(unzipped == nil and not hasCommand("secure ") and not hasCommand("service stop"),
      "R1-09: foreign TaijiHost6 aborts before securing, stopping, or extracting")

-- R1-06: Service reconfiguration (sc.exe config) failure / read-back mismatch fails PostSetup closed!
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    services = {"HostVM"},
    failServiceConfig = true,
    files = {ROOT .. "\\HostVM\\HostVM.exe", ROOT .. "\\HostVM\\hostvm.xml"},
    args = {components = "TaijiMPC.KeelHost"},
})
StartSetup()
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
commands = {}
check(PostSetup() == false and #errors > 0 and errors[#errors]:find("TaijiHost6", 1, true) ~= nil,
      "R1-06: new service read-back failure fails PostSetup closed")
check(not hasCommand("TaijiHost.exe\" service start HostVM"), "R1-06: does not start TaijiHost.exe after failed reconfigure")
check(hasCommand('"' .. ROOT .. '\\HostVM\\HostVM.exe" service start HostVM') and serviceStates["HostVM"] == "running"
      and not hasCommand("delete " .. ROOT .. "\\HostVM\\HostVM.exe") and #PendingPausedServices() == 0,
      "R1-06: the paused HostVM.exe service, still registered as it was, runs again")

-- R1-06: Fresh service install failure (ImagePath missing on read-back) also fails PostSetup closed!
scenario({
    keelhostXml = false,
    failServiceConfig = true,
    files = {ROOT .. "\\TaijiHost6\\keelhost.default.xml"},
    args = {components = "TaijiMPC.KeelHost"},
})
StartSetup()
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
commands = {}
check(PostSetup() == false and #errors > 0 and errors[#errors]:find("TaijiHost6", 1, true) ~= nil,
      "R1-06: fresh service install read-back failure fails PostSetup closed")
check(not hasCommand("service start TaijiHost6"), "R1-06: does not start service after failed install")

-- R1-07: Legacy HostVM\hostvm.xml with relative projects_dir/metadb_path backs up subvm.db and
-- rewrites relative attributes to ../HostVM/... on migration; plus end-to-end PostSetup clears
-- explicitly-present forbidden entries under TaijiHost6\ (moving hostvm.xml/hostvm.d to backup).
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    services = {"HostVM"},
    files = {
        ROOT .. "\\HostVM\\HostVM.exe",
        ROOT .. "\\HostVM\\projects\\subvm.db",
        ROOT .. "\\TaijiHost6\\hostvm.xml",
        ROOT .. "\\TaijiHost6\\keelhost.d\\100-tjsysid.xml.template",
        ROOT .. "\\TaijiHost6\\hostvm.d",
        ROOT .. "\\TaijiHost6\\HostVM.exe",
        ROOT .. "\\TaijiHost6\\hostctrl.exe",
    },
    fileText = {
        [ROOT .. "\\HostVM\\hostvm.xml"] =
            '<hostvm>\n  <hostvm_info projects_dir="projects" metadb_path="projects/subvm.db" module_dir="custom_mods" />\n</hostvm>\n',
    },
    args = {components = "TaijiMPC.KeelHost"},
})
StartSetup()
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
commands = {}
check(PostSetup() == true, "R1-07: relative-path migration & forbidden cleanup PostSetup succeeds")
check(hasCommand("copy " .. ROOT .. "\\HostVM\\projects\\subvm.db -> " .. ROOT .. "\\HostVM\\projects\\subvm.db.pre-keelhost.bak"),
      "R1-07: backed up legacy subvm.db before migration")
local migratedXml = fileText[lower(ROOT .. "\\TaijiHost6\\keelhost.xml")]
check(migratedXml ~= nil
      and migratedXml:find('projects_dir="../HostVM/projects"', 1, true) ~= nil
      and migratedXml:find('metadb_path="../HostVM/projects/subvm.db"', 1, true) ~= nil
      and migratedXml:find('module_dir="../HostVM/custom_mods"', 1, true) ~= nil,
      "R1-07: rewrote HostVM-relative attributes to ../HostVM/...: " .. tostring(migratedXml))
check(hasCommand("move " .. ROOT .. "\\TaijiHost6\\hostvm.xml -> " .. ROOT .. "\\TaijiHost6\\legacy-backup-hostvm.xml")
      and hasCommand("move " .. ROOT .. "\\TaijiHost6\\hostvm.d -> " .. ROOT .. "\\TaijiHost6\\legacy-backup-hostvm.d")
      and hasCommand("delete " .. ROOT .. "\\TaijiHost6\\HostVM.exe")
      and hasCommand("delete " .. ROOT .. "\\TaijiHost6\\hostctrl.exe"),
      "R1-11: end-to-end PostSetup backs up stray hostvm.xml/hostvm.d and deletes stray binaries in TaijiHost6\\")

----------------------------------------------------------------------------------------------------
-- Round 2 review coverage (R2-02, R2-03, R2-04, R2-05, R2-06)
----------------------------------------------------------------------------------------------------

-- R2-04: module_dir variants with trailing slashes ("modules/", "modules\\", "./modules/", "./modules\\")
-- MUST NOT be rewritten to ../HostVM/modules/ (which would shadow new TaijiHost6\modules\*).
for _, modVal in ipairs({"modules", "modules/", "modules\\", "./modules/", "./modules\\"}) do
    scenario({
        installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
        keelhostXml = false,
        services = {"HostVM"},
        files = {ROOT .. "\\HostVM\\HostVM.exe"},
        fileText = {
            [ROOT .. "\\HostVM\\hostvm.xml"] =
                '<hostvm>\n  <hostvm_info projects_dir="../TaiJiMPC_Projects" module_dir="' .. modVal .. '" />\n</hostvm>\n',
        },
        args = {components = "TaijiMPC.KeelHost"},
    })
    StartSetup()
    files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
    commands = {}
    check(PostSetup() == true, "R2-04: PostSetup succeeds for module_dir=" .. modVal)
    local xmlOut = fileText[lower(ROOT .. "\\TaijiHost6\\keelhost.xml")]
    check(xmlOut ~= nil and xmlOut:find("../HostVM/modules", 1, true) == nil,
          "R2-04: module_dir=" .. modVal .. " kept pointing to new TaijiHost6\\modules: " .. tostring(xmlOut))
end

-- R2-05: Main config migration interrupted mid-way leaves .keelhost-migration.pending on disk;
-- retrying resumes, atomically rewrites relative paths, migrates companion scripts + fragments,
-- clears .keelhost-migration.pending, and succeeds!
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    services = {"HostVM"},
    failWritePath = ROOT .. "\\TaijiHost6\\keelhost.xml",
    files = {
        ROOT .. "\\HostVM",
        ROOT .. "\\HostVM\\HostVM.exe",
        ROOT .. "\\HostVM\\start_hostpy.py",
        ROOT .. "\\HostVM\\py_file_monitor.py",
        ROOT .. "\\HostVM\\mcp_launcher.py",
        ROOT .. "\\HostVM\\hostvm.d",
        ROOT .. "\\HostVM\\hostvm.d\\120-hostpy.xml",
    },
    fileText = {
        [ROOT .. "\\HostVM\\hostvm.xml"] =
            '<hostvm>\n  <hostvm_info projects_dir="projects" metadb_path="projects/subvm.db" />\n</hostvm>\n',
        [ROOT .. "\\HostVM\\start_hostpy.py"] = "import py_file_monitor\nimport mcp_launcher\n",
        [ROOT .. "\\HostVM\\py_file_monitor.py"] = "def start_monitoring(): pass\n",
        [ROOT .. "\\HostVM\\mcp_launcher.py"] = "def launch(): pass\n",
    },
    dirFiles = {
        [ROOT .. "\\HostVM"] = {"start_hostpy.py", "py_file_monitor.py", "mcp_launcher.py"},
        [ROOT .. "\\HostVM\\hostvm.d"] = {"120-hostpy.xml"},
        [ROOT .. "\\TaijiHost6\\keelhost.d"] = {"100-tjsysid.xml.template"},
    },
    pyVmPaths = {
        [ROOT .. "\\TaijiHost6\\keelhost.d\\120-hostpy.xml"] = {"start_hostpy.py"},
    },
    args = {components = "TaijiMPC.KeelHost"},
})
StartSetup()
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
local pendingMarker = lower(ROOT .. "\\TaijiHost6\\keelhost.d\\.keelhost-migration.pending")
check(PostSetup() == false, "R2-05: mid-migration main config write failure aborts PostSetup")
check(files[pendingMarker] == true, "R2-05: .keelhost-migration.pending retained on interrupted main config migration")
check(not files[lower(ROOT .. "\\TaijiHost6\\keelhost.xml")], "R2-05: failed atomic write leaves no broken keelhost.xml")
-- Also test resume when an earlier crash left an UN-REWRITTEN keelhost.xml on disk alongside pending marker:
files[lower(ROOT .. "\\TaijiHost6\\keelhost.xml")] = true
fileText[lower(ROOT .. "\\TaijiHost6\\keelhost.xml")] =
    '<hostvm>\n  <hostvm_info projects_dir="projects" metadb_path="projects/subvm.db" />\n</hostvm>\n'
failWritePath = nil
commands = {}
check(PostSetup() == true, "R2-05: retry with pending marker finishes rewriting, scripts, and fragments")
check(not files[pendingMarker], "R2-05: .keelhost-migration.pending removed after full completion")
local resumedXml = fileText[lower(ROOT .. "\\TaijiHost6\\keelhost.xml")]
check(resumedXml ~= nil and resumedXml:find('projects_dir="../HostVM/projects"', 1, true) ~= nil,
      "R2-05: resumed migration rewrote un-rewritten keelhost.xml: " .. tostring(resumedXml))
check(files[lower(ROOT .. "\\TaijiHost6\\start_hostpy.py")] == true
      and files[lower(ROOT .. "\\TaijiHost6\\py_file_monitor.py")] == true
      and files[lower(ROOT .. "\\TaijiHost6\\mcp_launcher.py")] == true,
      "R2-03 + R2-05: resumed migration copied start_hostpy.py and sibling modules py_file_monitor.py & mcp_launcher.py")
check(files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\120-hostpy.xml")] == true,
      "R2-05: resumed migration copied legacy fragment 120-hostpy.xml")

-- R2-02 coexistence (TaijiMPC6 + un-upgraded HostVM5): preserves pyhostvm & dist-info and displays
-- visible notice on errortiplab!
local sitePkgs = ROOT .. "\\WinPy313\\python\\Lib\\site-packages"
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    services = {"HostVM"},
    files = {
        ROOT .. "\\HostVM\\HostVM.exe",
        ROOT .. "\\HostVM\\hostvm.xml",
        ROOT .. "\\HostVM5\\HostVM.exe",
        sitePkgs .. "\\pyhostvm",
        sitePkgs .. "\\pyhostvm-1.2.3.dist-info",
    },
    dirSubdirs = {
        [sitePkgs] = {"pyhostvm", "pyhostvm-1.2.3.dist-info", "pykeelhost"},
    },
    args = {components = "TaijiMPC.KeelHost,Common.WinPy313"},
})
StartSetup()
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
commands = {}
check(PostSetup() == true, "R2-02: TaijiMPC6 upgrade alongside un-upgraded HostVM5 succeeds")
check(files[lower(sitePkgs .. "\\pyhostvm")] == true
      and files[lower(sitePkgs .. "\\pyhostvm-1.2.3.dist-info")] == true,
      "R2-02: pyhostvm and dist-info preserved while legacy HostVM5\\HostVM.exe exists")
check(ui.visible["errortiplab"] == true and ui.text["errortiplab"]:find("pyhostvm", 1, true) ~= nil,
      "R2-02: coexistence retention notice shown prominently on completion screen")

-- R2-02 clean site (HostVM5 already upgraded to TaijiHost.exe, no migrated script imports pyhostvm):
-- deletes pyhostvm + dist-info + .pth together when WinPy313 is part of the run!
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    services = {"HostVM"},
    serviceSpecs = {
        HostVM5 = {"running", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
    },
    files = {
        ROOT .. "\\HostVM\\HostVM.exe",
        ROOT .. "\\HostVM\\hostvm.xml",
        ROOT .. "\\HostVM5\\KeelHost.exe",
        sitePkgs .. "\\pyhostvm",
        sitePkgs .. "\\pyhostvm-1.2.3.dist-info",
        sitePkgs .. "\\pyhostvm.pth",
    },
    dirSubdirs = {
        [sitePkgs] = {"pyhostvm", "pyhostvm-1.2.3.dist-info", "pykeelhost"},
    },
    dirFiles = {
        [sitePkgs] = {"pyhostvm.pth"},
    },
    args = {components = "TaijiMPC.KeelHost,Common.WinPy313"},
})
StartSetup()
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
commands = {}
check(PostSetup() == true, "R2-02: clean TaijiMPC6 upgrade with upgraded HostVM5 succeeds")
check(not files[lower(sitePkgs .. "\\pyhostvm")]
      and not files[lower(sitePkgs .. "\\pyhostvm-1.2.3.dist-info")]
      and not files[lower(sitePkgs .. "\\pyhostvm.pth")],
      "R2-02: pyhostvm, dist-info, and .pth all removed when no legacy consumer remains")

-- R2-02 + R2-03: Migrated custom script importing pyhostvm keeps pyhostvm AND displays warning banner!
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    services = {"HostVM"},
    files = {
        ROOT .. "\\HostVM",
        ROOT .. "\\HostVM\\HostVM.exe",
        ROOT .. "\\HostVM\\hostvm.xml",
        ROOT .. "\\HostVM\\start_legacy_worker.py",
        sitePkgs .. "\\pyhostvm",
    },
    fileText = {
        [ROOT .. "\\HostVM\\start_legacy_worker.py"] = "from pyhostvm import tj010_start\n",
    },
    dirFiles = {
        [ROOT .. "\\HostVM"] = {"start_legacy_worker.py"},
    },
    dirSubdirs = {
        [sitePkgs] = {"pyhostvm", "pykeelhost"},
    },
    args = {components = "TaijiMPC.KeelHost"},
})
StartSetup()
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
commands = {}
check(PostSetup() == true, "R2-02+R2-03: upgrade with migrated pyhostvm script succeeds")
check(files[lower(ROOT .. "\\TaijiHost6\\start_legacy_worker.py")] == true, "R2-03: custom script migrated")
check(files[lower(sitePkgs .. "\\pyhostvm")] == true, "R2-02: pyhostvm kept because migrated script still imports it")
check(ui.visible["errortiplab"] == true
      and ui.text["errortiplab"]:find("start_legacy_worker.py", 1, true) ~= nil,
      "R2-03: prominent migration warning banner shown on completion page")

----------------------------------------------------------------------------------------------------
-- Round 3 review coverage (R3-01, R3-02)
----------------------------------------------------------------------------------------------------

-- R3-01: Real upstream official start_tjmpc6.py content (error string mentions "legacy pyhostvm")
-- must NOT trigger false positives, while real static/dynamic imports MUST be detected.
local OFFICIAL_START_TJMPC6 = [[
# TaijiMPC controller entrypoint
import os, sys, numpy, scipy, zce

try:
    from pykeelhost import tj010_start
except ModuleNotFoundError as exc:
    if exc.name != "pykeelhost":
        raise
    raise ImportError(
        "pykeelhost is required (legacy pyhostvm is no longer supported); "
        "install pykeelhost via pip (see UPGRADING.md)."
    ) from exc

tj010_start.RegistMeta()
]]
check(ScriptImportsPyHostVM(OFFICIAL_START_TJMPC6) == false, "R3-01: official start_tjmpc6.py must not match pyhostvm import")
check(ScriptImportsPyHostVM("\239\187\191" .. OFFICIAL_START_TJMPC6) == false,
      "R4-01: BOM-prefixed official start_tjmpc6.py must not match pyhostvm import")
check(ScriptImportsPyHostVM('# import pyhostvm\n"""from pyhostvm import x"""\nimport my_pyhostvm\n') == false,
      "R3-01: comments, docstrings, and unrelated module names must not match")
check(ScriptImportsPyHostVM('msg = "import_module(\'pyhostvm\')"\n') == false,
      "R4-01: string literal mentioning import_module must not false-trigger")
for _, snippet in ipairs({
    "import pyhostvm\n",
    "import os, pyhostvm as ph\n",
    "import pyhostvm.tj010_start\n",
    "    from pyhostvm import tj010_start\n",
    "from pyhostvm.sub import helper\n",
    'm = importlib.import_module("pyhostvm")\n',
    "m = importlib.import_module('pyhostvm.tj010_start')\n",
    'm = __import__("pyhostvm")\n',
    "m = __import__('pyhostvm.foo')\n",
    -- R4-01 edge cases: UTF-8 BOM, single-line compound statements, backslash continuations,
    -- triple quotes inside normal strings, and comment with unclosed quote before import.
    "\239\187\191from pyhostvm import tj010_start\n",
    "\239\187\191import pyhostvm\n",
    "try: from pyhostvm import x\nexcept ImportError: pass\n",
    "if True: import pyhostvm\n",
    "from \\\n    pyhostvm import x\n",
    'Q = "\'\'\'"\nfrom pyhostvm import tj010_start\n',
    "Q = '\"\"\"'\nimport pyhostvm\n",
    'a = "\\\\"\nfrom pyhostvm import x\n',
    '# "unclosed quote in comment\nfrom pyhostvm import x\n',
}) do
    check(ScriptImportsPyHostVM(snippet) == true, "R3-01/R4-01: real pyhostvm import must match: " .. snippet)
end

-- R3-01 end-to-end: Clean TaijiMPC6 upgrade with real official TaijiHost6\start_tjmpc6.py cleans
-- pyhostvm + dist-info and shows NO false warning banner on completion page.
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    services = {"HostVM"},
    files = {
        ROOT .. "\\HostVM\\HostVM.exe",
        ROOT .. "\\HostVM\\hostvm.xml",
        ROOT .. "\\TaijiHost6",
        ROOT .. "\\TaijiHost6\\start_tjmpc6.py",
        sitePkgs .. "\\pyhostvm",
        sitePkgs .. "\\pyhostvm-1.2.3.dist-info",
    },
    fileText = {
        [ROOT .. "\\TaijiHost6\\start_tjmpc6.py"] = OFFICIAL_START_TJMPC6,
    },
    dirFiles = {
        [ROOT .. "\\TaijiHost6"] = {"start_tjmpc6.py"},
    },
    dirSubdirs = {
        [sitePkgs] = {"pyhostvm", "pyhostvm-1.2.3.dist-info", "pykeelhost"},
    },
    args = {components = "TaijiMPC.KeelHost,Common.WinPy313"},
})
StartSetup()
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
commands = {}
check(PostSetup() == true, "R3-01: upgrade with official start_tjmpc6.py succeeds")
check(not files[lower(sitePkgs .. "\\pyhostvm")]
      and not files[lower(sitePkgs .. "\\pyhostvm-1.2.3.dist-info")],
      "R3-01: official start_tjmpc6.py does not block pyhostvm cleanup")
check(ui.visible["errortiplab"] ~= true, "R3-01: no false warning banner for official start_tjmpc6.py")

-- R3-01 end-to-end: TaijiMPC6 also scans HostVM5\*.py so a legacy script still importing pyhostvm
-- inside HostVM5\ preserves shared pyhostvm (aligning with INSTALL_ARCH.md and PR contract).
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    services = {"HostVM"},
    serviceSpecs = {
        HostVM5 = {"running", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
    },
    files = {
        ROOT .. "\\HostVM\\HostVM.exe",
        ROOT .. "\\HostVM\\hostvm.xml",
        ROOT .. "\\HostVM5",
        ROOT .. "\\HostVM5\\KeelHost.exe",
        ROOT .. "\\HostVM5\\start_tjmpc5.py",
        sitePkgs .. "\\pyhostvm",
    },
    fileText = {
        [ROOT .. "\\HostVM5\\start_tjmpc5.py"] = "from pyhostvm import tj010_start\ntj010_start.RegistMeta()\n",
    },
    dirFiles = {
        [ROOT .. "\\HostVM5"] = {"start_tjmpc5.py"},
    },
    dirSubdirs = {
        [sitePkgs] = {"pyhostvm", "pykeelhost"},
    },
    args = {components = "TaijiMPC.KeelHost"},
})
StartSetup()
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
commands = {}
check(PostSetup() == true, "R3-01: upgrade alongside HostVM5 script importing pyhostvm succeeds")
check(files[lower(sitePkgs .. "\\pyhostvm")] == true,
      "R3-01: TaijiMPC6 preserves pyhostvm when HostVM5\\*.py still imports pyhostvm")

-- R3-02: No-rewrite legacy main config migration STILL writes TaijiHost6\keelhost.xml atomically via
-- FileWriteText (never non-atomic FilePathCopy), and validates XML via XmlLite.
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    services = {"HostVM"},
    files = {ROOT .. "\\HostVM\\HostVM.exe"},
    fileText = {
        [ROOT .. "\\HostVM\\hostvm.xml"] =
            '<hostvm_server>\n  <hostvm_info projects_dir="../TaiJiMPC_Projects" metadb_path="../TaiJiMPC_Projects/subvm.db" />\n</hostvm_server>\n',
    },
    args = {components = "TaijiMPC.KeelHost"},
})
StartSetup()
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
commands = {}
check(PostSetup() == true, "R3-02: no-rewrite migration succeeds")
check(hasCommand("write " .. ROOT .. "\\TaijiHost6\\keelhost.xml"),
      "R3-02: no-rewrite main config written atomically via FileWriteText")
check(not hasCommand("copy " .. ROOT .. "\\HostVM\\hostvm.xml -> " .. ROOT .. "\\TaijiHost6\\keelhost.xml"),
      "R3-02: no-rewrite main config does not use non-atomic FilePathCopy")

-- R3-02: Resuming migration when TaijiHost6\keelhost.xml is truncated/malformed alongside
-- .keelhost-migration.pending deletes the broken file, re-migrates cleanly from HostVM\hostvm.xml
-- via atomic FileWriteText, clears the pending marker, and succeeds!
local validLegacyXml =
    '<hostvm_server>\n  <hostvm_info projects_dir="../TaiJiMPC_Projects" metadb_path="../TaiJiMPC_Projects/subvm.db" />\n</hostvm_server>\n'
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    services = {"HostVM"},
    files = {
        ROOT .. "\\HostVM\\HostVM.exe",
        ROOT .. "\\TaijiHost6\\keelhost.d\\.keelhost-migration.pending",
    },
    fileText = {
        [ROOT .. "\\HostVM\\hostvm.xml"] = validLegacyXml,
        [ROOT .. "\\TaijiHost6\\keelhost.xml"] = "<hostvm_server><hostvm_in",
    },
    args = {components = "TaijiMPC.KeelHost"},
})
StartSetup()
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
commands = {}
check(PostSetup() == true, "R3-02: resume recovers truncated keelhost.xml from legacy HostVM\\hostvm.xml")
check(hasCommand("delete " .. ROOT .. "\\TaijiHost6\\keelhost.xml"),
      "R3-02: deleted truncated keelhost.xml before re-migrating")
check(hasCommand("write " .. ROOT .. "\\TaijiHost6\\keelhost.xml"),
      "R3-02: rewrote keelhost.xml atomically on resume")
check(fileText[lower(ROOT .. "\\TaijiHost6\\keelhost.xml")] == validLegacyXml,
      "R3-02: recovered keelhost.xml matches full valid legacy config")
check(not files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\.keelhost-migration.pending")],
      "R3-02: pending marker cleared after successful recovery")

----------------------------------------------------------------------------------------------------
-- UX / Async / Language unification / Coexisting HostVM5 WinPy313 pause-resume regression tests
----------------------------------------------------------------------------------------------------

-- Upgrading an ALREADY-INSTALLED shared WinPy313 pauses a running coexisting TaijiHost5 service under
-- the same install root via SCM and restarts it in PostSetup (verifying state, without touching its config).
scenario({
    installed = {"Common.Runtime", "Common.WinPy313"},
    serviceSpecs = {
        TaijiHost5 = {"running", "\"" .. ROOT .. "\\TaijiHost5\\TaijiHost.exe\" daemon TaijiHost5"},
    },
    files = {ROOT .. "\\TaijiHost5\\TaijiHost.exe"},
    args = {components = "Common.WinPy313"},
})
StartSetup()
check(hasCommand("net.exe stop TaijiHost5"),
      "upgrading existing WinPy313 pauses running coexisting TaijiHost5 via SCM")
check(not hasCommand("service remove TaijiHost5") and not hasCommand("sc.exe config TaijiHost5"),
      "coexisting TaijiHost5 is never removed or reconfigured")
commands = {}
check(PostSetup() == true, "PostSetup succeeds after pausing TaijiHost5")
check(hasCommand("net.exe start TaijiHost5"),
      "PostSetup restarts paused coexisting TaijiHost5 via SCM")
check(serviceStates["TaijiHost5"] == "running", "TaijiHost5 verified running after PostSetup")

-- Upgrading an ALREADY-INSTALLED shared WinPy313 pauses a running coexisting HostVM5 service under
-- the same install root via SCM and restarts it in PostSetup (verifying state, without touching its config).
scenario({
    installed = {"Common.Runtime", "Common.WinPy313"},
    serviceSpecs = {
        HostVM5 = {"running", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
    },
    files = {ROOT .. "\\HostVM5\\KeelHost.exe"},
    args = {components = "Common.WinPy313"},
})
StartSetup()
check(hasCommand("net.exe stop HostVM5"),
      "upgrading existing WinPy313 pauses running coexisting HostVM5 via SCM")
check(not hasCommand("service remove HostVM5") and not hasCommand("sc.exe config HostVM5"),
      "coexisting HostVM5 is never removed or reconfigured")
commands = {}
check(PostSetup() == true, "PostSetup succeeds after pausing HostVM5")
check(hasCommand("net.exe start HostVM5"),
      "PostSetup restarts paused coexisting HostVM5 via SCM")
check(serviceStates["HostVM5"] == "running", "HostVM5 verified running after PostSetup")

-- P1 #4: If SCM fails to restart paused HostVM5, PostSetup fails closed and reports an error.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313"},
    serviceSpecs = {
        HostVM5 = {"running", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
    },
    files = {ROOT .. "\\HostVM5\\KeelHost.exe"},
    failStartService = "HostVM5",
    args = {components = "Common.WinPy313"},
})
StartSetup()
commands = {}
check(PostSetup() == false and #errors > 0 and errors[#errors]:find("HostVM5", 1, true) ~= nil,
      "PostSetup reports error when paused HostVM5 fails to restart")

-- P1 #4: Extraction failure / cancel invokes OnInstallAborted() and restores paused HostVM5 (idempotent).
scenario({
    installed = {"Common.Runtime", "Common.WinPy313"},
    serviceSpecs = {
        HostVM5 = {"running", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
    },
    files = {ROOT .. "\\HostVM5\\KeelHost.exe"},
    args = {components = "Common.WinPy313"},
})
StartSetup()
check(serviceStates["HostVM5"] == "stopped", "HostVM5 paused before extraction")
commands = {}
OnInstallAborted()
check(hasCommand("net.exe start HostVM5") and serviceStates["HostVM5"] == "running",
      "OnInstallAborted restores paused HostVM5 after extraction failure/cancel")
commands = {}
OnInstallAborted()
check(not hasCommand("net.exe start HostVM5"), "OnInstallAborted is idempotent")

-- P1 #4: PostSetup early failure (e.g. incomplete fragments pending marker) still restores paused HostVM5!
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    serviceSpecs = {
        HostVM5 = {"running", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
    },
    files = {
        ROOT .. "\\HostVM5\\KeelHost.exe",
        ROOT .. "\\TaijiHost6\\keelhost.d\\.keelhost-fragments.pending",
    },
    args = {components = "TaijiMPC.KeelHost,Common.WinPy313"},
})
StartSetup()
check(serviceStates["HostVM5"] == "stopped", "HostVM5 paused for WinPy313+TaijiHost6 upgrade")
commands = {}
check(PostSetup() == false, "PostSetup fails early on incomplete fragments pending marker")
check(hasCommand("net.exe start HostVM5") and serviceStates["HostVM5"] == "running",
      "PostSetup early failure restores paused HostVM5")

-- P1 #4: Identity verification refuses to start HostVM5 if its ImagePath moved outside HostVM5\.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313"},
    serviceSpecs = {
        HostVM5 = {"running", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
    },
    files = {ROOT .. "\\HostVM5\\KeelHost.exe"},
    args = {components = "Common.WinPy313"},
})
StartSetup()
registry[lower("SYSTEM\\CurrentControlSet\\Services\\HostVM5")].imagepath = "\"D:\\Other\\HostVM5\\KeelHost.exe\" daemon HostVM5"
commands = {}
OnInstallAborted()
check(not hasCommand("net.exe start HostVM5"), "refuses to start HostVM5 whose ImagePath changed")

-- P1 #3: FilePathUnzip failure inside PrepareInstall restores paused HostVM5, sets error, returns false.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313"},
    serviceSpecs = {
        HostVM5 = {"running", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
    },
    files = {ROOT .. "\\HostVM5\\KeelHost.exe"},
    failUnzip = true,
    args = {components = "Common.WinPy313"},
})
StartSetup()
check(unzipped == nil and #errors > 0 and hasCommand("net.exe start HostVM5") and serviceStates["HostVM5"] == "running",
      "PrepareInstall FilePathUnzip failure restores HostVM5 and reports error")
check(ui.enabled["closebtn"] == true, "closebtn re-enabled after synchronous PrepareInstall failure")

-- P1 #3: Sync fallback when RunAsyncPrepare returns false propagates PrepareInstall failure to SetupFailed.
do
    local origRunAsync = installx.RunAsyncPrepare
    installx.RunAsyncPrepare = function() return false end
    scenario({
        installed = {"Common.Runtime", "Common.WinPy313"},
        failUnzip = true,
        args = {components = "Common.WinPy313"},
    })
    StartSetup()
    check(failed ~= nil, "sync fallback invokes SetupFailed on PrepareInstall failure")
    installx.RunAsyncPrepare = origRunAsync
end

-- If coexisting HostVM5 was stopped before upgrading WinPy313, it stays stopped afterwards.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313"},
    serviceSpecs = {
        HostVM5 = {"stopped", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
    },
    files = {ROOT .. "\\HostVM5\\KeelHost.exe"},
    args = {components = "Common.WinPy313"},
})
StartSetup()
check(not hasCommand("stop HostVM5"), "stopped coexisting HostVM5 is not stopped")
commands = {}
check(PostSetup() == true and not hasCommand("start HostVM5"), "stopped coexisting HostVM5 stays stopped")

-- P1 #5: Upgrading TaijiHost6 alone (Common.WinPy313 NOT selected) neither secures WinPy313 nor
-- deletes files in WinPy313\site-packages; installing TaijiHost6 without client neither secures
-- TaijiMPC6 nor deletes TaiJiMPC6\UnInstall.exe.
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313", "TaijiMPC.TaijiMPC6"},
    keelhostXml = false,
    services = {"HostVM"},
    files = {
        ROOT .. "\\HostVM\\HostVM.exe",
        ROOT .. "\\HostVM\\hostvm.xml",
        ROOT .. "\\Uninstall\\UnInstall.exe",
        ROOT .. "\\TaiJiMPC6\\UnInstall.exe",
        sitePkgs .. "\\pyhostvm",
        sitePkgs .. "\\pyhostvm-1.2.3.dist-info",
    },
    dirSubdirs = {
        [sitePkgs] = {"pyhostvm", "pyhostvm-1.2.3.dist-info", "pykeelhost"},
    },
    args = {components = "TaijiMPC.KeelHost"},
})
StartSetup()
check(not hasCommand("secure " .. ROOT .. "\\WinPy313") and not hasCommand("secure " .. ROOT .. "\\TaijiMPC6"),
      "P1 #5: unselected WinPy313 and TaijiMPC6 are not secured")
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
commands = {}
check(PostSetup() == true, "P1 #5: TaijiHost6-only upgrade PostSetup succeeds")
check(files[lower(sitePkgs .. "\\pyhostvm")] == true and files[lower(sitePkgs .. "\\pyhostvm-1.2.3.dist-info")] == true,
      "P1 #5: unselected WinPy313 site-packages pyhostvm untouched")
check(files[lower(ROOT .. "\\TaiJiMPC6\\UnInstall.exe")] == true,
      "P1 #5: unselected TaiJiMPC6 stale UnInstall.exe untouched")

-- Language unification (matching projects/Rto) + P2 #1 localized InstallFailedText:
-- English skin on ACP=936 machine selects English strings, English license resource (143),
-- English PNG partial-check resource (142), and English InstallFailedText ("Installation Failed").
do
    local origDuiText = installx.DuiText
    local skinTexts = {
        installprogress = "Loading",
        titletext = "Taiji MPC Installation Program",
        lookprotbtn = "License Agreement",
    }
    installx.DuiText = function(name, val)
        if val == nil then return skinTexts[name] or "" end
        ui.text[name] = val
        return true
    end
    scenario({args = {components = "Tool.RUS"}, failUnzip = true})
    check(ui.text["compbackbtn"] == "Back", "EN skin on ACP=936 selects English strings: " .. tostring(ui.text["compbackbtn"]))
    check(ui.attributes["item_Common_Runtime.tooltip"]:find("Sentinel driver", 1, true)
          and not ui.attributes["item_Common_Ident.tooltip"]:find("Sentinel driver", 1, true),
          "the English runtime tooltip lists the driver")
    check(QueryByKey("InstallFailedText") == "Installation Failed",
          "P2 #1: EN skin on ACP=936 returns English InstallFailedText: " .. tostring(QueryByKey("InstallFailedText")))
    OnButtonClick("lookprotbtn")
    check(ui.text["titletext"] == "License Agreement" and ui.text["portcontent"] == 143,
          "EN skin opens English license resource 143: " .. tostring(ui.text["portcontent"]))
    -- Partial selection uses setupEn.png (res='142'), not setup.png (res='130').
    check(ui.attributes["grp_Common.foreimage"]
          and ui.attributes["grp_Common.foreimage"]:find("res='142'", 1, true) ~= nil,
          "EN skin partial checkbox uses res='142': " .. tostring(ui.attributes["grp_Common.foreimage"]))
    StartSetup()
    check(#errors > 0 and errors[#errors]:find("Failed to start component extraction", 1, true) ~= nil,
          "P2 #1: EN skin error message is English on ACP=936: " .. tostring(errors[#errors]))
    installx.DuiText = origDuiText
end

-- Merged concise localized migration notice: when migrated script imports pyhostvm AND shared
-- pyhostvm is kept (with WinPy313 selected), completion banner emits ONE concise Chinese sentence
-- with no leaked English reason, while tooltip preserves the full technical reason.
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    services = {"HostVM"},
    files = {
        ROOT .. "\\HostVM",
        ROOT .. "\\HostVM\\HostVM.exe",
        ROOT .. "\\HostVM\\hostvm.xml",
        ROOT .. "\\HostVM\\start_tjmpc5.py",
        sitePkgs .. "\\pyhostvm",
    },
    fileText = {
        [ROOT .. "\\HostVM\\start_tjmpc5.py"] = "from pyhostvm import tj010_start\n",
    },
    dirFiles = {
        [ROOT .. "\\HostVM"] = {"start_tjmpc5.py"},
    },
    dirSubdirs = {
        [sitePkgs] = {"pyhostvm", "pykeelhost"},
    },
    args = {components = "TaijiMPC.KeelHost,Common.WinPy313"},
})
StartSetup()
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
commands = {}
check(PostSetup() == true, "merged migration notice PostSetup succeeds")
local noticeText = tostring(ui.text["errortiplab"] or "")
local noticeTip = tostring(ui.attributes["errortiplab.tooltip"] or "")
check(noticeText:find("start_tjmpc5.py", 1, true) ~= nil and noticeText:find("pyhostvm", 1, true) ~= nil,
      "merged notice names script and pyhostvm: " .. noticeText)
check(noticeText:find("migrated scripts still import", 1, true) == nil,
      "Chinese merged notice leaks no raw English reason: " .. noticeText)
check(noticeText:find("；", 1, true) == nil,
      "merged notice combines into one concise message without semicolon duplication: " .. noticeText)
check(noticeTip:find("migrated scripts still import", 1, true) ~= nil,
      "tooltip preserves full technical detail: " .. noticeTip)

-- Layout XML invariants: errortiplab is multi-line <Text> that fits completely above finishlayout,
-- English XML uses res='142' (zero res='130') and widened checkboxes so Startup on Boot / Show New
-- Features never truncate.
do
    local function readAll(path)
        local f = assert(io.open(path, "rb"))
        local s = f:read("*a")
        f:close()
        return s
    end
    local xmlCn = readAll("projects/TaijiMPC6/Install/res/InstallDialog.xml")
    local xmlEn = readAll("projects/TaijiMPC6/Install/res/InstallDialog_en.xml")
    for label, xml in pairs({CN = xmlCn, EN = xmlEn}) do
        local errTag = xml:match("<Text%s+name=\"errortiplab\"[^>]+>")
        check(errTag ~= nil, label .. " XML uses multi-line <Text name='errortiplab'>")
        local errH = tonumber(errTag:match('height="(%d+)"'))
        local errY = tonumber(errTag:match('pos="%d+,(%d+),'))
        local finH = tonumber(xml:match('<HorizontalLayout[^>]+height="(%d+)"[^>]+name="finishlayout"'))
        check(errH ~= nil and errH >= 44, label .. " errortiplab height >= 44: " .. tostring(errH))
        check(finH ~= nil and finH <= 40, label .. " finishlayout height <= 40: " .. tostring(finH))
        check(errY ~= nil and (errY + errH) <= (380 - 40 - finH),
              label .. " errortiplab does not clip against finishlayout (" .. tostring(errY) .. "+" .. tostring(errH) .. ")")
        check(xml:match('<Label%s+name="comphintlab"[^>]*endellipsis="true"') ~= nil,
              label .. " comphintlab enables endellipsis")
    end
    check(xmlEn:find("res='130'", 1, true) == nil, "EN XML has zero res='130' (Chinese setup.png) references")
    check(xmlEn:find("res='142'", 1, true) ~= nil, "EN XML references res='142' (setupEn.png)")
    local bootW = tonumber(xmlEn:match('<Option%s+name="bootstartbtn"%s+width="(%d+)"'))
    local showW = tonumber(xmlEn:match('<Option%s+name="showtxbtn"%s+width="(%d+)"'))
    check(bootW ~= nil and bootW >= 115, "EN bootstartbtn width >= 115: " .. tostring(bootW))
    check(showW ~= nil and showW >= 135, "EN showtxbtn width >= 135: " .. tostring(showW))
end

-- Round 2 P1 #1: Lua exception raised inside RunPostSetupBody (e.g. InstallHostConfig throws)
-- MUST still restore paused services, log/report error, and return false.
do
    local origInstallHostConfig = InstallHostConfig
    scenario({
        installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313", "DataService.Client"},
        serviceSpecs = {
            HostVM5 = {"running", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
            TaiJiDataCollector = {"running", "\"" .. ROOT .. "\\TaiJiDataClient\\bin\\nssm.exe\""},
        },
        files = {ROOT .. "\\HostVM5\\KeelHost.exe"},
        args = {components = "TaijiMPC.KeelHost,Common.WinPy313"},
    })
    StartSetup()
    check(serviceStates["HostVM5"] == "stopped" and serviceStates["TaiJiDataCollector"] == "stopped",
          "P1 #1: both HostVM5 and TaiJiDataCollector paused before PostSetup")
    InstallHostConfig = function() error("simulated InstallHostConfig crash") end
    commands = {}
    local ok = PostSetup()
    InstallHostConfig = origInstallHostConfig
    check(ok == false, "P1 #1: PostSetup returns false when InstallHostConfig throws Lua error")
    check(serviceStates["HostVM5"] == "running" and serviceStates["TaiJiDataCollector"] == "running",
          "P1 #1: PostSetup exception still restores all paused services")
    check(#PendingPausedServices() == 0, "P1 #1: restored services removed from pending list")
    check(#errors > 0 and errors[#errors]:find("simulated InstallHostConfig crash", 1, true) ~= nil,
          "P1 #1: Lua exception message reported via ErrorHint")
end

-- Round 2 P1 #2a: Persistent start_pending timeout MUST NOT be treated as restored, and failed
-- service MUST stay in PendingPausedServices().
do
    local pendingSeq = {}
    for _ = 1, 30 do table.insert(pendingSeq, "start_pending") end
    scenario({
        installed = {"Common.Runtime", "Common.WinPy313"},
        serviceSpecs = {
            HostVM5 = {"running", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
        },
        files = {ROOT .. "\\HostVM5\\KeelHost.exe"},
        args = {components = "Common.WinPy313"},
    })
    StartSetup()
    serviceStateSeq["HostVM5"] = pendingSeq
    commands = {}
    check(PostSetup() == false, "P1 #2a: persistent start_pending fails PostSetup")
    check(#PendingPausedServices() == 1 and PendingPausedServices()[1] == "HostVM5",
          "P1 #2a: timed-out start_pending service remains in PendingPausedServices")
    check(#errors > 0 and errors[#errors]:find("HostVM5", 1, true) ~= nil,
          "P1 #2a: reports error for timed-out start_pending")
end

-- Round 2 P1 #2b: Service transitioning start_pending -> stopped MUST fail and remain pending.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313"},
    serviceSpecs = {
        HostVM5 = {"running", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
    },
    files = {ROOT .. "\\HostVM5\\KeelHost.exe"},
    args = {components = "Common.WinPy313"},
})
StartSetup()
serviceStateSeq["HostVM5"] = {"stopped", "start_pending", "start_pending", "stopped"}
commands = {}
check(PostSetup() == false, "P1 #2b: start_pending -> stopped fails PostSetup")
check(#PendingPausedServices() == 1 and PendingPausedServices()[1] == "HostVM5",
      "P1 #2b: start_pending -> stopped service remains in PendingPausedServices")

-- Round 2 P1 #2c: Service transitioning start_pending -> running reaches terminal running state.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313"},
    serviceSpecs = {
        HostVM5 = {"running", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
    },
    files = {ROOT .. "\\HostVM5\\KeelHost.exe"},
    args = {components = "Common.WinPy313"},
})
StartSetup()
serviceStateSeq["HostVM5"] = {"stopped", "start_pending", "start_pending", "running"}
commands = {}
check(PostSetup() == true, "P1 #2c: start_pending -> running succeeds")
check(#PendingPausedServices() == 0, "P1 #2c: confirmed running service removed from PendingPausedServices")

-- Round 2 P1 #2d: TaiJiDataCollector ImagePath tampered after pause -> refuses to start, reports
-- error, keeps entry in PendingPausedServices, and fails PostSetup.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
    serviceSpecs = {
        TaiJiDataCollector = {"running", "\"" .. ROOT .. "\\TaiJiDataClient\\bin\\nssm.exe\""},
    },
    args = {components = "Common.WinPy313"},
})
StartSetup()
check(serviceStates["TaiJiDataCollector"] == "stopped", "P1 #2d: TaiJiDataCollector paused")
registry[lower("SYSTEM\\CurrentControlSet\\Services\\TaiJiDataCollector")].imagepath = "\"C:\\Temp\\evil.exe\""
commands = {}
check(PostSetup() == false, "P1 #2d: tampered TaiJiDataCollector fails PostSetup")
check(not hasCommand("net.exe start TaiJiDataCollector"),
      "P1 #2d: refuses to start TaiJiDataCollector with tampered ImagePath")
check(#PendingPausedServices() == 1 and PendingPausedServices()[1] == "TaiJiDataCollector",
      "P1 #2d: tampered TaiJiDataCollector kept in PendingPausedServices")
check(#errors > 0 and errors[#errors]:find("TaiJiDataCollector", 1, true) ~= nil,
      "P1 #2d: reports identity error for TaiJiDataCollector")

-- Round 2 P1 #2e: Failure to stop a paused service reports error; the service, recorded before its
-- stop was requested, is found still running and dropped from the list, and any earlier service
-- that was already paused is restored.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
    serviceSpecs = {
        HostVM5 = {"running", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
        TaiJiDataCollector = {"running", "\"" .. ROOT .. "\\TaiJiDataClient\\bin\\nssm.exe\""},
    },
    files = {ROOT .. "\\HostVM5\\KeelHost.exe"},
    failStopService = "TaiJiDataCollector",
    args = {components = "Common.WinPy313"},
})
StartSetup()
check(unzipped == nil and #errors > 0 and errors[#errors]:find("TaiJiDataCollector", 1, true) ~= nil,
      "P1 #2e: stop failure aborts PrepareInstall and reports TaiJiDataCollector")
check(serviceStates["HostVM5"] == "running" and #PendingPausedServices() == 0,
      "P1 #2e: earlier paused HostVM5 restored after TaiJiDataCollector failed to stop")

-- Round 2 P2 #1: Sync fallback (when RunAsyncPrepare is nil) wraps PrepareInstall in xpcall,
-- restores paused services on Lua exception, calls SetupFailed, and re-enables closebtn.
do
    local origRunAsync = installx.RunAsyncPrepare
    local origFilePathUnzip = installx.FilePathUnzip
    installx.RunAsyncPrepare = nil
    scenario({
        installed = {"Common.Runtime", "Common.WinPy313"},
        serviceSpecs = {
            HostVM5 = {"running", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
        },
        files = {ROOT .. "\\HostVM5\\KeelHost.exe"},
        args = {components = "Common.WinPy313"},
    })
    installx.FilePathUnzip = function() error("simulated prepare boom") end
    StartSetup()
    installx.FilePathUnzip = origFilePathUnzip
    installx.RunAsyncPrepare = origRunAsync
    check(failed ~= nil and failed:find("simulated prepare boom", 1, true) ~= nil,
          "P2 #1: sync fallback without RunAsyncPrepare reports Lua exception via SetupFailed")
    check(serviceStates["HostVM5"] == "running",
          "P2 #1: sync fallback exception restores paused HostVM5")
    check(ui.enabled["closebtn"] == true, "P2 #1: sync fallback exception re-enables closebtn")
end

----------------------------------------------------------------------------------------------------
-- Round 3 review regression tests
----------------------------------------------------------------------------------------------------

local COLLECTOR_IMAGE = "\"" .. ROOT .. "\\TaiJiDataClient\\bin\\nssm.exe\""
local FOREIGN_COLLECTOR_IMAGE = "\"D:\\Other\\TaiJiDataClient\\bin\\nssm.exe\""

-- Every process stop is by a full path under this install root; none by a bare image name.
local function onlyStopsUnderRoot()
    for _, command in ipairs(commands) do
        if command:sub(1, 5) == "kill " then return false end
        local path = command:match("^stoppath (.*)$")
        if path and not startsWith(path, ROOT .. "\\") then return false end
    end
    return true
end

local function hasError(text)
    for _, message in ipairs(errors) do
        if message:find(text, 1, true) then return true end
    end
    return false
end

-- R3 P1 #1a: the stop of a paused service is accepted but still "stop_pending" after 20 polls. The
-- setup fails, the entry stays recorded (unconfirmed) and the service is not started while it is
-- still stopping. Once the stop completes late, the abort cleanup verifies and restarts it.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
    serviceSpecs = {TaiJiDataCollector = {"running", COLLECTOR_IMAGE}},
    stopPendingService = "TaiJiDataCollector",
    args = {components = "Common.WinPy313"},
})
StartSetup()
check(unzipped == nil and hasCommand("net.exe stop TaiJiDataCollector"),
      "R3 P1 #1a: stop requested, nothing extracted once it timed out")
check(serviceStates["TaiJiDataCollector"] == "stop_pending" and #PendingPausedServices() == 1
      and PendingPausedServices()[1] == "TaiJiDataCollector",
      "R3 P1 #1a: service still stopping stays recorded for cleanup")
check(not hasCommand("net.exe start TaiJiDataCollector"), "R3 P1 #1a: a service still stopping is not started")
check(hasError("TaiJiDataCollector") and ui.enabled["closebtn"] == true,
      "R3 P1 #1a: stop timeout and pending restore reported")
serviceStates["TaiJiDataCollector"] = "stopped"   -- the stop completes late
commands = {}
check(OnInstallAborted() == true, "R3 P1 #1a: abort cleanup restores the late-stopped service")
check(hasCommand("net.exe start TaiJiDataCollector") and serviceStates["TaiJiDataCollector"] == "running"
      and #PendingPausedServices() == 0, "R3 P1 #1a: late-stopped service restarted and confirmed running")

-- R3 P1 #1h: a retry while the stop from the first attempt is still pending starts nothing over:
-- no new stop request, nothing extracted, the entry kept, and the pending restore reported once.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
    serviceSpecs = {TaiJiDataCollector = {"running", COLLECTOR_IMAGE}},
    stopPendingService = "TaiJiDataCollector",
    args = {components = "Common.WinPy313"},
})
StartSetup()
commands, errors = {}, {}
check(PrepareInstall() == false and unzipped == nil and not hasCommand("net.exe stop")
      and #PendingPausedServices() == 1, "R3 P1 #1h: retry refused while the earlier stop is pending")
local _, mentions = string.gsub(errors[#errors] or "", "TaiJiDataCollector", "")
check(mentions == 1, "R3 P1 #1h: the pending restore reported once, not twice: " .. tostring(errors[#errors]))

-- R3 P1 #1b: the restore itself waits out a stop that completes while it reads the state.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
    serviceSpecs = {TaiJiDataCollector = {"running", COLLECTOR_IMAGE}},
    stopPendingService = "TaiJiDataCollector",
    args = {components = "Common.WinPy313"},
})
StartSetup()
serviceStateSeq["TaiJiDataCollector"] = {"stop_pending", "stop_pending", "stopped"}
commands = {}
check(OnInstallAborted() == true and hasCommand("net.exe start TaiJiDataCollector")
      and serviceStates["TaiJiDataCollector"] == "running" and #PendingPausedServices() == 0,
      "R3 P1 #1b: restore waits for the late stop, then restarts the service")

-- R3 P1 #1c: a late-stopped service whose ImagePath changed meanwhile is not started.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
    serviceSpecs = {TaiJiDataCollector = {"running", COLLECTOR_IMAGE}},
    stopPendingService = "TaiJiDataCollector",
    args = {components = "Common.WinPy313"},
})
StartSetup()
registry[lower("SYSTEM\\CurrentControlSet\\Services\\TaiJiDataCollector")].imagepath = "\"C:\\Temp\\evil.exe\""
serviceStates["TaiJiDataCollector"] = "stopped"
commands = {}
check(OnInstallAborted() == false and not hasCommand("net.exe start TaiJiDataCollector")
      and #PendingPausedServices() == 1, "R3 P1 #1c: late-stopped service with a changed ImagePath not started")

-- R3 P1 #1d: the same on the asynchronous path (PrepareInstall on the worker, OnInstallAborted from
-- the framework's abort cleanup), with a service paused earlier (HostVM5) restored right away.
do
    local origRunAsync = installx.RunAsyncPrepare
    installx.RunAsyncPrepare = function(name) return name == "PrepareInstall" end
    scenario({
        installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
        serviceSpecs = {
            HostVM5 = {"running", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"},
            TaiJiDataCollector = {"running", COLLECTOR_IMAGE},
        },
        files = {ROOT .. "\\HostVM5\\KeelHost.exe"},
        stopPendingService = "TaiJiDataCollector",
        args = {components = "Common.WinPy313"},
    })
    StartSetup()
    check(not hasCommand("net.exe stop") and #PendingPausedServices() == 0,
          "R3 P1 #1d: nothing stopped on the UI thread before the worker runs")
    check(PrepareInstall() == false and unzipped == nil, "R3 P1 #1d: PrepareInstall fails on the stop timeout")
    check(serviceStates["HostVM5"] == "running" and #PendingPausedServices() == 1
          and PendingPausedServices()[1] == "TaiJiDataCollector",
          "R3 P1 #1d: HostVM5 restored, the collector kept until its stop completes")
    serviceStates["TaiJiDataCollector"] = "stopped"
    commands = {}
    check(OnInstallAborted() == true and serviceStates["TaiJiDataCollector"] == "running"
          and #PendingPausedServices() == 0, "R3 P1 #1d: abort cleanup restores the late-stopped collector")
    installx.RunAsyncPrepare = origRunAsync
end

-- R3 P1 #1e: a service whose state cannot be read (ServiceState "unknown") is neither stopped nor
-- absent: the setup stops before pausing anything and reports the Win32 error.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
    serviceSpecs = {TaiJiDataCollector = {"unknown", COLLECTOR_IMAGE}},
    queryErrors = {TaiJiDataCollector = 1053},
    args = {components = "Common.WinPy313"},
})
StartSetup()
check(unzipped == nil and not hasCommand("net.exe stop TaiJiDataCollector") and #PendingPausedServices() == 0,
      "R3 P1 #1e: unreadable collector state blocks the extraction, nothing paused")
check(hasError("TaiJiDataCollector") and hasError("1053"), "R3 P1 #1e: query failure reported with its error")

-- R3 P1 #1f: the state cannot be read while waiting for the stop: never taken for stopped. The
-- entry stays recorded and is restored once the service control manager answers again.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
    serviceSpecs = {TaiJiDataCollector = {"running", COLLECTOR_IMAGE}},
    serviceStateSeq = {TaiJiDataCollector = {"running", "unknown"}},
    args = {components = "Common.WinPy313"},
})
StartSetup()
check(unzipped == nil and hasCommand("net.exe stop TaiJiDataCollector") and #PendingPausedServices() == 1,
      "R3 P1 #1f: unreadable state after the stop request fails the setup, entry kept")
check(hasError("TaiJiDataCollector") and not hasCommand("net.exe start TaiJiDataCollector"),
      "R3 P1 #1f: unreadable state reported, nothing started blindly")
serviceStates["TaiJiDataCollector"] = "stopped"
commands = {}
check(OnInstallAborted() == true and serviceStates["TaiJiDataCollector"] == "running"
      and #PendingPausedServices() == 0, "R3 P1 #1f: restored once its state can be read")

-- R3 P1 #1g: the same for coexisting HostVM5 and for this root's host service.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313"},
    serviceSpecs = {HostVM5 = {"unknown", "\"" .. ROOT .. "\\HostVM5\\KeelHost.exe\" daemon HostVM5"}},
    files = {ROOT .. "\\HostVM5\\KeelHost.exe"},
    args = {components = "Common.WinPy313"},
})
StartSetup()
check(unzipped == nil and not hasCommand("net.exe stop HostVM5") and hasError("HostVM5"),
      "R3 P1 #1g: unreadable HostVM5 state blocks the WinPy313 upgrade")
scenario({
    installed = {"Common.Runtime", "Common.WinPy313", "Common.Ident", "TaijiMPC.KeelHost"},
    serviceSpecs = {TaijiHost6 = {"unknown", "\"" .. ROOT .. "\\TaijiHost6\\TaijiHost.exe\" daemon TaijiHost6"}},
    args = {components = "Common.WinPy313"},
})
StartSetup()
check(unzipped == nil and not hasCommand("service stop TaijiHost6") and not hasCommand("stoppath " .. ROOT .. "\\TaijiHost6")
      and hasError("TaijiHost6"), "R3 P1 #1g: unreadable TaijiHost6 state blocks the upgrade")

-- R3 P1 #2a: a TaiJiDataCollector registered to another directory is skipped: not stopped, not
-- recorded as paused, not restarted, and none of its processes stopped; only this root's
-- launchers go, by their full paths.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
    serviceSpecs = {TaiJiDataCollector = {"running", FOREIGN_COLLECTOR_IMAGE}},
    args = {components = "Common.WinPy313"},
})
StartSetup()
check(table.concat(unzipped, ",") == "152,150", "R3 P1 #2a: WinPy313 upgrade goes on")
check(not hasCommand("net.exe stop TaiJiDataCollector") and serviceStates["TaiJiDataCollector"] == "running"
      and #PendingPausedServices() == 0, "R3 P1 #2a: foreign collector service neither stopped nor recorded")
check(onlyStopsUnderRoot() and not hasCommand("D:\\Other"), "R3 P1 #2a: no process of the other installation stopped")
check(hasCommand("stoppath " .. ROOT .. "\\TaiJiDataClient\\DataCollector.exe")
      and hasCommand("stoppath " .. ROOT .. "\\TaiJiDataClient\\DataViewer.exe")
      and hasCommand("stoppath " .. ROOT .. "\\TaiJiDataClient\\tsdbAdmin.exe"),
      "R3 P1 #2a: this root's launchers stopped by full path")
commands = {}
check(PostSetup() == true and not hasCommand("net.exe start TaiJiDataCollector"),
      "R3 P1 #2a: foreign collector not restarted")

-- R3 P1 #2b: upgrading the collector itself while the service of that name belongs to another
-- directory leaves that service and its processes alone. Since Round 4 the setup refuses before
-- anything is stopped or extracted, as for a foreign host service (R1-09).
scenario({
    installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
    serviceSpecs = {TaiJiDataCollector = {"running", FOREIGN_COLLECTOR_IMAGE}},
    args = {components = "DataService.Client"},
})
StartSetup()
check(unzipped == nil and not hasCommand("net.exe stop TaiJiDataCollector")
      and serviceStates["TaiJiDataCollector"] == "running", "R3 P1 #2b: foreign service of a selected component not stopped")
check(not hasCommand("stoppath ") and not hasCommand("kill ") and hasError("TaiJiDataCollector")
      and hasError("D:\\Other\\TaiJiDataClient\\bin\\nssm.exe"),
      "R3 P1 #2b: no process stopped, the name conflict reported with the other installation's path")

-- R3 P1 #2c: this root's own collector (same image name as any other copy) is paused by full path
-- only, as is everything else this setup stops, including the identification worker.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313", "Common.Ident", "TaijiMPC.KeelHost", "DataService.Client", "TaijiSim.PYSim"},
    services = {"TaijiHost6", "TaiJiOPCSim"},
    serviceSpecs = {TaiJiDataCollector = {"running", COLLECTOR_IMAGE}},
    args = {components = "Common.WinPy313,Common.Ident"},
})
StartSetup()
check(unzipped ~= nil and hasCommand("net.exe stop TaiJiDataCollector") and #PendingPausedServices() == 2,
      "R3 P1 #2c: own collector and TaijiHost6 paused")
check(onlyStopsUnderRoot() and hasCommand("stoppath " .. ROOT .. "\\Common\\Ident32\\TaijiIdent32.exe"),
      "R3 P1 #2c: every process stopped by its full path under this root")

----------------------------------------------------------------------------------------------------
-- Round 4 review regression tests
----------------------------------------------------------------------------------------------------

-- The three components whose install script registers a service, with an ImagePath of this
-- installation and one of another installation for each.
local COMPONENT_SERVICES = {
    {key = "DataService.Svr", name = "TaiJiDataSvc",
     own = "\"" .. ROOT .. "\\TaiJiDataSvc\\bin\\pg_ctl.exe\" runservice -N \"TaiJiDataSvc\"",
     foreign = "\"D:\\Other\\TaiJiDataSvc\\bin\\pg_ctl.exe\" runservice -N \"TaiJiDataSvc\"",
     foreignExe = "D:\\Other\\TaiJiDataSvc\\bin\\pg_ctl.exe"},
    {key = "DataService.Client", name = "TaiJiDataCollector", own = COLLECTOR_IMAGE,
     foreign = FOREIGN_COLLECTOR_IMAGE, foreignExe = "D:\\Other\\TaiJiDataClient\\bin\\nssm.exe"},
    {key = "TaijiSim.PYSim", name = "TaiJiOPCSim",
     own = ROOT .. "\\TaiJiPYSim\\opcserver_win_i386\\taiji-opcsim-server.exe -s",
     foreign = "D:\\Other\\TaiJiPYSim\\opcserver_win_i386\\taiji-opcsim-server.exe -s",
     foreignExe = "D:\\Other\\TaiJiPYSim\\opcserver_win_i386\\taiji-opcsim-server.exe"},
}
local function serviceKey(name)
    return lower("SYSTEM\\CurrentControlSet\\Services\\" .. name)
end

for _, c in ipairs(COMPONENT_SERVICES) do
    -- R4 P1 #1a: the complete installation of a selected component whose service name belongs to
    -- another directory, that service stopped: refused before anything is stopped or extracted,
    -- the conflict reported; and should PostSetup run all the same, the service is not started.
    scenario({
        installed = {"Common.Runtime", "Common.WinPy313"},
        serviceSpecs = {[c.name] = {"stopped", c.foreign}},
        args = {components = c.key, s = true},
    })
    StartSetup()
    check(failed ~= nil and failed:find(c.name, 1, true) ~= nil and failed:find(c.foreignExe, 1, true) ~= nil,
          "R4 P1 #1a " .. c.key .. ": foreign service name conflict fails the setup: " .. tostring(failed))
    check(unzipped == nil and not hasCommand("secure ") and not hasCommand("net.exe stop")
          and not hasCommand("stoppath ") and #PendingPausedServices() == 0,
          "R4 P1 #1a " .. c.key .. ": nothing secured, stopped, paused or extracted")
    commands, errors = {}, {}
    check(PostSetup() == false and not hasCommand("net.exe start " .. c.name) and not hasCommand("bat ")
          and serviceStates[c.name] == "stopped" and hasError(c.foreignExe),
          "R4 P1 #1a " .. c.key .. ": PostSetup neither starts the foreign service nor reports it ready")

    -- R4 P1 #1b: the service is this installation's when the setup starts, and another
    -- installation's by the time PostSetup sets it up: not started, the conflict reported, the
    -- setup failed.
    scenario({
        installed = {"Common.Runtime", "Common.WinPy313"},
        serviceSpecs = {[c.name] = {"stopped", c.own}},
        args = {components = c.key},
    })
    StartSetup()
    check(unzipped ~= nil and #errors == 0, "R4 P1 #1b " .. c.key .. ": own service, the setup goes on")
    registry[serviceKey(c.name)].imagepath = c.foreign
    commands, errors = {}, {}
    check(PostSetup() == false and not hasCommand("net.exe start " .. c.name) and serviceStates[c.name] == "stopped"
          and hasError(c.name) and hasError(c.foreignExe),
          "R4 P1 #1b " .. c.key .. ": service taken over before PostSetup is not started, conflict reported")

    -- R4 P1 #1c: a service of that name whose ImagePath cannot be read may belong to anyone: the
    -- setup refuses it like a foreign one, and PostSetup does not start it.
    scenario({
        installed = {"Common.Runtime", "Common.WinPy313"},
        serviceSpecs = {[c.name] = {"stopped", c.own}},
        args = {components = c.key},
    })
    registry[serviceKey(c.name)].imagepath = nil
    StartSetup()
    check(unzipped == nil and hasError(c.name) and hasError("读不到它的可执行路径") and not hasCommand("net.exe stop"),
          "R4 P1 #1c " .. c.key .. ": service of unknown ownership refused before extraction")
    commands, errors = {}, {}
    check(PostSetup() == false and not hasCommand("net.exe start " .. c.name) and hasError("读不到它的可执行路径"),
          "R4 P1 #1c " .. c.key .. ": service of unknown ownership not started by PostSetup")

    -- R4 P1 #1d: this installation's own service, stopped, is still started again by PostSetup.
    scenario({
        installed = {"Common.Runtime", "Common.WinPy313"},
        serviceSpecs = {[c.name] = {"stopped", c.own}},
        args = {components = c.key},
    })
    StartSetup()
    commands, errors = {}, {}
    check(unzipped ~= nil and PostSetup() == true and hasCommand("net.exe start " .. c.name)
          and serviceStates[c.name] == "running" and #errors == 0,
          "R4 P1 #1d " .. c.key .. ": own stopped service started again")
end

-- R4 P1 #1e: with all three selected and only the collector taken over before PostSetup, the other
-- two are still set up, the collector is not started, and the setup fails with its conflict.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313"},
    serviceSpecs = {
        TaiJiDataSvc = {"stopped", COMPONENT_SERVICES[1].own},
        TaiJiDataCollector = {"stopped", COLLECTOR_IMAGE},
        TaiJiOPCSim = {"stopped", COMPONENT_SERVICES[3].own},
    },
    args = {components = "DataService.Svr,DataService.Client,TaijiSim.PYSim"},
})
StartSetup()
check(unzipped ~= nil, "R4 P1 #1e: all three services ours, the setup goes on")
registry[serviceKey("TaiJiDataCollector")].imagepath = FOREIGN_COLLECTOR_IMAGE
commands, errors = {}, {}
check(PostSetup() == false and hasCommand("net.exe start TaiJiDataSvc") and hasCommand("net.exe start TaiJiOPCSim")
      and not hasCommand("net.exe start TaiJiDataCollector") and serviceStates["TaiJiDataCollector"] == "stopped",
      "R4 P1 #1e: own services started, the taken-over collector not")
check(#errors == 1 and errors[1]:find("TaiJiDataCollector", 1, true) ~= nil
      and errors[1]:find("TaiJiDataSvc", 1, true) == nil and errors[1]:find("TaiJiOPCSim", 1, true) == nil,
      "R4 P1 #1e: only the collector reported: " .. tostring(errors[1]))

-- R4 P1 #1f: the service of a selected component is taken over between StartSetup and the
-- preparation on the worker thread: the preparation stops before stopping or extracting anything.
do
    local origRunAsync = installx.RunAsyncPrepare
    installx.RunAsyncPrepare = function(name) return name == "PrepareInstall" end
    scenario({
        installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
        serviceSpecs = {TaiJiDataCollector = {"running", COLLECTOR_IMAGE}},
        args = {components = "DataService.Client"},
    })
    StartSetup()
    registry[serviceKey("TaiJiDataCollector")].imagepath = FOREIGN_COLLECTOR_IMAGE
    check(PrepareInstall() == false and unzipped == nil and not hasCommand("net.exe stop TaiJiDataCollector")
          and serviceStates["TaiJiDataCollector"] == "running" and hasError("D:\\Other\\TaiJiDataClient\\bin\\nssm.exe"),
          "R4 P1 #1f: service taken over before the preparation is neither stopped nor extracted for")
    installx.RunAsyncPrepare = origRunAsync
end

-- R4 P1 #2: the ImagePath of a paused service changes while RestorePausedServices polls its state.
-- installx.Sleep runs between the polls; here it changes the ImagePath on its `at`-th call.
local function changeImagePathDuringSleep(name, imagePath, at)
    local sleeps = 0
    installx.Sleep = function()
        sleeps = sleeps + 1
        if sleeps == at then
            registry[serviceKey(name)].imagepath = imagePath
        end
    end
end

-- R4 P1 #2a: while waiting out a late stop ("stop_pending" -> "stopped"): not started, kept.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
    serviceSpecs = {TaiJiDataCollector = {"running", COLLECTOR_IMAGE}},
    stopPendingService = "TaiJiDataCollector",
    args = {components = "Common.WinPy313"},
})
StartSetup()
check(#PendingPausedServices() == 1, "R4 P1 #2a: late stop recorded")
serviceStateSeq["TaiJiDataCollector"] = {"stop_pending", "stop_pending", "stopped"}
changeImagePathDuringSleep("TaiJiDataCollector", FOREIGN_COLLECTOR_IMAGE, 1)
commands, errors = {}, {}
local restoredOk = OnInstallAborted()
installx.Sleep = nil
check(restoredOk == false and not hasCommand("net.exe start TaiJiDataCollector")
      and serviceStates["TaiJiDataCollector"] == "stopped",
      "R4 P1 #2a: ImagePath changed while the stop completed, the service not started")
check(#PendingPausedServices() == 1 and PendingPausedServices()[1] == "TaiJiDataCollector"
      and hasError("可执行路径已变更") and hasError("D:\\Other\\TaiJiDataClient\\bin\\nssm.exe"),
      "R4 P1 #2a: entry kept, identity change reported")

-- R4 P1 #2b: while confirming the start ("start_pending" -> "running"): the entry is not dropped.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
    serviceSpecs = {TaiJiDataCollector = {"running", COLLECTOR_IMAGE}},
    stopPendingService = "TaiJiDataCollector",
    args = {components = "Common.WinPy313"},
})
StartSetup()
serviceStateSeq["TaiJiDataCollector"] = {"stopped", "start_pending", "running"}
changeImagePathDuringSleep("TaiJiDataCollector", FOREIGN_COLLECTOR_IMAGE, 1)
commands, errors = {}, {}
restoredOk = OnInstallAborted()
installx.Sleep = nil
check(restoredOk == false and hasCommand("net.exe start TaiJiDataCollector")
      and serviceStates["TaiJiDataCollector"] == "running",
      "R4 P1 #2b: started while still this installation's")
check(#PendingPausedServices() == 1 and hasError("可执行路径已变更"),
      "R4 P1 #2b: ImagePath changed before running was confirmed, entry kept and reported")

-- R4 P1 #2c: the same polls without any change restore and drop the entry as before.
scenario({
    installed = {"Common.Runtime", "Common.WinPy313", "DataService.Client"},
    serviceSpecs = {TaiJiDataCollector = {"running", COLLECTOR_IMAGE}},
    stopPendingService = "TaiJiDataCollector",
    args = {components = "Common.WinPy313"},
})
StartSetup()
serviceStateSeq["TaiJiDataCollector"] = {"stop_pending", "stopped", "start_pending", "running"}
changeImagePathDuringSleep("TaiJiDataCollector", COLLECTOR_IMAGE, 1)
commands, errors = {}, {}
restoredOk = OnInstallAborted()
installx.Sleep = nil
check(restoredOk == true and hasCommand("net.exe start TaiJiDataCollector") and #PendingPausedServices() == 0
      and #errors == 0, "R4 P1 #2c: unchanged identity through both polls, restored and dropped")

----------------------------------------------------------------------------------------------------
-- Round 5 review regression tests: #1e/#1f with this installation's running host and database
-- selected too. Whenever the collector's service is taken over, the other installation's service
-- is never started, the setup fails with the conflict, and every service of this installation
-- that was running is running again at the end.
----------------------------------------------------------------------------------------------------

-- This root's TaijiHost6, TaiJiDataSvc and TaiJiDataCollector all running and all upgraded.
local function multiSelectScenario(options)
    options = options or {}
    scenario({
        installed = {"Common.Runtime", "Common.WinPy313", "Common.Ident", "TaijiMPC.KeelHost", "DataService.Client"},
        services = {"TaijiHost6"},
        serviceSpecs = {
            TaiJiDataSvc = {"running", COMPONENT_SERVICES[1].own},
            TaiJiDataCollector = {options.collectorState or "running", COLLECTOR_IMAGE},
        },
        failUnzip = options.failUnzip,
        failStartService = options.failStartService,
        args = {components = "TaijiMPC.KeelHost,DataService.Svr,DataService.Client"},
    })
end
local function ownRunning()
    return serviceStates["TaijiHost6"] == "running" and serviceStates["TaiJiDataSvc"] == "running"
end
local function countCommand(pattern)
    local n = 0
    for _, command in ipairs(commands) do
        if command:find(pattern, 1, true) then n = n + 1 end
    end
    return n
end

-- R5 #1: without any take-over the same installation goes through, every service started again
-- by PostSetup and none left recorded for restoring.
multiSelectScenario()
StartSetup()
check(unzipped ~= nil and #PendingPausedServices() == 3 and serviceStates["TaijiHost6"] == "stopped"
      and serviceStates["TaiJiDataSvc"] == "stopped" and serviceStates["TaiJiDataCollector"] == "stopped",
      "R5 #1: the three running services stopped for the upgrade and recorded")
commands, errors = {}, {}
check(PostSetup() == true and ownRunning() and serviceStates["TaiJiDataCollector"] == "running"
      and #PendingPausedServices() == 0 and #errors == 0,
      "R5 #1: PostSetup starts them all again, nothing left to restore")
check(hasCommand("service start TaijiHost6") and countCommand("net.exe start TaiJiDataSvc") == 1
      and countCommand("net.exe start TaiJiDataCollector") == 1, "R5 #1: each started once, by PostSetup")

-- R5 #2 (#1f extended): the collector is taken over after StartSetup, before the preparation on
-- the worker thread: the preparation fails before anything is stopped.
do
    local origRunAsync = installx.RunAsyncPrepare
    installx.RunAsyncPrepare = function(name) return name == "PrepareInstall" end
    multiSelectScenario()
    StartSetup()
    registry[serviceKey("TaiJiDataCollector")].imagepath = FOREIGN_COLLECTOR_IMAGE
    check(PrepareInstall() == false and unzipped == nil and hasError("D:\\Other\\TaiJiDataClient\\bin\\nssm.exe"),
          "R5 #2: take-over before the preparation fails it with the conflict")
    check(not hasCommand("stop TaijiHost6") and not hasCommand("net.exe stop") and not hasCommand("stoppath ")
          and not hasCommand("secure ") and ownRunning() and serviceStates["TaiJiDataCollector"] == "running"
          and #PendingPausedServices() == 0, "R5 #2: nothing secured or stopped, this installation's services running")
    check(OnInstallAborted() == true and ownRunning(), "R5 #2: the abort cleanup finds nothing to restore")
    installx.RunAsyncPrepare = origRunAsync
end

-- R5 #3: the collector is taken over while the preparation stops TaijiHost6 (after the checks): the
-- preparation fails at the collector, and the TaijiHost6 and TaiJiDataSvc it already stopped are
-- restored. The other installation's collector is neither stopped nor started.
do
    multiSelectScenario()
    local origExecute = installx.ProcessExecute
    installx.ProcessExecute = function(command, ...)
        local result = origExecute(command, ...)
        if command:find("stop TaijiHost6", 1, true) then
            registry[serviceKey("TaiJiDataCollector")].imagepath = FOREIGN_COLLECTOR_IMAGE
        end
        return result
    end
    StartSetup()
    installx.ProcessExecute = origExecute
    check(unzipped == nil and hasCommand("stop TaijiHost6") and hasCommand("net.exe stop TaiJiDataSvc")
          and hasError("D:\\Other\\TaiJiDataClient\\bin\\nssm.exe"),
          "R5 #3: take-over while stopping fails the preparation with the conflict")
    check(ownRunning() and hasCommand("service start TaijiHost6") and hasCommand("net.exe start TaiJiDataSvc")
          and #PendingPausedServices() == 0, "R5 #3: the stopped TaijiHost6 and TaiJiDataSvc restored")
    check(not hasCommand("net.exe stop TaiJiDataCollector") and not hasCommand("net.exe start TaiJiDataCollector")
          and serviceStates["TaiJiDataCollector"] == "running", "R5 #3: the other installation's collector untouched")
end

-- R5 #4 (#1e extended): the collector, running and this installation's while preparing, is taken
-- over after the extraction: PostSetup still configures and starts TaijiHost6 and TaiJiDataSvc,
-- does not start the collector, and fails reporting the conflict.
multiSelectScenario()
StartSetup()
check(unzipped ~= nil, "R5 #4: the preparation goes through")
registry[serviceKey("TaiJiDataCollector")].imagepath = FOREIGN_COLLECTOR_IMAGE
commands, errors = {}, {}
check(PostSetup() == false and ownRunning() and hasCommand("service start TaijiHost6")
      and hasCommand("net.exe start TaiJiDataSvc"), "R5 #4: TaijiHost6 and TaiJiDataSvc started again")
check(not hasCommand("net.exe start TaiJiDataCollector") and serviceStates["TaiJiDataCollector"] == "stopped"
      and #PendingPausedServices() == 1 and PendingPausedServices()[1] == "TaiJiDataCollector",
      "R5 #4: the taken-over collector not started, kept recorded")
check(#errors == 1 and errors[1]:find("D:\\Other\\TaiJiDataClient\\bin\\nssm.exe", 1, true) ~= nil
      and errors[1]:find("可执行路径已变更", 1, true) ~= nil,
      "R5 #4: one report with the conflict and the refused restart: " .. tostring(errors[1]))

-- R5 #5: the same with the collector stopped beforehand: only the conflict is reported.
multiSelectScenario({collectorState = "stopped"})
StartSetup()
registry[serviceKey("TaiJiDataCollector")].imagepath = FOREIGN_COLLECTOR_IMAGE
commands, errors = {}, {}
check(PostSetup() == false and ownRunning() and not hasCommand("net.exe start TaiJiDataCollector")
      and #PendingPausedServices() == 0, "R5 #5: TaijiHost6 and TaiJiDataSvc running, collector not started")
check(#errors == 1 and errors[1]:find("D:\\Other\\TaiJiDataClient\\bin\\nssm.exe", 1, true) ~= nil
      and errors[1]:find("可执行路径已变更", 1, true) == nil, "R5 #5: only the conflict reported: " .. tostring(errors[1]))

-- R5 #6: the extraction cannot start: the selected services stopped for it are restored.
multiSelectScenario({failUnzip = true})
StartSetup()
check(unzipped == nil and ownRunning() and serviceStates["TaiJiDataCollector"] == "running"
      and #PendingPausedServices() == 0, "R5 #6: extraction failure restores all three")

-- R5 #7: the installation is aborted (extraction failed or cancelled) after the preparation: the
-- framework's abort cleanup restores the three selected services.
multiSelectScenario()
StartSetup()
commands = {}
check(OnInstallAborted() == true and ownRunning() and serviceStates["TaiJiDataCollector"] == "running"
      and #PendingPausedServices() == 0, "R5 #7: abort after the preparation restores all three")

-- R5 #8: TaijiHost6 taken over after the extraction: PostSetup does not start it (nor restart it
-- from the record), still starts this installation's TaiJiDataSvc and collector, and fails.
multiSelectScenario()
StartSetup()
registry[serviceKey("TaijiHost6")].imagepath = "\"D:\\Other\\TaijiHost6\\TaijiHost.exe\" daemon TaijiHost6"
commands, errors = {}, {}
check(PostSetup() == false and not hasCommand("service start TaijiHost6") and serviceStates["TaijiHost6"] == "stopped"
      and serviceStates["TaiJiDataSvc"] == "running" and serviceStates["TaiJiDataCollector"] == "running",
      "R5 #8: foreign TaijiHost6 not started, own component services started")
check(#errors == 1 and errors[1]:find("D:\\Other\\TaijiHost6\\TaijiHost.exe", 1, true) ~= nil,
      "R5 #8: one report with the host conflict: " .. tostring(errors[1]))

-- R5 #9: PostSetup hands the services it starts again over to their own start: a database still
-- "start_pending" when PostSetup ends does not fail an installation that went through, as before.
multiSelectScenario()
StartSetup()
local slowStart = {}
for i = 1, 25 do slowStart[i] = "start_pending" end
serviceStateSeq["TaiJiDataSvc"] = slowStart
commands, errors = {}, {}
check(PostSetup() == true and #errors == 0 and #PendingPausedServices() == 0
      and countCommand("net.exe start TaiJiDataSvc") == 1, "R5 #9: slow start of a set-up service is not a failure")

----------------------------------------------------------------------------------------------------
-- Round 6 review regression tests: a selected service of this installation that PostSetup starts
-- again is only dropped from the restore table once the service control manager reports it running
-- (or starting, after a start command that succeeded). One that does not start is started again by
-- the restore, and when it still does not run, it stays recorded, is reported and fails PostSetup.
----------------------------------------------------------------------------------------------------

-- R6 #1: R5 #1 with TaijiHost6 failing to start every time.
multiSelectScenario({failStartService = "TaijiHost6"})
StartSetup()
commands, errors = {}, {}
check(PostSetup() == false and serviceStates["TaijiHost6"] == "stopped" and serviceStates["TaiJiDataSvc"] == "running"
      and serviceStates["TaiJiDataCollector"] == "running", "R6 #1: TaijiHost6 does not start, PostSetup fails")
check(countCommand("service start TaijiHost6") == 2 and #PendingPausedServices() == 1
      and PendingPausedServices()[1] == "TaijiHost6", "R6 #1: started again by the restore, still kept recorded")
check(#errors == 1 and errors[1]:find("TaijiHost6", 1, true) ~= nil and errors[1]:find("未能恢复运行", 1, true) ~= nil,
      "R6 #1: TaijiHost6 reported: " .. tostring(errors[1]))

-- R6 #2: the same with TaiJiDataSvc failing to start.
multiSelectScenario({failStartService = "TaiJiDataSvc"})
StartSetup()
commands, errors = {}, {}
check(PostSetup() == false and serviceStates["TaiJiDataSvc"] == "stopped" and serviceStates["TaijiHost6"] == "running"
      and serviceStates["TaiJiDataCollector"] == "running", "R6 #2: TaiJiDataSvc does not start, PostSetup fails")
check(countCommand("net.exe start TaiJiDataSvc") == 2 and #PendingPausedServices() == 1
      and PendingPausedServices()[1] == "TaiJiDataSvc", "R6 #2: started again by the restore, still kept recorded")
check(#errors == 1 and errors[1]:find("TaiJiDataSvc", 1, true) ~= nil, "R6 #2: TaiJiDataSvc reported: " .. tostring(errors[1]))

-- R6 #3: R5 #4 (collector taken over after the extraction) with TaijiHost6 failing to start: the
-- other installation's collector is not started, and one report names both.
for _, failing in ipairs({"TaijiHost6", "TaiJiDataSvc"}) do
    multiSelectScenario({failStartService = failing})
    StartSetup()
    registry[serviceKey("TaiJiDataCollector")].imagepath = FOREIGN_COLLECTOR_IMAGE
    commands, errors = {}, {}
    check(PostSetup() == false and not hasCommand("net.exe start TaiJiDataCollector")
          and serviceStates["TaiJiDataCollector"] == "stopped" and serviceStates[failing] == "stopped",
          "R6 #3 " .. failing .. ": foreign collector not started, " .. failing .. " does not start")
    local pending = table.concat(PendingPausedServices(), ",")
    check(pending:find(failing, 1, true) ~= nil and pending:find("TaiJiDataCollector", 1, true) ~= nil
          and #PendingPausedServices() == 2, "R6 #3 " .. failing .. ": both kept recorded: " .. pending)
    check(#errors == 1 and errors[1]:find("D:\\Other\\TaiJiDataClient\\bin\\nssm.exe", 1, true) ~= nil
          and errors[1]:find(failing, 1, true) ~= nil,
          "R6 #3 " .. failing .. ": one report with the conflict and the failed service: " .. tostring(errors[1]))
end

-- R6 #4: TaijiHost6 fails to start once and starts on the restore's attempt: PostSetup goes through.
do
    multiSelectScenario()
    StartSetup()
    local origExecute = installx.ProcessExecute
    local refused = false
    installx.ProcessExecute = function(command, ...)
        if not refused and command:find("service start TaijiHost6", 1, true) then
            refused = true
            table.insert(commands, "exec " .. command)
            return false
        end
        return origExecute(command, ...)
    end
    commands, errors = {}, {}
    local ok = PostSetup()
    installx.ProcessExecute = origExecute
    check(ok == true and ownRunning() and countCommand("service start TaijiHost6") == 2
          and #PendingPausedServices() == 0 and #errors == 0, "R6 #4: started on the second attempt, PostSetup succeeds")
end

-- R6 #5: the state decides, not the command's result: a start command reported failed while the
-- service runs is a confirmed start; one reported failed while it is still starting is followed by
-- the restore, which sees it running.
do
    local origExecute = installx.ProcessExecute
    installx.ProcessExecute = function(command, ...)
        local result = origExecute(command, ...)
        if command:find("net.exe start TaiJiDataSvc", 1, true) then
            return false
        end
        return result
    end
    multiSelectScenario()
    StartSetup()
    commands, errors = {}, {}
    check(PostSetup() == true and countCommand("net.exe start TaiJiDataSvc") == 1 and #PendingPausedServices() == 0,
          "R6 #5: command failed but the service runs, confirmed")
    multiSelectScenario()
    StartSetup()
    serviceStateSeq["TaiJiDataSvc"] = {"start_pending", "running"}
    commands, errors = {}, {}
    check(PostSetup() == true and countCommand("net.exe start TaiJiDataSvc") == 1 and #PendingPausedServices() == 0
          and serviceStates["TaiJiDataSvc"] == "running", "R6 #5: command failed while starting, the restore confirms it")
    multiSelectScenario()
    StartSetup()
    local stuck = {}
    for i = 1, 25 do stuck[i] = "start_pending" end
    serviceStateSeq["TaiJiDataSvc"] = stuck
    commands, errors = {}, {}
    check(PostSetup() == false and #PendingPausedServices() == 1 and PendingPausedServices()[1] == "TaiJiDataSvc"
          and #errors == 1 and errors[1]:find("TaiJiDataSvc", 1, true) ~= nil,
          "R6 #5: command failed and never leaves start_pending: kept and reported, unlike R5 #9")
    installx.ProcessExecute = origExecute
end

-- R6 #7: like R5 #9 for the host: TaijiHost6 still "start_pending" after a start command that
-- succeeded (TaijiHost6(...) returns what ProcessExecute did) is handed over, PostSetup succeeds.
multiSelectScenario()
StartSetup()
local hostStarting = {}
for i = 1, 25 do hostStarting[i] = "start_pending" end
serviceStateSeq["TaijiHost6"] = hostStarting
commands, errors = {}, {}
check(PostSetup() == true and #errors == 0 and #PendingPausedServices() == 0
      and countCommand("service start TaijiHost6") == 1, "R6 #7: slow host start after a successful command is handed over")

-- R6 #6 (as PR #35 Round 4 P1 has it): the legacy HostVM service, switched to TaijiHost.exe, does not
-- start, nor does anything named HostVM here. The legacy executables are still there (they go only
-- once TaijiHost.exe runs): the switch is undone, and the restore starts the old HostVM.exe, which
-- does not start either, so the service stays recorded and is reported.
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = false,
    services = {"HostVM"},
    failStartService = "TaijiHost6",
    files = {
        ROOT .. "\\HostVM\\HostVM.exe",
        ROOT .. "\\HostVM\\hostvm.xml",
        ROOT .. "\\HostVM\\hostvm.d",
        ROOT .. "\\HostVM\\hostvm.d\\100-tjsysid.xml",
    },
    dirFiles = {
        [ROOT .. "\\HostVM\\hostvm.d"] = {"100-tjsysid.xml"},
        [ROOT .. "\\TaijiHost6\\keelhost.d"] = {"100-tjsysid.xml.template"},
    },
})
StartSetup()
check(#PendingPausedServices() == 1 and PendingPausedServices()[1] == "HostVM", "R6 #6: running HostVM recorded")
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
files[lower(ROOT .. "\\TaijiHost6\\keelhost.default.xml")] = true
commands, errors = {}, {}
check(PostSetup() == false and hasCommand("service install TaijiHost6") and serviceStates["HostVM"] == "running",
      "R6 #6: migrated HostVM does not start, PostSetup fails")
check(countCommand("TaijiHost6\\TaijiHost.exe\" service start TaijiHost6") == 1
      and countCommand("HostVM\\HostVM.exe\" service start HostVM") == 1
      and registry[serviceKey("HostVM")].imagepath == "\"" .. ROOT .. "\\HostVM\\HostVM.exe\" daemon HostVM",
      "R6 #6: switched back after TaijiHost.exe did not start, then the old HostVM.exe started by the restore")
check(files[lower(ROOT .. "\\HostVM\\HostVM.exe")] == true and not hasCommand("delete " .. ROOT .. "\\HostVM\\HostVM.exe"),
      "R6 #6: HostVM.exe kept")
check(#PendingPausedServices() == 0 and #errors == 1 and not hasCommand("sc.exe delete HostVM"),
      "R6 #6: failure reported and old registration preserved")

-- Runs PostSetup with installx.LogPrint recording; returns its result and whether a line containing
-- every one of `patterns` was logged.
local function postSetupLogging(...)
    local patterns = {...}
    local origLog = installx.LogPrint
    local logged = false
    installx.LogPrint = function(message)
        local all = true
        for _, p in ipairs(patterns) do
            if not tostring(message):find(p, 1, true) then all = false break end
        end
        logged = logged or all
    end
    local ok = PostSetup()
    installx.LogPrint = origLog
    return ok, logged
end

-- R7 #1: R6 #7 with "continue_pending" instead: a host resuming from a pause is not a start that
-- succeeded, it is not handed over; the restore waits for it and, as it never runs, keeps and reports it.
multiSelectScenario()
StartSetup()
local hostResuming = {}
for i = 1, 40 do hostResuming[i] = "continue_pending" end
serviceStateSeq["TaijiHost6"] = hostResuming
commands, errors = {}, {}
local r7ok, r7kept = postSetupLogging("Service TaijiHost6 not confirmed started", "state=continue_pending", "command ok")
check(r7ok == false and r7kept and countCommand("service start TaijiHost6") == 1,
      "R7 #1: host still continue_pending after a successful command is not handed over, PostSetup fails")
check(#PendingPausedServices() == 1 and PendingPausedServices()[1] == "TaijiHost6"
      and #errors == 1 and errors[1]:find("TaijiHost6", 1, true) ~= nil,
      "R7 #1: kept recorded and reported: " .. tostring(errors[1]))

-- R7 #2: the same host running by the time the restore reads it again: confirmed there, not
-- started a second time, PostSetup succeeds.
multiSelectScenario()
StartSetup()
serviceStateSeq["TaijiHost6"] = {"continue_pending", "running"}
commands, errors = {}, {}
r7ok, r7kept = postSetupLogging("Service TaijiHost6 not confirmed started", "state=continue_pending")
check(r7ok == true and r7kept and ownRunning() and countCommand("service start TaijiHost6") == 1
      and #PendingPausedServices() == 0 and #errors == 0,
      "R7 #2: continue_pending then running is confirmed by the restore, PostSetup succeeds")

-- R7 #3/#4: R6 #6 with the legacy HostVM registration removed after StartSetup stopped it (absent
-- until PostSetup registers it again for TaijiHost.exe): the record follows the re-registered path as
-- it follows a migrated one, whether the start succeeds or not.
local function reregisteredHostVM(failStart)
    scenario({
        installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
        keelhostXml = false,
        services = {"TaijiHost6"},
        failStartService = failStart and "TaijiHost6" or nil,
        files = {
            ROOT .. "\\HostVM\\HostVM.exe",
            ROOT .. "\\HostVM\\hostvm.xml",
            ROOT .. "\\HostVM\\hostvm.d",
            ROOT .. "\\HostVM\\hostvm.d\\100-tjsysid.xml",
        },
        dirFiles = {
            [ROOT .. "\\HostVM\\hostvm.d"] = {"100-tjsysid.xml"},
            [ROOT .. "\\TaijiHost6\\keelhost.d"] = {"100-tjsysid.xml.template"},
        },
    })
    StartSetup()
    local recorded = #PendingPausedServices() == 1 and PendingPausedServices()[1] == "TaijiHost6"
    registry[serviceKey("TaijiHost6")] = nil
    serviceStates["TaijiHost6"] = nil
    files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
    files[lower(ROOT .. "\\TaijiHost6\\keelhost.default.xml")] = true
    -- A service registered again exists, stopped.
    local origExecute = installx.ProcessExecute
    installx.ProcessExecute = function(command, ...)
        local result = origExecute(command, ...)
        if command:find("service install TaijiHost6", 1, true) then
            serviceStates["TaijiHost6"] = "stopped"
        end
        return result
    end
    commands, errors = {}, {}
    local ok = PostSetup()
    installx.ProcessExecute = origExecute
    return recorded, ok
end

local r7recorded
r7recorded, r7ok = reregisteredHostVM(false)
check(r7recorded and r7ok == true and hasCommand("TaijiHost6\\TaijiHost.exe\" service install TaijiHost6")
      and not hasCommand("setbinpath HostVM") and serviceStates["TaijiHost6"] == "running",
      "R7 #3: HostVM registered again for TaijiHost.exe and started, PostSetup succeeds")
check(countCommand("TaijiHost6\\TaijiHost.exe\" service start TaijiHost6") == 1
      and not hasCommand("HostVM\\HostVM.exe\" service start") and #PendingPausedServices() == 0 and #errors == 0,
      "R7 #3: start confirmed and handed over, no false failure: " .. tostring(errors[1]))

r7recorded, r7ok = reregisteredHostVM(true)
check(r7recorded and r7ok == false and hasCommand("TaijiHost6\\TaijiHost.exe\" service install TaijiHost6")
      and serviceStates["TaijiHost6"] == "stopped", "R7 #4: HostVM registered again does not start, PostSetup fails")
check(countCommand("TaijiHost6\\TaijiHost.exe\" service start TaijiHost6") == 2
      and not hasCommand("HostVM\\HostVM.exe\" service start"), "R7 #4: started again from the registered path only")
check(#PendingPausedServices() == 1 and PendingPausedServices()[1] == "TaijiHost6"
      and #errors == 1 and errors[1]:find("TaijiHost6", 1, true) ~= nil,
      "R7 #4: kept recorded and reported: " .. tostring(errors[1]))

----------------------------------------------------------------------------------------------------
-- Missing-module fragment guard end-to-end (CN + EN bilingual completion notice & re-install safety)
----------------------------------------------------------------------------------------------------
local function setupMissingFragmentScenario(extra)
    local opts = {
        installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
        keelhostXml = false,
        services = {"HostVM"},
        files = {
            ROOT .. "\\HostVM\\HostVM.exe",
            ROOT .. "\\HostVM\\hostvm.xml",
            ROOT .. "\\HostVM\\hostvm.d",
            ROOT .. "\\HostVM\\hostvm.d\\100-tjsysid.xml",
            ROOT .. "\\HostVM\\hostvm.d\\200-frontsensor.xml",
            ROOT .. "\\TaijiHost6\\modules",
            ROOT .. "\\TaijiHost6\\modules\\ident",
            ROOT .. "\\TaijiHost6\\modules\\ident\\module.xml",
            ROOT .. "\\TaijiHost6\\modules\\py",
            ROOT .. "\\TaijiHost6\\modules\\py\\module.xml",
            ROOT .. "\\TaijiHost6\\modules\\TaijiMPC",
            ROOT .. "\\TaijiHost6\\modules\\TaijiMPC\\module.xml",
            ROOT .. "\\TaijiHost6\\modules\\KeelTask",
            ROOT .. "\\TaijiHost6\\modules\\KeelTask\\module.xml",
        },
        fileText = {
            [ROOT .. "\\HostVM\\hostvm.xml"] =
                '<hostvm_server><hostvm_info/></hostvm_server>',
            [ROOT .. "\\HostVM\\hostvm.d\\100-tjsysid.xml"] =
                '<hostvm_fragment><subvm_info vmtype="ident" vmname="ident" vmpath="_ident"/></hostvm_fragment>',
            [ROOT .. "\\HostVM\\hostvm.d\\200-frontsensor.xml"] =
                '<hostvm_fragment><subvm_info vmtype="SoftSensor" vmname="frontsensor" vmport="22610"/></hostvm_fragment>',
            [ROOT .. "\\TaijiHost6\\modules\\ident\\module.xml"] =
                '<module name="ident" version="0.1"><library windows="kh_ident.dll"/><vmtype name="ident"/></module>',
            [ROOT .. "\\TaijiHost6\\modules\\py\\module.xml"] =
                '<module name="py" version="3.26.12.2"><library windows="kh_py.dll"/><vmtype name="py"/></module>',
            [ROOT .. "\\TaijiHost6\\modules\\TaijiMPC\\module.xml"] =
                '<module name="TaijiMPC" version="0.1"><library windows="kh_taijimpc.dll"/><vmtype name="TaijiMPC"/></module>',
            [ROOT .. "\\TaijiHost6\\modules\\KeelTask\\module.xml"] =
                '<module name="KeelTask" version="0.1"><library windows="kh_keeltask.dll"/><vmtype name="KeelTask"/></module>',
        },
        dirFiles = {
            [ROOT .. "\\HostVM\\hostvm.d"] = {"100-tjsysid.xml", "200-frontsensor.xml"},
            [ROOT .. "\\TaijiHost6\\keelhost.d"] = {"100-tjsysid.xml.template"},
        },
        dirSubdirs = {
            [ROOT .. "\\TaijiHost6\\modules"] = {"ident", "KeelTask", "py", "TaijiMPC"},
        },
        args = {components = "TaijiMPC.KeelHost"},
    }
    if extra then
        for k, v in pairs(extra) do opts[k] = v end
    end
    scenario(opts)
end

-- Chinese locale: legacy HostVM -> TaijiHost6 migration disables 200-frontsensor.xml as .disabled,
-- keeps 100-tjsysid.xml active, and displays a concise Chinese banner on the finish screen.
setupMissingFragmentScenario()
StartSetup()
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
commands = {}
check(PostSetup() == true, "missing-module fragment migration succeeds (CN)")
check(files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\100-tjsysid.xml")] == true,
      "valid 100-tjsysid.xml migrated active")
check(not files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\200-frontsensor.xml")]
      and files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\200-frontsensor.xml.disabled")] == true,
      "missing-module 200-frontsensor.xml disabled as .disabled")
check(ui.visible["errortiplab"] == true
      and tostring(ui.text["errortiplab"]):find("已禁用 1 个缺模块旧配置", 1, true) ~= nil
      and DisplayWidthUnits(tostring(ui.text["errortiplab"])) <= 152,
      "CN finish banner shows bounded count summary: " .. tostring(ui.text["errortiplab"]))
check(tostring(ui.attributes["errortiplab.tooltip"]):find("200-frontsensor.xml", 1, true) ~= nil,
      "CN tooltip preserves full disabled filename: " .. tostring(ui.attributes["errortiplab.tooltip"]))

-- English locale: same upgrade displays bounded English summary on the finish screen and full
-- filename in tooltip & install log.
do
    local origDuiText = installx.DuiText
    local skinTexts = {
        installprogress = "Loading",
        titletext = "Taiji MPC Installation Program",
        lookprotbtn = "License Agreement",
    }
    installx.DuiText = function(name, val)
        if val == nil then return skinTexts[name] or "" end
        ui.text[name] = val
        return true
    end
    setupMissingFragmentScenario()
    StartSetup()
    files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
    commands = {}
    check(PostSetup() == true, "missing-module fragment migration succeeds (EN)")
    check(ui.visible["errortiplab"] == true
          and tostring(ui.text["errortiplab"]):find("Disabled 1 legacy config(s) (.disabled)", 1, true) ~= nil
          and DisplayWidthUnits(tostring(ui.text["errortiplab"])) <= 152,
          "EN finish banner shows bounded count summary: " .. tostring(ui.text["errortiplab"]))
    check(tostring(ui.attributes["errortiplab.tooltip"]):find("200-frontsensor.xml", 1, true) ~= nil,
          "EN tooltip preserves full disabled filename: " .. tostring(ui.attributes["errortiplab.tooltip"]))
    installx.DuiText = origDuiText
end

-- P2 #6: Bilingual (CN + EN) multi-category completion banner length boundary regression test:
-- simultaneously triggers multiple long-named disabled fragments AND multiple long-named pyhostvm
-- scripts (with kept pyhostvm). Visible errortiplab (540x46) MUST stay <= 152 display units (<= 2
-- lines in both CN and EN), while tooltip and install logs preserve EVERY full filename.
do
    local longFrags = {
        "200-plant-unit01-frontsensor-softsensor-realtime-config.xml",
        "210-plant-unit02-keelbase-historian-bridge-production.xml",
        "220-plant-unit03-rto-optimizer-nonlinear-production.xml",
        "230-plant-unit04-custom-analytics-inference-daemon.xml",
    }
    local longScripts = {
        "start_plant_unit01_legacy_controller_wrapper.py",
        "start_plant_unit02_legacy_data_monitor_daemon.py",
        "start_plant_unit03_legacy_alarm_notifier_worker.py",
    }
    local function runCombinedLongNoticeTest(langLabel, englishSkin)
        local origDuiText = installx.DuiText
        if englishSkin then
            local skinTexts = {
                installprogress = "Loading",
                titletext = "Taiji MPC Installation Program",
                lookprotbtn = "License Agreement",
            }
            installx.DuiText = function(name, val)
                if val == nil then return skinTexts[name] or "" end
                ui.text[name] = val
                return true
            end
        end
        local sitePkgs = ROOT .. "\\WinPy313\\python\\Lib\\site-packages"
        local scenarioFiles = {
            ROOT .. "\\HostVM",
            ROOT .. "\\HostVM\\HostVM.exe",
            ROOT .. "\\HostVM\\hostvm.xml",
            ROOT .. "\\HostVM\\hostvm.d",
            ROOT .. "\\TaijiHost6\\modules",
            ROOT .. "\\TaijiHost6\\modules\\ident",
            ROOT .. "\\TaijiHost6\\modules\\ident\\module.xml",
            ROOT .. "\\TaijiHost6\\modules\\py",
            ROOT .. "\\TaijiHost6\\modules\\py\\module.xml",
            sitePkgs .. "\\pyhostvm",
        }
        local scenarioText = {
            [ROOT .. "\\HostVM\\hostvm.xml"] = '<hostvm_server><hostvm_info/></hostvm_server>',
            [ROOT .. "\\TaijiHost6\\modules\\ident\\module.xml"] =
                '<module name="ident" version="0.1"><library windows="kh_ident.dll"/><vmtype name="ident"/></module>',
            [ROOT .. "\\TaijiHost6\\modules\\py\\module.xml"] =
                '<module name="py" version="3.26.12.2"><library windows="kh_py.dll"/><vmtype name="py"/></module>',
        }
        for _, f in ipairs(longFrags) do
            table.insert(scenarioFiles, ROOT .. "\\HostVM\\hostvm.d\\" .. f)
            scenarioText[ROOT .. "\\HostVM\\hostvm.d\\" .. f] =
                '<hostvm_fragment><subvm_info vmtype="SoftSensor" vmname="fs"/></hostvm_fragment>'
        end
        for _, s in ipairs(longScripts) do
            table.insert(scenarioFiles, ROOT .. "\\HostVM\\" .. s)
            scenarioText[ROOT .. "\\HostVM\\" .. s] = "from pyhostvm import tj010_start\n"
        end
        scenario({
            installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
            keelhostXml = false,
            services = {"HostVM"},
            files = scenarioFiles,
            fileText = scenarioText,
            dirFiles = {
                [ROOT .. "\\HostVM"] = longScripts,
                [ROOT .. "\\HostVM\\hostvm.d"] = longFrags,
                [ROOT .. "\\TaijiHost6\\keelhost.d"] = {"100-tjsysid.xml.template"},
            },
            dirSubdirs = {
                [ROOT .. "\\TaijiHost6\\modules"] = {"ident", "py"},
                [sitePkgs] = {"pyhostvm", "pykeelhost"},
            },
            args = {components = "TaijiMPC.KeelHost,Common.WinPy313"},
        })
        StartSetup()
        files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
        commands = {}
        check(PostSetup() == true, "P2 #6 (" .. langLabel .. "): PostSetup succeeds")
        local banner = tostring(ui.text["errortiplab"] or "")
        local tip = tostring(ui.attributes["errortiplab.tooltip"] or "")
        local joinedLogs = table.concat(logs, "\n")
        local units = DisplayWidthUnits(banner)
        check(ui.visible["errortiplab"] == true, "P2 #6 (" .. langLabel .. "): errortiplab visible")
        check(units <= 152,
              "P2 #6 (" .. langLabel .. "): banner display width " .. units .. " <= 152 for 540x46: " .. banner)
        check(banner:find("4", 1, true) ~= nil and banner:find("3", 1, true) ~= nil,
              "P2 #6 (" .. langLabel .. "): banner shows counts for both categories (4 frags, 3 scripts): " .. banner)
        for _, f in ipairs(longFrags) do
            check(tip:find(f, 1, true) ~= nil, "P2 #6 (" .. langLabel .. "): tooltip keeps full fragment " .. f)
            check(joinedLogs:find(f, 1, true) ~= nil, "P2 #6 (" .. langLabel .. "): log keeps full fragment " .. f)
        end
        for _, s in ipairs(longScripts) do
            check(tip:find(s, 1, true) ~= nil, "P2 #6 (" .. langLabel .. "): tooltip keeps full script " .. s)
            check(joinedLogs:find(s, 1, true) ~= nil, "P2 #6 (" .. langLabel .. "): log keeps full script " .. s)
        end
        installx.DuiText = origDuiText
    end
    runCombinedLongNoticeTest("CN", false)
    runCombinedLongNoticeTest("EN", true)
end

-- P2 #5 end-to-end: stray TaijiHost6\hostvm.d\ ONLY (no active XML, no legacy HostVM\ sources)
-- containing a missing-module fragment still displays completion notice on errortiplab!
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
    keelhostXml = true,
    services = {"TaijiHost6"},
    files = {
        ROOT .. "\\TaijiHost6\\keelhost.xml",
        ROOT .. "\\TaijiHost6\\keelhost.d\\100-tjsysid.xml.template",
        ROOT .. "\\TaijiHost6\\hostvm.d",
        ROOT .. "\\TaijiHost6\\hostvm.d\\200-frontsensor.xml",
        ROOT .. "\\TaijiHost6\\modules",
        ROOT .. "\\TaijiHost6\\modules\\ident",
        ROOT .. "\\TaijiHost6\\modules\\ident\\module.xml",
    },
    fileText = {
        [ROOT .. "\\TaijiHost6\\keelhost.xml"] = '<hostvm_server><hostvm_info/></hostvm_server>',
        [ROOT .. "\\TaijiHost6\\keelhost.d\\100-tjsysid.xml.template"] =
            '<hostvm_fragment><subvm_info vmtype="ident" vmname="ident"/></hostvm_fragment>',
        [ROOT .. "\\TaijiHost6\\hostvm.d\\200-frontsensor.xml"] =
            '<hostvm_fragment><subvm_info vmtype="SoftSensor" vmname="fs"/></hostvm_fragment>',
        [ROOT .. "\\TaijiHost6\\modules\\ident\\module.xml"] =
            '<module name="ident" version="0.1"><library windows="kh_ident.dll"/><vmtype name="ident"/></module>',
    },
    dirFiles = {
        [ROOT .. "\\TaijiHost6\\hostvm.d"] = {"200-frontsensor.xml"},
        [ROOT .. "\\TaijiHost6\\keelhost.d"] = {"100-tjsysid.xml.template"},
    },
    dirSubdirs = {
        [ROOT .. "\\TaijiHost6\\modules"] = {"ident"},
    },
    args = {components = "TaijiMPC.KeelHost"},
})
StartSetup()
files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
commands = {}
check(PostSetup() == true, "P2 #5 e2e: stray-only hostvm.d upgrade succeeds")
check(ui.visible["errortiplab"] == true
      and tostring(ui.text["errortiplab"]):find("已禁用 1 个缺模块旧配置", 1, true) ~= nil
      and tostring(ui.attributes["errortiplab.tooltip"]):find("200-frontsensor.xml", 1, true) ~= nil,
      "P2 #5 e2e: stray-only missing-module fragment surfaces notice on finish page: "
      .. tostring(ui.text["errortiplab"]))

-- P1 #1 end-to-end: re-install of already-upgraded machine where SiteMod is provided ONLY via
-- service ImagePath `--module-dir` while legacy HostVM\hostvm.d\ still holds 200-sitemod.xml.
scenario({
    installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313", "TaijiMPC.KeelHost"},
    keelhostXml = true,
    serviceSpecs = {
        TaijiHost6 = {"running", '"' .. ROOT .. '\\TaijiHost6\\TaijiHost.exe" --module-dir D:\\SiteMods daemon TaijiHost6'},
    },
    files = {
        ROOT .. "\\TaijiHost6\\TaijiHost.exe",
        ROOT .. "\\TaijiHost6\\keelhost.xml",
        ROOT .. "\\TaijiHost6\\keelhost.d\\200-sitemod.xml",
        ROOT .. "\\HostVM\\hostvm.d",
        ROOT .. "\\HostVM\\hostvm.d\\200-sitemod.xml",
        ROOT .. "\\TaijiHost6\\modules",
        ROOT .. "\\TaijiHost6\\modules\\ident",
        ROOT .. "\\TaijiHost6\\modules\\ident\\module.xml",
        "D:\\SiteMods",
        "D:\\SiteMods\\SiteMod",
        "D:\\SiteMods\\SiteMod\\module.xml",
    },
    fileText = {
        [ROOT .. "\\TaijiHost6\\keelhost.xml"] = '<hostvm_server><hostvm_info/></hostvm_server>',
        [ROOT .. "\\TaijiHost6\\keelhost.d\\100-tjsysid.xml.template"] =
            '<hostvm_fragment><subvm_info vmtype="ident" vmname="ident"/></hostvm_fragment>',
        [ROOT .. "\\TaijiHost6\\keelhost.d\\200-sitemod.xml"] =
            '<hostvm_fragment><subvm_info vmtype="SiteMod" vmname="s1"/></hostvm_fragment>',
        [ROOT .. "\\HostVM\\hostvm.d\\200-sitemod.xml"] =
            '<hostvm_fragment><subvm_info vmtype="SiteMod" vmname="s1"/></hostvm_fragment>',
        [ROOT .. "\\TaijiHost6\\modules\\ident\\module.xml"] =
            '<module name="ident" version="0.1"><library windows="kh_ident.dll"/><vmtype name="ident"/></module>',
        ["D:\\SiteMods\\SiteMod\\module.xml"] =
            '<module name="SiteMod" version="1.0"><library windows="kh_site.dll"/><vmtype name="SiteMod"/></module>',
    },
    dirFiles = {
        [ROOT .. "\\HostVM\\hostvm.d"] = {"200-sitemod.xml"},
        [ROOT .. "\\TaijiHost6\\keelhost.d"] = {"200-sitemod.xml"},
    },
    dirSubdirs = {
        [ROOT .. "\\TaijiHost6\\modules"] = {"ident"},
        ["D:\\SiteMods"] = {"SiteMod"},
    },
    args = {components = "TaijiMPC.KeelHost"},
})
StartSetup()
commands = {}
check(PostSetup() == true, "P1 #1 e2e: re-install with service --module-dir extension succeeds")
check(files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\200-sitemod.xml")] == true
      and not files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\200-sitemod.xml.disabled")],
      "P1 #1 e2e: active SiteMod fragment kept active during same-name re-install")
check(ui.visible["errortiplab"] ~= true,
      "P1 #1 e2e: no false disabled notice on finish page: " .. tostring(ui.text["errortiplab"]))

----------------------------------------------------------------------------------------------------
-- PR #35 Round 2 P2 #5 end-to-end: the legacy HostVM.exe service is pointed at TaijiHost.exe with its
-- --module-dir arguments kept, quoted for CommandLineToArgvW, and verified in the final ImagePath;
-- the module scan relied on exactly those, so the fragments they serve stay active.
----------------------------------------------------------------------------------------------------
local exerciseSameNameSwitch = false
local function setupModuleDirUpgrade(imagePath, extraFiles, extraText, extraSubdirs, state)
    local opts = {
        installed = {"Common.Runtime", "Common.Ident", "Common.WinPy313"},
        keelhostXml = false,
        serviceSpecs = {[imagePath:find("daemon TaijiHost6", 1, true) and "TaijiHost6" or "HostVM"] = {state or "running", imagePath}},
        files = {
            ROOT .. "\\HostVM\\HostVM.exe",
            ROOT .. "\\HostVM\\hostvm.xml",
            ROOT .. "\\HostVM\\hostvm.d",
            ROOT .. "\\HostVM\\hostvm.d\\200-frontsensor.xml",
            ROOT .. "\\HostVM\\hostvm.d\\300-site.xml",
            ROOT .. "\\TaijiHost6\\modules",
            ROOT .. "\\TaijiHost6\\modules\\ident",
            ROOT .. "\\TaijiHost6\\modules\\ident\\module.xml",
            "D:\\Site Mods",
            "D:\\Site Mods\\Site",
            "D:\\Site Mods\\Site\\module.xml",
        },
        fileText = {
            [ROOT .. "\\HostVM\\hostvm.xml"] = '<hostvm_server><hostvm_info/></hostvm_server>',
            [ROOT .. "\\HostVM\\hostvm.d\\200-frontsensor.xml"] =
                '<hostvm_fragment><subvm_info vmtype="SoftSensor" vmname="frontsensor"/></hostvm_fragment>',
            [ROOT .. "\\HostVM\\hostvm.d\\300-site.xml"] =
                '<hostvm_fragment><subvm_info vmtype="Site" vmname="site1"/></hostvm_fragment>',
            [ROOT .. "\\TaijiHost6\\modules\\ident\\module.xml"] =
                '<module name="ident" version="0.1"><library windows="kh_ident.dll"/><vmtype name="ident"/></module>',
            ["D:\\Site Mods\\Site\\module.xml"] =
                '<module name="Site" version="1.0" min_host="3.26.1.0"><library windows="kh_site.dll"/><vmtype name="Site"/></module>',
        },
        dirFiles = {
            [ROOT .. "\\HostVM\\hostvm.d"] = {"200-frontsensor.xml", "300-site.xml"},
            [ROOT .. "\\TaijiHost6\\keelhost.d"] = {"100-tjsysid.xml.template"},
        },
        dirSubdirs = {
            [ROOT .. "\\TaijiHost6\\modules"] = {"ident"},
            ["D:\\Site Mods"] = {"Site"},
        },
        args = {components = "TaijiMPC.KeelHost"},
    }
    for _, p in ipairs(extraFiles or {}) do table.insert(opts.files, p) end
    for p, t in pairs(extraText or {}) do opts.fileText[p] = t end
    for d, l in pairs(extraSubdirs or {}) do opts.dirSubdirs[d] = l end
    scenario(opts)
    if exerciseSameNameSwitch then
        -- Unit coverage of the retained same-key rollback and ImagePath race handling.
        -- The end-to-end migration cases above use the real target name, TaijiHost6.
        ActiveHostServiceName = function() return "HostVM" end
    end
    StartSetup()
    files[lower(ROOT .. "\\TaijiHost6\\TaijiHost.exe")] = true
    commands = {}
end
local hostvmKey = lower("SYSTEM\\CurrentControlSet\\Services\\HostVM")
local keelhostExe = ROOT .. "\\TaijiHost6\\TaijiHost.exe"

for _, fault in ipairs({"module", "environment"}) do
    local legacy = '"' .. ROOT .. '\\HostVM\\HostVM.exe" --module-dir "D:\\Site Mods" daemon HostVM'
    setupModuleDirUpgrade(legacy)
    local originalEnv, originalExec = installx.SetServiceEnvironment, installx.ProcessExecute
    if fault == "module" then
        setBinPath = {error = 5}
    else
        registry[hostvmKey].environment = {"OTHER=site"}
        installx.SetServiceEnvironment = function() return false end
        installx.ProcessExecute = function(cmd, ...)
            if cmd == "sc.exe delete TaijiHost6" then return true end
            return originalExec(cmd, ...)
        end
    end
    check(PostSetup() == false and serviceStates.HostVM == "running", fault .. " failure restores old host")
    setBinPath = nil
    installx.SetServiceEnvironment, installx.ProcessExecute = originalEnv, originalExec
    local originalQuery = installx.RegQueryValue
    for _, denial in ipairs({"access", "type", "target"}) do
        installx.RegQueryValue = function(root, path, name)
            if name == "PendingTaijiHost6Source" then
                if denial == "access" then return nil, 5, "key" end
                if denial == "type" then return false, "type3" end
            end
            if denial == "target" and lower(path) == serviceKey("TaijiHost6") and name == "ImagePath" then
                return nil, 5, "key"
            end
            return originalQuery(root, path, name)
        end
        check(PostSetup() == false and registry[hostvmKey].imagepath == legacy
            and not files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\300-site.xml.disabled")],
            fault .. " refuses ambiguous registration or marker: " .. denial)
    end
    local originalDelete = installx.RegDeleteValue
    installx.RegDeleteValue = function(root, path, name)
        if name == "PendingTaijiHost6Source" then
            installx.RegQueryValue = function() return nil, 5, "key" end
            return false
        end
        return originalDelete(root, path, name)
    end
    installx.RegQueryValue = originalQuery
    check(PostSetup() == false and registry[hostvmKey].imagepath == legacy,
        fault .. " cannot mistake access denied for marker deletion")
    installx.RegDeleteValue, installx.RegQueryValue = originalDelete, originalQuery
    check(PostSetup() == true and registry[serviceKey("TaijiHost6")].imagepath:find("D:\\Site Mods", 1, true)
        and files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\300-site.xml")],
        fault .. " retry preserves module path and active site fragment: " .. table.concat(errors, " | "))
    if fault == "environment" then
        check(registry[serviceKey("TaijiHost6")].environment[1] == "OTHER=site", "retry restores environment")
    end
end

do
    setupModuleDirUpgrade('"' .. ROOT .. '\\HostVM\\HostVM.exe" --module-dir "D:\\Site Mods" daemon HostVM')
    local query = installx.RegQueryValue
    installx.RegQueryValue = function(root, path, name)
        if lower(path) == hostvmKey then return nil, 5, "key" end
        return query(root, path, name)
    end
    check(PostSetup() == false and not hasCommand("service install TaijiHost6")
        and files[lower(ROOT .. "\\HostVM\\HostVM.exe")], "unreadable source blocks registration before scan")
    installx.RegQueryValue = query
end

for _, phase in ipairs({"before", "after"}) do
    local legacy = '"' .. ROOT .. '\\HostVM\\HostVM.exe" --module-dir "D:\\Site Mods" daemon HostVM'
    setupModuleDirUpgrade(legacy)
    local execute, get, query = installx.ProcessExecute, installx.RegGetValue, installx.RegQueryValue
    local denied = false
    installx.ProcessExecute = function(cmd, ...)
        if phase == "after" and cmd == "sc.exe delete HostVM" then denied = true return true end
        local result = execute(cmd, ...)
        if phase == "before" and cmd:find("service start TaijiHost6", 1, true) then denied = true end
        return result
    end
    installx.RegGetValue = function(root, path, name)
        if denied and lower(path) == hostvmKey then return nil end
        return get(root, path, name)
    end
    installx.RegQueryValue = function(root, path, name)
        if denied and lower(path) == hostvmKey then return nil, 5, "key" end
        return query(root, path, name)
    end
    check(PostSetup() == false and denied and files[lower(ROOT .. "\\HostVM\\HostVM.exe")]
        and serviceStates.HostVM == "stopped" and serviceStates.TaijiHost6 == "running"
        and registry[hostvmKey].imagepath == legacy, phase .. " delete: unreadable service keeps program")
    installx.ProcessExecute, installx.RegGetValue, installx.RegQueryValue = execute, get, query
    StartSetup()
    check(PostSetup() == true and registry[hostvmKey] == nil and not files[lower(ROOT .. "\\HostVM\\HostVM.exe")],
        phase .. " delete: retry after access restored: " .. table.concat(errors, " | "))
end

-- Reviewer's case: HostVM.exe ... --module-dir "D:\Site Mods".
setupModuleDirUpgrade('"' .. ROOT .. '\\HostVM\\HostVM.exe" --module-dir "D:\\Site Mods" daemon HostVM')
check(PostSetup() == true, "R2 P2 #5: upgrade with --module-dir succeeds: " .. table.concat(errors, " | "))
check(hasCommand('setbinpath TaijiHost6 "' .. keelhostExe .. '" --module-dir "D:\\Site Mods" daemon TaijiHost6'),
      "R2 P2 #5: the service control manager gets the --module-dir argument as written")
check(registry[serviceKey("TaijiHost6")].imagepath == '"' .. keelhostExe .. '" --module-dir "D:\\Site Mods" daemon TaijiHost6',
      "R2 P2 #5: final ImagePath keeps --module-dir: " .. tostring(registry[serviceKey("TaijiHost6")].imagepath))
check(files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\300-site.xml")] == true
      and not files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\300-site.xml.disabled")],
      "R2 P2 #5: Site fragment served through --module-dir stays active")
check(not files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\200-frontsensor.xml")]
      and files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\200-frontsensor.xml.disabled")] == true,
      "R2 P2 #5: really missing SoftSensor fragment still disabled")
check(hasCommand('capture "' .. keelhostExe .. '" version'), "R2 P2 #5: host version read from the installed TaijiHost.exe")

-- A trailing backslash, a second directory in the --module-dir= form, an argument with a quote:
-- every argument is carried over as written, every value comes back unchanged and in order, and
-- nothing more.
setupModuleDirUpgrade('"' .. ROOT .. '\\HostVM\\HostVM.exe" --module-dir "D:\\Site Mods\\\\" --module-dir=D:\\More '
                      .. '--module-dir "D:\\q\\"x" daemon HostVM',
                      {"D:\\More", 'D:\\q"x'}, nil, {["D:\\More"] = {}, ['D:\\q"x'] = {}})
check(PostSetup() == true, "R2 P2 #5: upgrade with tricky --module-dir values succeeds: " .. table.concat(errors, " | "))
do
    local image = registry[serviceKey("TaijiHost6")].imagepath
    check(image == '"' .. keelhostExe .. '" --module-dir "D:\\Site Mods\\\\" --module-dir=D:\\More --module-dir "D:\\q\\"x" daemon TaijiHost6',
          "R2 P2 #5: final ImagePath keeps a trailing backslash and a quote escaped: " .. tostring(image))
    local args = argv(image)
    check(#args == 8 and args[3] == "D:\\Site Mods\\" and args[4] == "--module-dir=D:\\More" and args[6] == 'D:\\q"x'
          and args[7] == "daemon" and args[8] == "TaijiHost6", "R2 P2 #5: CommandLineToArgvW reads each value back")
end
check(files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\300-site.xml")] == true, "R2 P2 #5: Site fragment stays active")

-- An ImagePath whose --module-dir cannot be read: the scan keeps every fragment, and the service is
-- not rewritten (that could drop a site module directory): setup fails with the reason.
setupModuleDirUpgrade('"' .. ROOT .. '\\HostVM\\HostVM.exe" --module-dir "D:\\Site Mods daemon HostVM')
check(PostSetup() == false, "R2 P2 #5: unreadable --module-dir fails setup")
check(not hasCommand("setbinpath HostVM"), "R2 P2 #5: service left unchanged")
check(registry[hostvmKey].imagepath:find("HostVM.exe", 1, true) ~= nil, "R2 P2 #5: old ImagePath intact")
check(#errors >= 1 and errors[#errors]:find("--module-dir", 1, true) ~= nil and errors[#errors]:find("TaijiHost6", 1, true) ~= nil,
      "R2 P2 #5: reason shown: " .. tostring(errors[#errors]))
check(files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\200-frontsensor.xml")] == true
      and not files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\200-frontsensor.xml.disabled")],
      "R2 P2 #5: incomplete scan disabled nothing")

-- A command line stored without the arguments: the final ImagePath is verified, not just the
-- executable, and the one found is put back.
do
    local legacy = '"' .. ROOT .. '\\HostVM\\HostVM.exe" --module-dir "D:\\Site Mods" daemon HostVM'
    setupModuleDirUpgrade(legacy)
    setBinPath = function(_, binPath)
        if binPath:find("TaijiHost.exe", 1, true) then return '"' .. keelhostExe .. '" daemon HostVM' end
        return binPath
    end
    local ok = PostSetup()
    check(ok == false and errors[#errors]:find("--module-dir", 1, true) ~= nil,
          "R2 P2 #5: ImagePath without the expected --module-dir fails setup: " .. tostring(errors[#errors]))
    check(registry[hostvmKey].imagepath == legacy and serviceStates["HostVM"] == "running",
          "R2 P2 #5: the old ImagePath is back and the service runs it again")
end

-- An already-upgraded TaijiHost.exe service keeps its ImagePath untouched.
setupModuleDirUpgrade('"' .. keelhostExe .. '" --module-dir "D:\\Site Mods" daemon TaijiHost6')
check(PostSetup() == true and not hasCommand("setbinpath TaijiHost6")
      and registry[serviceKey("TaijiHost6")].imagepath == '"' .. keelhostExe .. '" --module-dir "D:\\Site Mods" daemon TaijiHost6',
      "R2 P2 #5: service already on TaijiHost.exe is not rewritten")

----------------------------------------------------------------------------------------------------
-- PR #35 Round 3 P1 #1: a legacy service started with --module-dir "%SITE%\Mods". This installer's
-- own SITE ("D:\Private Dir", with a blank) is not the system's ("E:\Site Root"), which the service
-- control manager expands the ImagePath with when it starts the service. ProcessExecute expands
-- %VAR% in the whole command with the installer's environment (the mock does as InstallXpress.cpp
-- does), so the command line must never go through it: it goes to the service control manager as
-- written, and when it does not read back as written the old one is put back and the paused
-- service runs it again.
----------------------------------------------------------------------------------------------------
exerciseSameNameSwitch = true
local siteImage = '"' .. ROOT .. '\\HostVM\\HostVM.exe" --module-dir "%SITE%\\Mods" daemon HostVM'
local siteKeelHost = '"' .. keelhostExe .. '" --module-dir "%SITE%\\Mods" daemon HostVM'
local legacyHostExe = ROOT .. "\\HostVM\\HostVM.exe"
local function setupSiteUpgrade(imagePath, extraFiles, state)
    setupModuleDirUpgrade(imagePath or siteImage, extraFiles, nil, nil, state)
    procEnv = {SITE = "D:\\Private Dir"}
    registry[lower("SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment")] = {site = "E:\\Site Root"}
end
-- The old HostVM.exe service, as it was paused, runs again from its own ImagePath; TaijiHost.exe is
-- not started, and the legacy executables are kept for it.
local function oldServiceRestored(imagePath)
    return registry[hostvmKey].imagepath == imagePath and serviceStates["HostVM"] == "running"
        and hasCommand('"' .. legacyHostExe .. '" service start HostVM')
        and not hasCommand('"' .. keelhostExe .. '" service start HostVM')
        and files[lower(legacyHostExe)] == true and not hasCommand("delete " .. legacyHostExe)
        and #PendingPausedServices() == 0
end

-- The mock expands as ProcessExecute does: what an sc.exe command line would have written.
setupSiteUpgrade()
installx.ProcessExecute('sc.exe config HostVM binPath= "\\"' .. keelhostExe .. '\\" --module-dir \\"%SITE%\\Mods\\" daemon HostVM"')
check(hasCommand('exec sc.exe config HostVM binPath= "\\"' .. keelhostExe .. '\\" --module-dir \\"D:\\Private Dir\\Mods\\" daemon HostVM"'),
      "R3 P1 #1: ProcessExecute expands %SITE% with this installer's own value")

setupSiteUpgrade()
check(PostSetup() == true, "R3 P1 #1: upgrade with --module-dir \"%SITE%\\Mods\" succeeds: " .. table.concat(errors, " | "))
check(registry[hostvmKey].imagepath == siteKeelHost,
      "R3 P1 #1: %SITE% stays in the ImagePath for the service control manager: " .. tostring(registry[hostvmKey].imagepath))
check(hasCommand("setbinpath HostVM " .. siteKeelHost) and not hasCommand("sc.exe config") and not hasCommand("Private"),
      "R3 P1 #1: written through ServiceSetBinaryPath, never through ProcessExecute")
check(files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\200-frontsensor.xml")] == true
      and not files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\200-frontsensor.xml.disabled")],
      "R3 P1 #1: the scan cannot tell what %SITE% is for the service, so no fragment is disabled")
check(serviceStates["HostVM"] == "running" and hasCommand('"' .. keelhostExe .. '" service start HostVM')
      and hasCommand("delete " .. legacyHostExe) and #PendingPausedServices() == 0,
      "R3 P1 #1: TaijiHost.exe started, legacy executables removed after the switch")

-- Written, but read back differently (here: expanded): the old ImagePath, %SITE% included, is put
-- back, and the paused service runs it again.
setupSiteUpgrade()
setBinPath = function(_, binPath)
    if binPath:find("TaijiHost.exe", 1, true) then return (binPath:gsub("%%SITE%%", "D:\\Private Dir")) end
    return binPath
end
check(PostSetup() == false, "R3 P1 #1: ImagePath read back differently fails setup")
check(oldServiceRestored(siteImage), "R3 P1 #1: old ImagePath and running state restored after the failed read-back: "
      .. tostring(registry[hostvmKey].imagepath) .. " / " .. tostring(serviceStates["HostVM"]))
check(hasCommand("setbinpath HostVM " .. siteImage) and #errors >= 1
      and errors[#errors]:find(siteKeelHost, 1, true) ~= nil,
      "R3 P1 #1: put back through ServiceSetBinaryPath, failure reported with the expected command line: " .. tostring(errors[#errors]))

-- Not written at all (the service control manager refuses): nothing to put back, the old service
-- runs again.
setupSiteUpgrade()
setBinPath = {error = 5}
check(PostSetup() == false and errors[#errors]:find("error 5", 1, true) ~= nil,
      "R3 P1 #1: refused write fails setup with its error: " .. tostring(errors[#errors]))
check(oldServiceRestored(siteImage) and not hasCommand("setbinpath HostVM " .. siteImage),
      "R3 P1 #1: refused write leaves the old ImagePath and runs the old service again")

-- Written differently and then the old one cannot be put back either: both are reported, and the
-- service, whose ImagePath is no longer the one paused, is not started from it.
setupSiteUpgrade()
setBinPath = function(_, binPath)
    if binPath:find("TaijiHost.exe", 1, true) then return '"' .. keelhostExe .. '" daemon HostVM' end
    return nil, 5
end
check(PostSetup() == false, "R3 P1 #1: failed rollback fails setup")
check(errors[#errors]:find(siteImage, 1, true) ~= nil and errors[#errors]:find("error 5", 1, true) ~= nil
      and #PendingPausedServices() == 1 and not hasCommand('"' .. legacyHostExe .. '" service start'),
      "R3 P1 #1: failed rollback reported with the ImagePath to restore: " .. tostring(errors[#errors]))

-- What cannot be written as it is meant is refused before anything is written: a control
-- character, % in a REG_SZ ImagePath (it would be expanded once stored as REG_EXPAND_SZ), and an
-- ImagePath changed since the module scan read it.
setupSiteUpgrade('"' .. legacyHostExe .. '" --module-dir "D:\\Tab\there" daemon HostVM')
check(PostSetup() == false and not hasCommand("setbinpath") and errors[#errors]:find("control character", 1, true) ~= nil,
      "R3 P1 #1: control character refused before writing: " .. tostring(errors[#errors]))
check(oldServiceRestored('"' .. legacyHostExe .. '" --module-dir "D:\\Tab\there" daemon HostVM'),
      "R3 P1 #1: refused command line leaves the old service running")

setupSiteUpgrade()
imagePathKind = "sz"
check(PostSetup() == false and not hasCommand("setbinpath") and errors[#errors]:find("REG_EXPAND_SZ", 1, true) ~= nil,
      "R3 P1 #1: % in a REG_SZ ImagePath refused before writing: " .. tostring(errors[#errors]))
check(oldServiceRestored(siteImage), "R3 P1 #1: REG_SZ ImagePath left as it was, service running again")

-- The --module-dir of the same HostVM.exe changed after the module scan (PR #35 Round 4 P2): the
-- modules are scanned again before anything is written. That scan cannot tell what %SITE% is for
-- the service, so the fragment the first one disabled is put back, and the service gets the
-- arguments as they are now.
setupSiteUpgrade('"' .. legacyHostExe .. '" --module-dir "D:\\Site Mods" daemon HostVM')
do
    local removeStale = RemoveStaleHostFiles
    local disabledAtScan
    RemoveStaleHostFiles = function(...)
        disabledAtScan = files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\200-frontsensor.xml.disabled")] == true
        registry[hostvmKey].imagepath = siteImage
        return removeStale(...)
    end
    local ok = PostSetup()
    RemoveStaleHostFiles = removeStale
    check(ok == true and disabledAtScan and registry[hostvmKey].imagepath == siteKeelHost
          and hasCommand("setbinpath HostVM " .. siteKeelHost) and not hasCommand("setbinpath HostVM " .. '"' .. keelhostExe .. '" --module-dir "D:\\Site Mods"'),
          "PR35 R4 P2: ImagePath changed after the scan: scanned again, written as it is now: "
          .. tostring(registry[hostvmKey].imagepath) .. " | " .. table.concat(errors, " | "))
    check(files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\200-frontsensor.xml")] == true
          and not files[lower(ROOT .. "\\TaijiHost6\\keelhost.d\\200-frontsensor.xml.disabled")]
          and ui.visible["errortiplab"] ~= true,
          "PR35 R4 P2: the fragment the first scan disabled is back, no disabled notice: " .. tostring(ui.text["errortiplab"]))
    check(serviceStates["HostVM"] == "running" and #PendingPausedServices() == 0, "PR35 R4 P2: TaijiHost.exe runs")
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 4 P1: the legacy executables (HostVM.exe, hostctrl.exe, pyhostvm) go only once the
-- host service runs TaijiHost.exe and is handed over. Until then the switch can be undone, the old
-- HostVM.exe still being there; once it runs, a file that cannot be deleted fails the setup but
-- leaves TaijiHost.exe running, never stopped nor refused as changed by someone else.
----------------------------------------------------------------------------------------------------
local hostctrlExe = ROOT .. "\\HostVM\\hostctrl.exe"
local keelhostStart = '"' .. keelhostExe .. '" service start HostVM'
local keelhostStop = '"' .. keelhostExe .. '" service stop HostVM'
local legacyStart = '"' .. legacyHostExe .. '" service start HostVM'
-- PostSetup with FilePathDelete refusing the paths in `refused` (a file in use).
local function postSetupRefusingDelete(refused)
    local origDelete = installx.FilePathDelete
    installx.FilePathDelete = function(path)
        for _, p in ipairs(refused) do
            if lower(path) == lower(p) then
                table.insert(commands, "delete refused " .. path)
                return false
            end
        end
        return origDelete(path)
    end
    local ok = PostSetup()
    installx.FilePathDelete = origDelete
    return ok
end
-- PostSetup with `onStart(command)` run instead of the TaijiHost.exe start, which then reports failure.
local function postSetupFailingKeelHostStart(onStart)
    local origExecute = installx.ProcessExecute
    installx.ProcessExecute = function(command, ...)
        if command == keelhostStart then
            table.insert(commands, "exec " .. command)
            if onStart then onStart() end
            return false
        end
        return origExecute(command, ...)
    end
    local ok = PostSetup()
    installx.ProcessExecute = origExecute
    return ok
end
-- The service runs TaijiHost.exe from `image`, handed over: nothing to restore, the old one not started.
local function keelHostRunning(image)
    return registry[hostvmKey].imagepath == image and serviceStates["HostVM"] == "running"
        and #PendingPausedServices() == 0 and hasCommand(keelhostStart) and not hasCommand(legacyStart)
end
-- The old HostVM.exe service runs again from `image` after TaijiHost.exe did not start; the legacy
-- executables are all kept.
local function switchedBack(image)
    return registry[hostvmKey].imagepath == image and serviceStates["HostVM"] == "running"
        and #PendingPausedServices() == 0 and firstIndex(keelhostStart) < firstIndex("setbinpath HostVM " .. image)
        and firstIndex("setbinpath HostVM " .. image) < firstIndex(legacyStart)
        and files[lower(legacyHostExe)] == true and not hasCommand("delete " .. legacyHostExe)
        and not hasCommand("delete " .. hostctrlExe)
end
local function reportedChanged()
    return errors[#errors]:find("可执行路径已变更", 1, true) ~= nil
        or errors[#errors]:find("属于另一处安装", 1, true) ~= nil
end

-- Success: ImagePath written and read back, TaijiHost.exe started and confirmed running (handed
-- over), and only then RemoveLegacyHostFiles and its deletes.
setupSiteUpgrade(nil, {hostctrlExe})
do
    local origRemove = RemoveLegacyHostFiles
    local seen
    RemoveLegacyHostFiles = function(...)
        seen = {state = serviceStates["HostVM"], image = registry[hostvmKey].imagepath, at = #commands,
                pending = #PendingPausedServices(), exe = files[lower(legacyHostExe)]}
        return origRemove(...)
    end
    local ok = PostSetup()
    RemoveLegacyHostFiles = origRemove
    check(ok == true and seen ~= nil and seen.state == "running" and seen.image == siteKeelHost
          and seen.pending == 0 and seen.exe == true,
          "PR35 R4 P1: RemoveLegacyHostFiles called with TaijiHost.exe running and handed over, HostVM.exe still there")
    check(firstIndex("setbinpath HostVM " .. siteKeelHost) < firstIndex(keelhostStart)
          and firstIndex(keelhostStart) <= seen.at and seen.at < firstIndex("delete " .. legacyHostExe)
          and firstIndex("delete " .. legacyHostExe) < firstIndex("delete " .. hostctrlExe),
          "PR35 R4 P1: write, start, then RemoveLegacyHostFiles, then HostVM.exe and hostctrl.exe deleted")
end

-- The first legacy file cannot be deleted: setup fails on it alone, TaijiHost.exe keeps running.
setupSiteUpgrade(nil, {hostctrlExe})
check(postSetupRefusingDelete({legacyHostExe}) == false and keelHostRunning(siteKeelHost),
      "PR35 R4 P1: HostVM.exe in use, TaijiHost.exe still runs, nothing left stopped: " .. tostring(serviceStates["HostVM"]))
check(#errors >= 1 and errors[#errors]:find(legacyHostExe, 1, true) ~= nil and not reportedChanged()
      and errors[#errors]:find("未能恢复运行", 1, true) == nil,
      "PR35 R4 P1: only the file is reported, no false path change: " .. tostring(errors[#errors]))

-- HostVM.exe deleted, hostctrl.exe in use: the old program is gone, TaijiHost.exe runs.
setupSiteUpgrade(nil, {hostctrlExe})
check(postSetupRefusingDelete({hostctrlExe}) == false and keelHostRunning(siteKeelHost)
      and files[lower(legacyHostExe)] == false and files[lower(hostctrlExe)] == true,
      "PR35 R4 P1: hostctrl.exe in use after HostVM.exe went, TaijiHost.exe still runs")
check(errors[#errors]:find(hostctrlExe, 1, true) ~= nil and not reportedChanged(),
      "PR35 R4 P1: hostctrl.exe reported: " .. tostring(errors[#errors]))

-- The executables gone, the pyhostvm cleanup fails (RemoveLegacyHostFiles' last step): the same.
setupSiteUpgrade(nil, {hostctrlExe})
do
    local origRemove = RemoveLegacyHostFiles
    local pyhostvm = ROOT .. "\\WinPy313\\python\\Lib\\site-packages\\pyhostvm"
    RemoveLegacyHostFiles = function(...)
        assert(origRemove(...))
        return false, "无法删除旧版本留下的宿主文件: " .. pyhostvm
    end
    local ok = PostSetup()
    RemoveLegacyHostFiles = origRemove
    check(ok == false and keelHostRunning(siteKeelHost) and files[lower(hostctrlExe)] == false
          and errors[#errors]:find(pyhostvm, 1, true) ~= nil and not reportedChanged(),
          "PR35 R4 P1: pyhostvm not removable, TaijiHost.exe still runs: " .. tostring(errors[#errors]))
end

-- TaijiHost.exe does not start after the switch: the ImagePath goes back exactly as it was (%SITE%
-- included), the old HostVM.exe runs again, nothing of it was deleted.
setupSiteUpgrade(nil, {hostctrlExe})
check(postSetupFailingKeelHostStart() == false and switchedBack(siteImage),
      "PR35 R4 P1: TaijiHost.exe does not start: switched back, old service running: "
      .. tostring(registry[hostvmKey].imagepath) .. " / " .. tostring(serviceStates["HostVM"]))
check(errors[#errors]:find("TaijiHost.exe", 1, true) ~= nil and errors[#errors]:find(siteImage, 1, true) ~= nil
      and not reportedChanged(), "PR35 R4 P1: failed start reported with the ImagePath put back: " .. tostring(errors[#errors]))

-- Still "start_pending" after a start reported failed: waited for, stopped, then switched back.
setupSiteUpgrade(nil, {hostctrlExe})
check(postSetupFailingKeelHostStart(function() serviceStates["HostVM"] = "start_pending" end) == false
      and switchedBack(siteImage) and firstIndex(keelhostStop) < firstIndex("setbinpath HostVM " .. siteImage),
      "PR35 R4 P1: a start stuck in start_pending is stopped before the switch is undone")

-- Stopped by an administrator before the upgrade (nothing recorded): switched back, left stopped.
setupSiteUpgrade(nil, {hostctrlExe}, "stopped")
check(#PendingPausedServices() == 0 and postSetupFailingKeelHostStart() == false
      and registry[hostvmKey].imagepath == siteImage and serviceStates["HostVM"] == "stopped"
      and hasCommand("setbinpath HostVM " .. siteImage) and not hasCommand(legacyStart)
      and files[lower(legacyHostExe)] == true and not hasCommand("delete " .. legacyHostExe),
      "PR35 R4 P1: a HostVM that was stopped is switched back and stays stopped: " .. tostring(serviceStates["HostVM"]))
check(errors[#errors]:find(siteImage, 1, true) ~= nil, "PR35 R4 P1: reported: " .. tostring(errors[#errors]))

-- TaijiHost.exe does not start and the ImagePath is no longer the one written (another executable,
-- set by someone else meanwhile): not undone, not started, refused as changed, files kept.
setupSiteUpgrade(nil, {hostctrlExe})
do
    local other = '"' .. ROOT .. '\\HostVM\\Other.exe" daemon HostVM'
    check(postSetupFailingKeelHostStart(function() registry[hostvmKey].imagepath = other end) == false
          and registry[hostvmKey].imagepath == other and not hasCommand("setbinpath HostVM " .. siteImage)
          and not hasCommand(legacyStart) and serviceStates["HostVM"] == "stopped" and #PendingPausedServices() == 1
          and files[lower(legacyHostExe)] == true and not hasCommand("delete " .. legacyHostExe),
          "PR35 R4 P1: an ImagePath changed by someone else is neither undone nor started")
    check(reportedChanged() and errors[#errors]:find("Other.exe", 1, true) ~= nil,
          "PR35 R4 P1: refused as changed: " .. tostring(errors[#errors]))
end

-- The same change while TaijiHost.exe starts fine (before the start is confirmed): not handed over,
-- the legacy files kept, and the restore refuses the changed service.
setupSiteUpgrade(nil, {hostctrlExe})
do
    local other = '"' .. ROOT .. '\\HostVM\\Other.exe" daemon HostVM'
    local origExecute = installx.ProcessExecute
    installx.ProcessExecute = function(command, ...)
        local result = origExecute(command, ...)
        if command == keelhostStart then registry[hostvmKey].imagepath = other end
        return result
    end
    local ok = PostSetup()
    installx.ProcessExecute = origExecute
    check(ok == false and registry[hostvmKey].imagepath == other and #PendingPausedServices() == 1
          and files[lower(legacyHostExe)] == true and not hasCommand("delete " .. legacyHostExe) and reportedChanged(),
          "PR35 R4 P1: changed during the start: not handed over, files kept, refused: " .. tostring(errors[#errors]))
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 4 P2: the module scan is checked against the service before it starts, whichever
-- executable it runs. The reviewer's case: the service already runs TaijiHost.exe, and in
-- RemoveStaleHostFiles (after the scan) the same executable gets --module-dir "D:\Site Mods", which
-- provides Site: scanned again, and 300-site.xml, disabled by the first scan, is active again.
----------------------------------------------------------------------------------------------------
local siteFragment = lower(ROOT .. "\\TaijiHost6\\keelhost.d\\300-site.xml")
local frontFragment = lower(ROOT .. "\\TaijiHost6\\keelhost.d\\200-frontsensor.xml")
local keelhostPlain = '"' .. keelhostExe .. '" daemon HostVM'
local keelhostSite = '"' .. keelhostExe .. '" --module-dir "D:\\Site Mods" daemon HostVM'
-- PostSetup with `change()` run as RemoveStaleHostFiles starts; returns its result and whether
-- 300-site.xml was disabled by then (by the first scan).
local function postSetupChangingScope(change)
    local removeStale = RemoveStaleHostFiles
    local siteDisabledAtScan
    RemoveStaleHostFiles = function(...)
        siteDisabledAtScan = files[siteFragment .. ".disabled"] == true and files[siteFragment] ~= true
        change()
        return removeStale(...)
    end
    local ok = PostSetup()
    RemoveStaleHostFiles = removeStale
    return ok, siteDisabledAtScan
end
local function finishNotice()
    return tostring(ui.attributes["errortiplab.tooltip"] or "") .. " | " .. tostring(ui.text["errortiplab"] or "")
end

setupModuleDirUpgrade(keelhostPlain)
do
    local ok, disabledAtScan = postSetupChangingScope(function() registry[hostvmKey].imagepath = keelhostSite end)
    check(ok == true and disabledAtScan == true, "PR35 R4 P2: arguments added after the scan, PostSetup succeeds: "
          .. table.concat(errors, " | "))
    check(files[siteFragment] == true and not files[siteFragment .. ".disabled"],
          "PR35 R4 P2: 300-site.xml active again, no 300-site.xml.disabled left")
    check(files[frontFragment] ~= true and files[frontFragment .. ".disabled"] == true,
          "PR35 R4 P2: the really missing SoftSensor fragment stays disabled")
    check(ui.visible["errortiplab"] == true and finishNotice():find("200-frontsensor.xml", 1, true) ~= nil
          and finishNotice():find("300-site.xml", 1, true) == nil and finishNotice():find("1", 1, true) ~= nil,
          "PR35 R4 P2: the finish page lists frontsensor only: " .. finishNotice())
    check(registry[hostvmKey].imagepath == keelhostSite and not hasCommand("setbinpath")
          and serviceStates["HostVM"] == "running" and #PendingPausedServices() == 0
          and hasCommand('capture "' .. keelhostExe .. '" version'),
          "PR35 R4 P2: the service, untouched, runs with the arguments scanned")
end

-- Reverse: scanned with D:\Site Mods, then --module-dir removed: 300-site.xml is disabled, as the
-- service no longer searches there, and listed.
setupModuleDirUpgrade(keelhostSite)
do
    local ok, disabledAtScan = postSetupChangingScope(function() registry[hostvmKey].imagepath = keelhostPlain end)
    check(ok == true and disabledAtScan == false and files[siteFragment] ~= true
          and files[siteFragment .. ".disabled"] == true,
          "PR35 R4 P2 reverse: 300-site.xml disabled once the service no longer searches D:\\Site Mods")
    check(finishNotice():find("300-site.xml", 1, true) ~= nil and finishNotice():find("200-frontsensor.xml", 1, true) ~= nil,
          "PR35 R4 P2 reverse: both listed: " .. finishNotice())
    check(registry[hostvmKey].imagepath == keelhostPlain and serviceStates["HostVM"] == "running", "PR35 R4 P2 reverse: running")
end

-- The environment counts as well: the system KEELHOST_MODULE_PATH set to D:\Site Mods after the scan.
setupModuleDirUpgrade(keelhostPlain)
do
    local envKey = lower("SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment")
    local ok = postSetupChangingScope(function() registry[envKey] = {keelhost_module_path = "D:\\Site Mods"} end)
    check(ok == true and files[siteFragment] == true and not files[siteFragment .. ".disabled"]
          and finishNotice():find("300-site.xml", 1, true) == nil,
          "PR35 R4 P2: KEELHOST_MODULE_PATH changed after the scan: 300-site.xml active again: " .. finishNotice())
end

-- The legacy HostVM.exe gets the arguments after the scan: the same, and the switch writes them.
setupModuleDirUpgrade('"' .. legacyHostExe .. '" daemon HostVM')
do
    local legacySite = '"' .. legacyHostExe .. '" --module-dir "D:\\Site Mods" daemon HostVM'
    local ok, disabledAtScan = postSetupChangingScope(function() registry[hostvmKey].imagepath = legacySite end)
    check(ok == true and disabledAtScan == true and files[siteFragment] == true and not files[siteFragment .. ".disabled"]
          and registry[hostvmKey].imagepath == keelhostSite and serviceStates["HostVM"] == "running",
          "PR35 R4 P2: legacy HostVM.exe with arguments added after the scan: scanned again, switched with them")
end

-- Another executable after the scan (TaijiHost.exe -> HostVM.exe, both in this root): refused as
-- before, nothing written or started, the fragments as the first scan left them. Since PR #35
-- Round 7 P1 the service is left as found at once: the restore reports it with that message, once,
-- instead of refusing it as changed when it comes to start it.
setupModuleDirUpgrade(keelhostPlain)
do
    local other = '"' .. legacyHostExe .. '" --module-dir "D:\\Site Mods" daemon HostVM'
    local ok = postSetupChangingScope(function() registry[hostvmKey].imagepath = other end)
    check(ok == false and registry[hostvmKey].imagepath == other and not hasCommand("setbinpath")
          and not hasCommand("service start HostVM") and serviceStates["HostVM"] == "stopped"
          and #PendingPausedServices() == 1, "PR35 R4 P2: another executable after the scan: not changed, not started")
    check(errors[#errors]:find("另一个可执行文件", 1, true) ~= nil
          and select(2, errors[#errors]:gsub("另一个可执行文件", "")) == 1
          and files[siteFragment .. ".disabled"] == true and files[legacyHostExe:lower()] == true,
          "PR35 R4 P2: refused and reported: " .. tostring(errors[#errors]))
end

-- A fragment that cannot be put back: setup fails with it (fail closed), nothing reported done.
setupModuleDirUpgrade(keelhostPlain)
do
    local origMove = installx.FilePathMove
    installx.FilePathMove = function(src, dst)
        if lower(dst) == siteFragment then
            table.insert(commands, "move refused " .. src .. " -> " .. dst)
            return false, 5
        end
        return origMove(src, dst)
    end
    local ok = postSetupChangingScope(function() registry[hostvmKey].imagepath = keelhostSite end)
    installx.FilePathMove = origMove
    check(ok == false and errors[#errors]:find("调整配置片段失败", 1, true) ~= nil
          and errors[#errors]:find("300-site.xml", 1, true) ~= nil and files[siteFragment .. ".disabled"] == true,
          "PR35 R4 P2: a fragment that cannot be put back fails setup: " .. tostring(errors[#errors]))
end

-- A re-install: keelhost.d already holds the fragments an earlier setup migrated (as the legacy
-- HostVM\hostvm.d names them), the service runs TaijiHost.exe. The first scan disables 300-site.xml in
-- place; the arguments added after it put it back.
setupModuleDirUpgrade(keelhostPlain)
do
    local dir = ROOT .. "\\TaijiHost6\\keelhost.d"
    files[lower(ROOT .. "\\TaijiHost6\\keelhost.xml")] = true
    fileText[lower(ROOT .. "\\TaijiHost6\\keelhost.xml")] = '<hostvm_server><hostvm_info/></hostvm_server>'
    dirFiles[lower(dir)] = {"100-tjsysid.xml.template", "200-frontsensor.xml", "300-site.xml"}
    for _, name in ipairs({"200-frontsensor.xml", "300-site.xml"}) do
        files[lower(dir .. "\\" .. name)] = true
        fileText[lower(dir .. "\\" .. name)] = fileText[lower(ROOT .. "\\HostVM\\hostvm.d\\" .. name)]
    end
    local ok, disabledAtScan = postSetupChangingScope(function() registry[hostvmKey].imagepath = keelhostSite end)
    check(ok == true and disabledAtScan == true and files[siteFragment] == true and not files[siteFragment .. ".disabled"]
          and files[frontFragment] ~= true and files[frontFragment .. ".disabled"] == true,
          "PR35 R4 P2: re-install, fragments kept in place: 300-site.xml active again, SoftSensor still disabled")
    local keptInPlace = false
    for _, line in ipairs(logs) do
        if line:find("Keep existing KeelHost fragments", 1, true) then keptInPlace = true end
    end
    check(keptInPlace, "PR35 R4 P2: re-install goes through the fragments kept in place")
    check(finishNotice():find("300-site.xml", 1, true) == nil and finishNotice():find("200-frontsensor.xml", 1, true) ~= nil
          and serviceStates["HostVM"] == "running" and not hasCommand("copy " .. ROOT .. "\\HostVM\\hostvm.d"),
          "PR35 R4 P2: re-install, finish page lists frontsensor only: " .. finishNotice())
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 5 P1 #1: a start command that returns true says only that waiting for it went as
-- it should (ProcessExecute), not that the service started. A service switched here from the
-- legacy HostVM.exe is handed over, and the legacy executables removed, only once the service
-- control manager reports it running from TaijiHost.exe: "start_pending" is waited for, its
-- ImagePath read again at every poll; one that stops, or is still starting when the wait ends, is
-- switched back with nothing of the old program removed. A service not switched here keeps the
-- convention of every service set up again (handed over while starting after a command that
-- succeeded), and its leftover legacy executables go only once it runs.
----------------------------------------------------------------------------------------------------
-- PostSetup whose TaijiHost.exe start command succeeds, the service then reading as `states` (a
-- list read one state per query, the last one staying; or one state that stays until a stop).
-- `onQuery(n, state)` runs on the n-th state query of HostVM after the start. Returns the result,
-- one record per RemoveLegacyHostFiles call (the state then, the states not read yet, the entries
-- still recorded, whether HostVM.exe was still there), the number of state queries before the
-- TaijiHost.exe stop command (nil without one), and the entries recorded at each "start_pending".
local function postSetupStartReading(states, onQuery)
    local origExecute, origState, origRemove = installx.ProcessExecute, installx.ServiceState, RemoveLegacyHostFiles
    local started, queries, removals, stopAt, recordedWhileStarting = false, 0, {}, nil, {}
    installx.ProcessExecute = function(command, ...)
        local result = origExecute(command, ...)
        if command == keelhostStart then
            started = true
            serviceStateSeq["HostVM"] = {}
            if type(states) == "table" then
                for _, st in ipairs(states) do table.insert(serviceStateSeq["HostVM"], st) end
            else
                serviceStates["HostVM"] = states
            end
            return true
        end
        if command == keelhostStop and stopAt == nil then
            stopAt = queries
        end
        return result
    end
    installx.ServiceState = function(name)
        local state, err = origState(name)
        if started and name == "HostVM" then
            queries = queries + 1
            if state == "start_pending" then
                table.insert(recordedWhileStarting, #PendingPausedServices())
            end
            if onQuery then onQuery(queries, state) end
        end
        return state, err
    end
    RemoveLegacyHostFiles = function(...)
        table.insert(removals, {state = serviceStates["HostVM"], left = #(serviceStateSeq["HostVM"] or {}),
                                pending = #PendingPausedServices(), exe = files[lower(legacyHostExe)] == true})
        return origRemove(...)
    end
    local ok = PostSetup()
    installx.ProcessExecute, installx.ServiceState, RemoveLegacyHostFiles = origExecute, origState, origRemove
    return ok, removals, stopAt, recordedWhileStarting
end
local function noLegacyRemoved()
    return files[lower(legacyHostExe)] == true and files[lower(hostctrlExe)] == true
        and not hasCommand("delete " .. legacyHostExe) and not hasCommand("delete " .. hostctrlExe)
end
local function allEqual(list, value)
    for _, v in ipairs(list) do
        if v ~= value then return false end
    end
    return #list > 0
end

-- (1) Command true, "start_pending" -> "stopped" (the reviewer's case: TaijiHost.exe fails once the
-- command has returned): nothing handed over or removed, switched back, the old HostVM.exe runs.
setupSiteUpgrade(nil, {hostctrlExe})
do
    local ok, removals, _, whileStarting = postSetupStartReading({"start_pending", "start_pending", "stopped"})
    check(ok == false and #removals == 0 and noLegacyRemoved(),
          "PR35 R5 P1 #1: command ok, start_pending -> stopped: RemoveLegacyHostFiles never called, HostVM.exe and hostctrl.exe kept")
    check(allEqual(whileStarting, 1), "PR35 R5 P1 #1: still recorded for restoring while start_pending")
    check(switchedBack(siteImage), "PR35 R5 P1 #1: start_pending -> stopped: switched back, old HostVM.exe running again: "
          .. tostring(registry[hostvmKey].imagepath) .. " / " .. tostring(serviceStates["HostVM"]))
    check(errors[#errors]:find("TaijiHost.exe", 1, true) ~= nil and errors[#errors]:find("stopped", 1, true) ~= nil
          and errors[#errors]:find(siteImage, 1, true) ~= nil and not reportedChanged(),
          "PR35 R5 P1 #1: failure reported with the state and the ImagePath put back: " .. tostring(errors[#errors]))
end

-- (2) Command true, "start_pending" that never ends: waited for (bounded), then stopped and
-- switched back; nothing removed.
setupSiteUpgrade(nil, {hostctrlExe})
do
    local ok, removals, stopAt, whileStarting = postSetupStartReading("start_pending")
    check(ok == false and #removals == 0 and noLegacyRemoved(),
          "PR35 R5 P1 #1: command ok, start_pending until the wait ends: nothing of the old program removed")
    check(stopAt ~= nil and stopAt >= 21 and stopAt < 40 and allEqual(whileStarting, 1),
          "PR35 R5 P1 #1: waited (SERVICE_POLLS) while recorded, then stopped: " .. tostring(stopAt))
    check(switchedBack(siteImage) and firstIndex(keelhostStop) < firstIndex("setbinpath HostVM " .. siteImage),
          "PR35 R5 P1 #1: timed-out start stopped, then switched back, old service running")
    check(errors[#errors]:find("start_pending", 1, true) ~= nil and errors[#errors]:find(siteImage, 1, true) ~= nil,
          "PR35 R5 P1 #1: timed-out start reported: " .. tostring(errors[#errors]))
end

-- (3) Command true, "start_pending" -> "running": handed over and RemoveLegacyHostFiles called only
-- once "running" was read (every state read by then), never while starting.
setupSiteUpgrade(nil, {hostctrlExe})
do
    local ok, removals, _, whileStarting = postSetupStartReading({"start_pending", "start_pending", "running"})
    check(ok == true and #errors == 0, "PR35 R5 P1 #1: start_pending -> running succeeds: " .. table.concat(errors, " | "))
    check(#removals == 1 and removals[1].state == "running" and removals[1].left == 0 and removals[1].pending == 0
          and removals[1].exe == true and allEqual(whileStarting, 1),
          "PR35 R5 P1 #1: RemoveLegacyHostFiles only after running was confirmed and the service handed over")
    check(keelHostRunning(siteKeelHost) and files[lower(legacyHostExe)] == false and files[lower(hostctrlExe)] == false,
          "PR35 R5 P1 #1: TaijiHost.exe runs, the legacy executables removed after it")
end

-- (4) The ImagePath pointed at another executable while the start is waited for: the wait ends at
-- once, nothing is handed over, undone, started, stopped or removed.
setupSiteUpgrade(nil, {hostctrlExe})
do
    local other = '"' .. ROOT .. '\\HostVM\\Other.exe" daemon HostVM'
    local queriesAtChange
    local ok, removals = postSetupStartReading({"start_pending", "start_pending", "start_pending", "start_pending", "running"},
        function(n)
            if n == 2 then
                registry[hostvmKey].imagepath = other
                queriesAtChange = n
            end
        end)
    check(ok == false and #removals == 0 and noLegacyRemoved() and registry[hostvmKey].imagepath == other
          and not hasCommand("setbinpath HostVM " .. siteImage) and not hasCommand(legacyStart) and not hasCommand(keelhostStop),
          "PR35 R5 P1 #1: executable replaced while starting: left as found, nothing removed, undone or started")
    check(queriesAtChange == 2 and #serviceStateSeq["HostVM"] >= 2 and #PendingPausedServices() == 1 and reportedChanged()
          and errors[#errors]:find("Other.exe", 1, true) ~= nil,
          "PR35 R5 P1 #1: the wait ends at the change, reported, kept recorded: " .. tostring(errors[#errors]))
end

-- (5) Not switched here (TaijiHost.exe already, the legacy HostVM.exe left over), start_pending that
-- does not end: handed over as before (R6 #7), PostSetup succeeds, the leftover kept for later.
setupModuleDirUpgrade(keelhostPlain)
do
    local ok, removals = postSetupStartReading("start_pending")
    check(ok == true and #errors == 0 and #PendingPausedServices() == 0 and #removals == 0
          and files[lower(legacyHostExe)] == true and not hasCommand("delete " .. legacyHostExe),
          "PR35 R5 P1 #1: slow start without a switch is handed over, the leftover HostVM.exe kept: " .. table.concat(errors, " | "))
    local kept = false
    for _, line in ipairs(logs) do
        if line:find("the legacy host executables are kept", 1, true) then kept = true end
    end
    check(kept, "PR35 R5 P1 #1: kept leftover logged")
end

-- (6) The same, starting and then running by the end: the leftover goes then, never while starting.
setupModuleDirUpgrade(keelhostPlain)
do
    local ok, removals = postSetupStartReading({"start_pending", "start_pending", "start_pending", "running"})
    check(ok == true and #errors == 0 and #removals == 1 and removals[1].state == "running"
          and files[lower(legacyHostExe)] == false,
          "PR35 R5 P1 #1: without a switch the leftover HostVM.exe goes once running: " .. table.concat(errors, " | "))
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 5 P1 #2: the switch is undone only over the command line this setup wrote. The
-- ImagePath is read again before the service is stopped, once it has stopped, and right before the
-- old one is written back: one that runs another executable (or cannot be read) is left exactly
-- as found, and the service is neither started here nor by the restore. One still running
-- TaijiHost.exe (read back with other arguments) is this setup's, and is put back.
----------------------------------------------------------------------------------------------------
local otherImage = '"' .. ROOT .. '\\HostVM\\Other.exe" daemon HostVM'
local function leftAsFound(image)
    return registry[hostvmKey].imagepath == image and not hasCommand("setbinpath HostVM " .. siteImage)
        and not hasCommand(legacyStart) and #PendingPausedServices() == 1
        and files[lower(legacyHostExe)] == true and not hasCommand("delete " .. legacyHostExe)
end

-- (1) ServiceSetBinaryPath writes and returns true, and before the read-back the ImagePath is
-- pointed at Other.exe in the same directory: not overwritten, not started, setup fails.
setupSiteUpgrade(nil, {hostctrlExe})
do
    local origSet = installx.ServiceSetBinaryPath
    installx.ServiceSetBinaryPath = function(name, binPath)
        local written, err = origSet(name, binPath)
        if written and binPath:find("TaijiHost.exe", 1, true) then
            registry[hostvmKey].imagepath = otherImage
        end
        return written, err
    end
    local ok = PostSetup()
    installx.ServiceSetBinaryPath = origSet
    check(ok == false and hasCommand("setbinpath HostVM " .. siteKeelHost) and leftAsFound(otherImage)
          and not hasCommand(keelhostStart),
          "PR35 R5 P1 #2: Other.exe set right after the write: not overwritten, neither HostVM.exe nor TaijiHost.exe started")
    check(errors[#errors]:find("Other.exe", 1, true) ~= nil and errors[#errors]:find("未改回", 1, true) ~= nil
          and errors[#errors]:find(siteImage, 1, true) ~= nil,
          "PR35 R5 P1 #2: conflict reported with the ImagePath not put back: " .. tostring(errors[#errors]))
end

-- PostSetup whose TaijiHost.exe start fails and leaves the service "start_pending" until it is
-- stopped; `afterStop()` runs once the rollback's stop command has stopped it.
local function postSetupStoppedThen(afterStop)
    local origExecute = installx.ProcessExecute
    installx.ProcessExecute = function(command, ...)
        if command == keelhostStart then
            table.insert(commands, "exec " .. command)
            serviceStates["HostVM"] = "start_pending"
            return false
        end
        local result = origExecute(command, ...)
        if command == keelhostStop then afterStop() end
        return result
    end
    local ok = PostSetup()
    installx.ProcessExecute = origExecute
    return ok
end

-- (2) Start reported failed, "start_pending" until stopped, and right after the rollback's stop the
-- ImagePath is pointed at Other.exe: not overwritten, the old HostVM.exe not started.
setupSiteUpgrade(nil, {hostctrlExe})
do
    local ok = postSetupStoppedThen(function() registry[hostvmKey].imagepath = otherImage end)
    check(ok == false and hasCommand(keelhostStop) and leftAsFound(otherImage) and serviceStates["HostVM"] == "stopped",
          "PR35 R5 P1 #2: Other.exe set after the rollback's stop: not overwritten, not started")
    check(errors[#errors]:find("Other.exe", 1, true) ~= nil and errors[#errors]:find("未改回", 1, true) ~= nil,
          "PR35 R5 P1 #2: conflict reported: " .. tostring(errors[#errors]))
end

-- (3) The same with the ImagePath gone (it cannot be read): ownership cannot be confirmed, left so.
setupSiteUpgrade(nil, {hostctrlExe})
do
    local ok = postSetupStoppedThen(function() registry[hostvmKey].imagepath = nil end)
    check(ok == false and registry[hostvmKey].imagepath == nil and not hasCommand("setbinpath HostVM " .. siteImage)
          and not hasCommand(legacyStart) and #PendingPausedServices() == 1 and noLegacyRemoved(),
          "PR35 R5 P1 #2: unreadable ImagePath after the stop: nothing written, nothing started")
end

-- (4) After the stop the ImagePath still runs TaijiHost.exe, with other arguments: this setup's
-- switch, put back, and the old service runs again.
setupSiteUpgrade(nil, {hostctrlExe})
do
    local ok = postSetupStoppedThen(function() registry[hostvmKey].imagepath = '"' .. keelhostExe .. '" daemon HostVM' end)
    check(ok == false and switchedBack(siteImage),
          "PR35 R5 P1 #2: same TaijiHost.exe with other arguments after the stop: switched back, old service running: "
          .. tostring(registry[hostvmKey].imagepath) .. " / " .. tostring(serviceStates["HostVM"]))
end

-- (5) Start reported failed and Other.exe set before anything is stopped: neither stopped nor undone.
setupSiteUpgrade(nil, {hostctrlExe})
check(postSetupFailingKeelHostStart(function()
          serviceStates["HostVM"] = "start_pending"
          registry[hostvmKey].imagepath = otherImage
      end) == false and leftAsFound(otherImage) and not hasCommand(keelhostStop) and reportedChanged(),
      "PR35 R5 P1 #2: Other.exe set before the stop: not stopped, not undone, not started: " .. tostring(errors[#errors]))

-- TaijiHost.exe stopped after the start, and the old ImagePath cannot be written back (the service
-- control manager refuses): the service, pointed at TaijiHost.exe still, is left so and reported,
-- not started again from TaijiHost.exe by the restore, nothing of the old program removed.
setupSiteUpgrade(nil, {hostctrlExe})
do
    setBinPath = function(_, binPath)
        if binPath == siteImage then return nil, 5 end
        return binPath
    end
    local ok = postSetupStartReading({"start_pending", "stopped"})
    setBinPath = nil
    check(ok == false and registry[hostvmKey].imagepath == siteKeelHost and countCommand(keelhostStart) == 1
          and not hasCommand(legacyStart) and #PendingPausedServices() == 1 and noLegacyRemoved(),
          "PR35 R5 P1 #2: rollback refused: left pointed at TaijiHost.exe, not started again, kept recorded")
    check(errors[#errors]:find(siteImage, 1, true) ~= nil and errors[#errors]:find("error 5", 1, true) ~= nil,
          "PR35 R5 P1 #2: rollback refusal reported: " .. tostring(errors[#errors]))
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 5 P2 #1: the snapshot of the module scan keeps how each value was read. A service
-- Environment (or system KEELHOST_MODULE_PATH) that cannot be read (Win32 error 5), that sets
-- KEELHOST_MODULE_PATH twice, or is of another type, never compares equal to one that is not
-- there: a change either way after the scan is scanned again, and a scan that cannot settle it puts
-- back every fragment the round disabled, the finish page following.
----------------------------------------------------------------------------------------------------
local systemEnvKey = lower("SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment")
-- PostSetup with the service Environment (or the system KEELHOST_MODULE_PATH) read as `atScan`
-- until RemoveStaleHostFiles starts, then as `afterScan`: nil (not there), "error" (error 5),
-- "duplicate" (REG_MULTI_SZ setting it twice), "type" (REG_SZ), "site" (D:\Site Mods), "syserror"
-- (the system value cannot be read). Returns PostSetup's result and whether 300-site.xml was
-- disabled by the first scan.
local function postSetupWithEnvironment(atScan, afterScan, extra)
    local origQuery = installx.RegQueryValue
    local fault = atScan
    installx.RegQueryValue = function(root, path, name)
        local key, value = lower(path), lower(name)
        if key == hostvmKey and value == "environment" then
            if fault == "error" then return nil, 5, "value" end
            if fault == "duplicate" then
                return {"KEELHOST_MODULE_PATH=D:\\Site Mods", "KEELHOST_MODULE_PATH=D:\\Site Mods"}, "multi_sz"
            end
            if fault == "type" then return "KEELHOST_MODULE_PATH=D:\\Site Mods", "sz" end
            if fault == "site" then return {"OTHER=1", "KEELHOST_MODULE_PATH=D:\\Site Mods"}, "multi_sz" end
        end
        if key == systemEnvKey and value == "keelhost_module_path" and fault == "syserror" then
            return nil, 5, "value"
        end
        return origQuery(root, path, name)
    end
    local ok, disabledAtScan = postSetupChangingScope(function()
        fault = afterScan
        if extra then extra() end
    end)
    installx.RegQueryValue = origQuery
    return ok, disabledAtScan
end
local function loggedLine(text)
    for _, line in ipairs(logs) do
        if line:find(text, 1, true) then return true end
    end
    return false
end

-- Absent at the scan, then not settled: rescanned, and the fragments the first scan disabled are
-- all back (it can no longer tell what the service finds), the finish page lists none of them.
for _, fault in ipairs({"error", "duplicate", "type", "syserror"}) do
    setupModuleDirUpgrade(keelhostPlain)
    local ok, disabledAtScan = postSetupWithEnvironment(nil, fault)
    check(ok == true and disabledAtScan == true, "PR35 R5 P2: absent -> " .. fault .. ": PostSetup succeeds after the first"
          .. " scan disabled 300-site.xml: " .. table.concat(errors, " | "))
    check(files[siteFragment] == true and not files[siteFragment .. ".disabled"]
          and files[frontFragment] == true and not files[frontFragment .. ".disabled"],
          "PR35 R5 P2: absent -> " .. fault .. ": every fragment the round disabled is active again, no .disabled left")
    check(ui.visible["errortiplab"] ~= true and finishNotice():find("300-site.xml", 1, true) == nil
          and finishNotice():find("200-frontsensor.xml", 1, true) == nil,
          "PR35 R5 P2: absent -> " .. fault .. ": the finish page reports no disabled fragment: " .. finishNotice())
    check(registry[hostvmKey].imagepath == keelhostPlain and not hasCommand("setbinpath") and serviceStates["HostVM"] == "running"
          and #PendingPausedServices() == 0 and loggedLine("scanning the modules again"),
          "PR35 R5 P2: absent -> " .. fault .. ": rescanned, the service untouched and running")
end

-- Not settled at the scan (nothing disabled then), then absent: rescanned, and the fragments the
-- scan now settles as missing a module are disabled and listed.
for _, fault in ipairs({"error", "duplicate", "type", "syserror"}) do
    setupModuleDirUpgrade(keelhostPlain)
    local ok, disabledAtScan = postSetupWithEnvironment(fault, nil)
    check(ok == true and disabledAtScan == false, "PR35 R5 P2: " .. fault .. " -> absent: nothing disabled by the first scan: "
          .. table.concat(errors, " | "))
    check(files[siteFragment] ~= true and files[siteFragment .. ".disabled"] == true
          and files[frontFragment] ~= true and files[frontFragment .. ".disabled"] == true,
          "PR35 R5 P2: " .. fault .. " -> absent: both fragments disabled once the scan settles them")
    check(ui.visible["errortiplab"] == true and finishNotice():find("300-site.xml", 1, true) ~= nil
          and finishNotice():find("200-frontsensor.xml", 1, true) ~= nil,
          "PR35 R5 P2: " .. fault .. " -> absent: the finish page lists both: " .. finishNotice())
    check(serviceStates["HostVM"] == "running" and #PendingPausedServices() == 0, "PR35 R5 P2: " .. fault .. " -> absent: running")
end

-- Not settled at the scan, then a valid value providing Site: only the really missing one disabled.
setupModuleDirUpgrade(keelhostPlain)
do
    local ok = postSetupWithEnvironment("error", "site")
    check(ok == true and files[siteFragment] == true and not files[siteFragment .. ".disabled"]
          and files[frontFragment .. ".disabled"] == true and finishNotice():find("300-site.xml", 1, true) == nil
          and finishNotice():find("200-frontsensor.xml", 1, true) ~= nil,
          "PR35 R5 P2: error -> D:\\Site Mods: 300-site.xml active, SoftSensor disabled and listed: " .. finishNotice())
end

-- Not settled at the scan nor at the confirmation (the same error): scanned again all the same,
-- which settles nothing either, every fragment stays active, setup succeeds.
setupModuleDirUpgrade(keelhostPlain)
do
    local ok = postSetupWithEnvironment("duplicate", "duplicate")
    check(ok == true and files[siteFragment] == true and files[frontFragment] == true
          and not files[siteFragment .. ".disabled"] and not files[frontFragment .. ".disabled"]
          and loggedLine("cannot be settled") and serviceStates["HostVM"] == "running",
          "PR35 R5 P2: unsettled at both reads: rescanned once, nothing disabled, setup succeeds: " .. table.concat(errors, " | "))
end

-- A fragment that cannot be put back when the scan can no longer settle it: setup fails (closed).
setupModuleDirUpgrade(keelhostPlain)
do
    local origMove = installx.FilePathMove
    installx.FilePathMove = function(src, dst)
        if lower(dst) == siteFragment then
            table.insert(commands, "move refused " .. src .. " -> " .. dst)
            return false, 5
        end
        return origMove(src, dst)
    end
    local ok = postSetupWithEnvironment(nil, "error")
    installx.FilePathMove = origMove
    check(ok == false and errors[#errors]:find("调整配置片段失败", 1, true) ~= nil
          and errors[#errors]:find("300-site.xml", 1, true) ~= nil and files[siteFragment .. ".disabled"] == true,
          "PR35 R5 P2: absent -> error, 300-site.xml cannot be put back: setup fails: " .. tostring(errors[#errors]))
end


-- keelhost.xml decides as well (its <env_var name="KEELHOST_MODULE_PATH">): edited after the scan,
-- rescanned; unreadable after the scan (error 5), every fragment the round disabled is back.
local siteConfigPath = lower(ROOT .. "\\TaijiHost6\\keelhost.xml")
setupModuleDirUpgrade(keelhostPlain)
do
    local ok, disabledAtScan = postSetupChangingScope(function()
        fileText[siteConfigPath] = '<hostvm_server><hostvm_info/>'
            .. '<env_var name="KEELHOST_MODULE_PATH" value="D:\\Site Mods"/></hostvm_server>'
    end)
    check(ok == true and disabledAtScan == true and files[siteFragment] == true and not files[siteFragment .. ".disabled"]
          and files[frontFragment .. ".disabled"] == true and finishNotice():find("300-site.xml", 1, true) == nil
          and finishNotice():find("200-frontsensor.xml", 1, true) ~= nil and serviceStates["HostVM"] == "running",
          "PR35 R5 P2: keelhost.xml <env_var> added after the scan: rescanned, 300-site.xml active: " .. finishNotice())
end
setupModuleDirUpgrade(keelhostPlain)
do
    local origRead = installx.FileReadText
    local unreadable = false
    installx.FileReadText = function(p)
        if unreadable and lower(p) == siteConfigPath then return nil, 5 end
        return origRead(p)
    end
    local ok, disabledAtScan = postSetupChangingScope(function() unreadable = true end)
    installx.FileReadText = origRead
    check(ok == true and disabledAtScan == true and files[siteFragment] == true and files[frontFragment] == true
          and not files[siteFragment .. ".disabled"] and not files[frontFragment .. ".disabled"]
          and ui.visible["errortiplab"] ~= true,
          "PR35 R5 P2: keelhost.xml unreadable after the scan: every fragment back, nothing reported disabled: " .. finishNotice())
end

-- What the service is started with keeps changing at every read after the scan: setup gives up
-- after its rescans and fails, rather than start the service on fragments decided for another value.
setupModuleDirUpgrade(keelhostPlain)
do
    local origQuery = installx.RegQueryValue
    local reads, drifting = 0, false
    installx.RegQueryValue = function(root, path, name)
        if drifting and lower(path) == hostvmKey and lower(name) == "environment" then
            reads = reads + 1
            return {"KEELHOST_MODULE_PATH=D:\\Mods" .. reads}, "multi_sz"
        end
        return origQuery(root, path, name)
    end
    local ok = postSetupChangingScope(function() drifting = true end)
    installx.RegQueryValue = origQuery
    check(ok == false and errors[#errors]:find("kept changing", 1, true) ~= nil and reads >= 6
          and not hasCommand("setbinpath"),
          "PR35 R5 P2: a value that changes at every read fails setup after the rescans: " .. tostring(errors[#errors]))
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 6 P1 #1: the handover tells an identity conflict from a service that did not start.
-- The reviewer's case: start_pending, running, and the third state query (inside the handover)
-- finds the ImagePath pointed at Other.exe in the same directory. The service is left as found:
-- never stopped by its name, not switched back, not started again, nothing of the old program
-- removed. And before a rollback stops the service, its ImagePath is read again, with a record of
-- the pause and without one.
----------------------------------------------------------------------------------------------------
local function noStopSent()
    return not hasCommand("service stop") and not hasCommand("net.exe stop") and not hasCommand("stoppath")
end
local function lastIndex(pattern)
    local last = 0
    for index, command in ipairs(commands) do
        if command:find(pattern, 1, true) then last = index end
    end
    return last
end
-- (Without a record, it was stopped: the confirmation that stands in for the handover reads the
-- ImagePath the same way.) Reported as the conflict it is, never as a start that failed.
for _, case in ipairs({{"TaijiHost6", "running"}, {"HostVM", "running"}, {"TaijiHost6", "stopped"}}) do
    local dir, initial = case[1], case[2]
    local label = "PR35 R6 P1 #1 (" .. dir .. "\\Other.exe, was " .. initial .. ")"
    local other = '"' .. ROOT .. '\\' .. dir .. '\\Other.exe" daemon HostVM'
    setupSiteUpgrade(nil, {hostctrlExe}, initial)
    local recorded = #PendingPausedServices()
    local ok, removals, stopAt = postSetupStartReading({"start_pending", "running", "running"}, function(n)
        if n == 3 then registry[hostvmKey].imagepath = other end
    end)
    check(recorded == (initial == "running" and 1 or 0) and ok == false and #removals == 0 and stopAt == nil
          and noStopSent() and serviceStates["HostVM"] == "running",
          label .. ": conflict found by the handover: no stop sent: " .. table.concat(commands, " ; "))
    check(registry[hostvmKey].imagepath == other and countCommand("setbinpath") == 1 and countCommand(keelhostStart) == 1
          and not hasCommand(legacyStart) and noLegacyRemoved(),
          label .. ": Other.exe not written over, nothing started again, nothing removed")
    check(#PendingPausedServices() == recorded and reportedChanged() and errors[#errors]:find("Other.exe", 1, true) ~= nil
          and errors[#errors]:find("未能启动", 1, true) == nil and errors[#errors]:find("未能恢复运行", 1, true) == nil,
          label .. ": held (when recorded) and reported as a conflict only: " .. tostring(errors[#errors]))
end

-- Running as the wait ends, "start_pending" again as it is handed over (not handed over: a rollback),
-- and Other.exe by the next read: the ImagePath read right before the stop finds it, nothing is
-- stopped. With a record of the pause (it was running) and without one (it was stopped).
for _, initial in ipairs({"running", "stopped"}) do
    setupSiteUpgrade(nil, {hostctrlExe}, initial)
    local recorded = #PendingPausedServices()
    local other = '"' .. ROOT .. '\\TaijiHost6\\Other.exe" daemon HostVM'
    local ok, removals, stopAt = postSetupStartReading({"start_pending", "running", "start_pending"}, function(n)
        if n == 4 then registry[hostvmKey].imagepath = other end
    end)
    check(recorded == (initial == "running" and 1 or 0) and ok == false and #removals == 0 and stopAt == nil
          and noStopSent(),
          "PR35 R6 P1 #1 (was " .. initial .. "): Other.exe before the rollback's stop: no stop sent: "
          .. table.concat(commands, " ; "))
    check(registry[hostvmKey].imagepath == other and countCommand("setbinpath") == 1 and countCommand(keelhostStart) == 1
          and not hasCommand(legacyStart) and noLegacyRemoved() and #PendingPausedServices() == recorded,
          "PR35 R6 P1 #1 (was " .. initial .. "): not switched back, not started, nothing removed")
    check(errors[#errors]:find("Other.exe", 1, true) ~= nil and errors[#errors]:find("可执行路径已变更", 1, true) ~= nil
          and errors[#errors]:find("start_pending", 1, true) ~= nil,
          "PR35 R6 P1 #1 (was " .. initial .. "): reported: " .. tostring(errors[#errors]))
end

-- Still TaijiHost.exe before the rollback's stop: stopped and switched back as before.
setupSiteUpgrade(nil, {hostctrlExe})
do
    local ok, removals, stopAt = postSetupStartReading({"start_pending", "running", "start_pending"})
    check(ok == false and #removals == 0 and stopAt ~= nil and stopAt >= 3 and switchedBack(siteImage),
          "PR35 R6 P1 #1: not handed over, TaijiHost.exe still: stopped, switched back: " .. tostring(stopAt))
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 6 P1 #2: a service registered again is verified before anything is written over it.
-- The reviewer's case: the registration with --module-dir "D:\Site Mods" is gone at
-- RemoveStaleHostFiles, and as PostSetup runs `service install HostVM` another program has the
-- name (Other.exe, stopped) and the command fails: nothing written, started or removed.
----------------------------------------------------------------------------------------------------
-- PostSetup with the HostVM registration removed as RemoveStaleHostFiles starts (then `extra()`),
-- and `onInstall()` run instead of the mock's `service install HostVM`, returning its result.
local function postSetupRegisteringAgain(onInstall, extra)
    local origExecute = installx.ProcessExecute
    installx.ProcessExecute = function(command, ...)
        if onInstall and command:find("service install HostVM", 1, true) then
            table.insert(commands, "exec " .. command)
            return onInstall()
        end
        return origExecute(command, ...)
    end
    local ok, disabledAtScan = postSetupChangingScope(function()
        registry[hostvmKey] = nil
        serviceStates["HostVM"] = nil
        if extra then extra() end
    end)
    installx.ProcessExecute = origExecute
    return ok, disabledAtScan
end
-- `service install` finds the name registered to `image` by someone else, and returns `result`.
local function takenBy(image, result)
    return function()
        registry[hostvmKey] = {imagepath = image}
        serviceStates["HostVM"] = "stopped"
        return result
    end
end
local function untouched(image)
    return registry[hostvmKey] ~= nil and registry[hostvmKey].imagepath == image and not hasCommand("setbinpath")
        and not hasCommand("service start HostVM") and not hasCommand("net.exe start HostVM")
        and serviceStates["HostVM"] == "stopped" and files[lower(legacyHostExe)] == true
        and not hasCommand("delete " .. legacyHostExe)
end

setupModuleDirUpgrade(keelhostSite)
do
    local ok = postSetupRegisteringAgain(takenBy(otherImage, false))
    check(ok == false and hasCommand("service install HostVM") and untouched(otherImage),
          "PR35 R6 P1 #2: install failed, Other.exe has the name: no setbinpath, Other.exe unchanged, nothing started or"
          .. " removed: " .. table.concat(commands, " ; "))
    check(#PendingPausedServices() == 1 and errors[#errors]:find("Other.exe", 1, true) ~= nil
          and errors[#errors]:find("不是本安装预期的命令行", 1, true) ~= nil
          and errors[#errors]:find("service install did not complete", 1, true) ~= nil,
          "PR35 R6 P1 #2: conflict reported, the service held: " .. tostring(errors[#errors]))
end

-- `service install` reported failed, the ImagePath reading as the command line it registers: its
-- result decides as well, nothing is written or started.
setupModuleDirUpgrade(keelhostSite)
do
    local ok = postSetupRegisteringAgain(takenBy(keelhostPlain, false))
    check(ok == false and untouched(keelhostPlain) and #PendingPausedServices() == 1
          and errors[#errors]:find("service install did not complete", 1, true) ~= nil,
          "PR35 R6 P1 #2: install reported failed: not configured or started whatever it reads: " .. tostring(errors[#errors]))
end

-- `service install` reports success, but the name is Other.exe's, or the ImagePath cannot be read.
for _, case in ipairs({{"Other.exe", otherImage}, {"unreadable", nil}}) do
    setupModuleDirUpgrade(keelhostSite)
    local ok = postSetupRegisteringAgain(takenBy(case[2], true))
    check(ok == false and untouched(case[2]) and #PendingPausedServices() == 1,
          "PR35 R6 P1 #2 (" .. case[1] .. "): install ok, not the registration it makes: nothing written, started or removed")
    check(errors[#errors]:find("不是本安装预期的命令行", 1, true) ~= nil,
          "PR35 R6 P1 #2 (" .. case[1] .. "): reported: " .. tostring(errors[#errors]))
end

-- `service install` reports success, and the name is registered to TaijiHost.exe with other
-- arguments (not the registration it makes, nor one of this setup): not configured, not started,
-- also not by the restore (it runs the executable recorded for the pause).
setupModuleDirUpgrade(keelhostSite)
do
    local foreign = '"' .. keelhostExe .. '" --module-dir "E:\\Other Mods" daemon HostVM'
    local ok = postSetupRegisteringAgain(takenBy(foreign, true))
    check(ok == false and untouched(foreign) and #PendingPausedServices() == 1
          and errors[#errors]:find("not the command line service install registers", 1, true) ~= nil,
          "PR35 R6 P1 #2: TaijiHost.exe registered with other arguments: nothing written, not started: "
          .. tostring(errors[#errors]))
end

-- Registered as `service install` registers it, then pointed at Other.exe before the --module-dir
-- arguments are written: read again right before the write, nothing written over it.
setupModuleDirUpgrade(keelhostSite)
do
    local origGet = installx.RegGetValue
    local armed, reads = false, 0
    installx.RegGetValue = function(root, path, name)
        local value = origGet(root, path, name)
        if armed and lower(path) == hostvmKey and lower(name) == "imagepath" then
            reads = reads + 1
            if reads == 1 then registry[hostvmKey].imagepath = otherImage end
        end
        return value
    end
    local ok = postSetupRegisteringAgain(function()
        registry[hostvmKey] = {imagepath = keelhostPlain}
        serviceStates["HostVM"] = "stopped"
        armed = true
        return true
    end)
    installx.RegGetValue = origGet
    check(ok == false and reads >= 2 and untouched(otherImage) and #PendingPausedServices() == 1,
          "PR35 R6 P1 #2: Other.exe between the verification and the --module-dir write: not written over, not started")
    check(errors[#errors]:find("changed before --module-dir was written", 1, true) ~= nil,
          "PR35 R6 P1 #2: reported: " .. tostring(errors[#errors]))
end

-- Registered again as it should be: the --module-dir arguments of the registration that went are
-- written over the command line `service install` registered, and the service starts.
setupModuleDirUpgrade(keelhostSite)
do
    local ok = postSetupRegisteringAgain(nil)
    check(ok == true and #errors == 0 and hasCommand("service install HostVM")
          and hasCommand("setbinpath HostVM " .. keelhostSite) and registry[hostvmKey].imagepath == keelhostSite
          and serviceStates["HostVM"] == "running" and files[siteFragment] == true and files[lower(legacyHostExe)] == false,
          "PR35 R6 P1 #2: registered again with its --module-dir, started, leftovers removed: " .. table.concat(errors, " | "))
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 6 P2 #1: a service not switched here, with the legacy executables left over, is
-- waited for with its record kept and its ImagePath read with every state. One that stops fails
-- setup with the leftovers kept; one running another executable at any read (also when
-- TaijiHost.exe is back by the next) is left as found and not started again. Still starting as the
-- wait ends keeps the slow-start convention (Round 5 P1 #1 (5)); running, the leftovers go ((6)).
----------------------------------------------------------------------------------------------------
local otherKeelHost = '"' .. ROOT .. '\\TaijiHost6\\Other.exe" daemon HostVM'
-- (1) start_pending -> stopped, with a record of the pause (it was running) and without one.
for _, initial in ipairs({"running", "stopped"}) do
    setupModuleDirUpgrade(keelhostPlain, nil, nil, nil, initial)
    local recorded = #PendingPausedServices()
    local ok, removals = postSetupStartReading({"start_pending", "stopped"})
    check(recorded == (initial == "running" and 1 or 0) and ok == false and #removals == 0
          and files[lower(legacyHostExe)] == true and not hasCommand("delete " .. legacyHostExe),
          "PR35 R6 P2 #1 (was " .. initial .. "): start_pending -> stopped fails setup, nothing removed: "
          .. table.concat(errors, " | "))
    check(errors[#errors]:find("未能以 TaijiHost.exe 启动", 1, true) ~= nil and errors[#errors]:find("stopped", 1, true) ~= nil
          and #PendingPausedServices() == recorded,
          "PR35 R6 P2 #1 (was " .. initial .. "): reported with the state, the record kept: " .. tostring(errors[#errors]))
end

-- (2) Other.exe from the second read on: left as found, not started again.
setupModuleDirUpgrade(keelhostPlain)
do
    local ok, removals = postSetupStartReading("start_pending", function(n)
        if n == 2 then registry[hostvmKey].imagepath = otherKeelHost end
    end)
    check(ok == false and #removals == 0 and files[lower(legacyHostExe)] == true and countCommand(keelhostStart) == 1
          and registry[hostvmKey].imagepath == otherKeelHost and #PendingPausedServices() == 1 and noStopSent(),
          "PR35 R6 P2 #1: Other.exe while starting: setup fails, nothing removed, not started again")
    check(reportedChanged() and errors[#errors]:find("Other.exe", 1, true) ~= nil,
          "PR35 R6 P2 #1: Other.exe reported: " .. tostring(errors[#errors]))
end

-- (3) The reviewer's transient case: start_pending x3 -> running, Other.exe at the third query,
-- TaijiHost.exe again at the fourth.
setupModuleDirUpgrade(keelhostPlain)
do
    local ok, removals = postSetupStartReading({"start_pending", "start_pending", "start_pending", "running"}, function(n)
        if n == 3 then registry[hostvmKey].imagepath = otherKeelHost end
        if n == 4 then registry[hostvmKey].imagepath = keelhostPlain end
    end)
    check(ok == false and #removals == 0 and files[lower(legacyHostExe)] == true and countCommand(keelhostStart) == 1
          and #PendingPausedServices() == 1 and reportedChanged(),
          "PR35 R6 P2 #1: Other.exe at the third query, back at the fourth: setup fails, nothing removed, not started again: "
          .. tostring(errors[#errors]))
end

-- (4) Other.exe for exactly one read of the ImagePath, TaijiHost.exe in the registry before and after.
setupModuleDirUpgrade(keelhostPlain)
do
    local origGet = installx.RegGetValue
    local armed, faked = false, 0
    installx.RegGetValue = function(root, path, name)
        local value = origGet(root, path, name)
        if armed and lower(path) == hostvmKey and lower(name) == "imagepath" then
            armed, faked = false, faked + 1
            return otherKeelHost
        end
        return value
    end
    local ok, removals = postSetupStartReading({"start_pending", "start_pending", "running"}, function(n)
        if n == 2 then armed = true end
    end)
    installx.RegGetValue = origGet
    check(faked == 1 and ok == false and #removals == 0 and files[lower(legacyHostExe)] == true
          and countCommand(keelhostStart) == 1 and registry[hostvmKey].imagepath == keelhostPlain
          and #PendingPausedServices() == 1 and reportedChanged(),
          "PR35 R6 P2 #1: Other.exe for one read only: still a conflict, nothing removed, not started again")
end

-- (5) No legacy executables left: the start is handed over as before, and an ImagePath found
-- pointed at Other.exe as it is handed over still fails setup, the service left as found.
setupModuleDirUpgrade(keelhostPlain)
files[lower(legacyHostExe)] = false
do
    local ok = postSetupStartReading("start_pending", function(n)
        if n == 1 then registry[hostvmKey].imagepath = otherKeelHost end
    end)
    check(ok == false and countCommand(keelhostStart) == 1 and #PendingPausedServices() == 1 and reportedChanged()
          and registry[hostvmKey].imagepath == otherKeelHost,
          "PR35 R6 P2 #1: no leftovers, Other.exe at the handover: setup fails, not started again: " .. tostring(errors[#errors]))
end
-- The same with Other.exe for the handover's read only, running TaijiHost.exe before and after: held,
-- so the restore does not take it for the service it paused.
setupModuleDirUpgrade(keelhostPlain)
files[lower(legacyHostExe)] = false
do
    local origGet = installx.RegGetValue
    local armed, faked = false, 0
    installx.RegGetValue = function(root, path, name)
        local value = origGet(root, path, name)
        if armed and lower(path) == hostvmKey and lower(name) == "imagepath" then
            armed, faked = false, faked + 1
            return otherKeelHost
        end
        return value
    end
    local ok = postSetupStartReading("running", function(n)
        if n == 1 then armed = true end
    end)
    installx.RegGetValue = origGet
    check(faked == 1 and ok == false and countCommand(keelhostStart) == 1 and #PendingPausedServices() == 1
          and reportedChanged() and registry[hostvmKey].imagepath == keelhostPlain,
          "PR35 R6 P2 #1: no leftovers, Other.exe for the handover's read: held, not confirmed by the restore: "
          .. tostring(errors[#errors]))
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 6 P2 #2: a registration gone since the module scan is compared with the scan once it
-- is registered again, before it starts. The reviewer's case: as the registration goes, keelhost.xml
-- gets KEELHOST_MODULE_PATH "D:\Site Mods": 300-site.xml, disabled by the first scan, is active
-- again, and the finish page lists frontsensor only.
----------------------------------------------------------------------------------------------------
local siteModsXml = '<hostvm_server><hostvm_info/>'
    .. '<env_var name="KEELHOST_MODULE_PATH" value="D:\\Site Mods"/></hostvm_server>'
local versionCapture = 'capture "' .. keelhostExe .. '" version'
setupModuleDirUpgrade(keelhostPlain)
do
    local ok, disabledAtScan = postSetupRegisteringAgain(nil, function() fileText[siteConfigPath] = siteModsXml end)
    check(ok == true and disabledAtScan == true and #errors == 0 and hasCommand("service install HostVM")
          and registry[hostvmKey].imagepath == keelhostPlain and serviceStates["HostVM"] == "running"
          and #PendingPausedServices() == 0,
          "PR35 R6 P2 #2: registered again and started: " .. table.concat(errors, " | "))
    check(files[siteFragment] == true and not files[siteFragment .. ".disabled"] and files[frontFragment .. ".disabled"] == true,
          "PR35 R6 P2 #2: compared after the registration: 300-site.xml active, no .disabled left")
    check(ui.visible["errortiplab"] == true and finishNotice():find("200-frontsensor.xml", 1, true) ~= nil
          and finishNotice():find("300-site.xml", 1, true) == nil,
          "PR35 R6 P2 #2: the finish page lists frontsensor only: " .. finishNotice())
    check(loggedLine("compared with the module scan once registered again") and loggedLine("scanning the modules again")
          and firstIndex("service install HostVM") < lastIndex(versionCapture)
          and lastIndex(versionCapture) < firstIndex(keelhostStart),
          "PR35 R6 P2 #2: scanned again after the registration, before the start")
end

-- The same with 300-site.xml that cannot be put back: setup fails with the service not started.
setupModuleDirUpgrade(keelhostPlain)
do
    local origMove = installx.FilePathMove
    installx.FilePathMove = function(src, dst)
        if lower(dst) == siteFragment then
            table.insert(commands, "move refused " .. src .. " -> " .. dst)
            return false, 5
        end
        return origMove(src, dst)
    end
    local ok = postSetupRegisteringAgain(nil, function() fileText[siteConfigPath] = siteModsXml end)
    installx.FilePathMove = origMove
    check(ok == false and hasCommand("service install HostVM") and hasCommand("move refused")
          and not hasCommand(keelhostStart) and files[siteFragment .. ".disabled"] == true
          and files[lower(legacyHostExe)] == true and #PendingPausedServices() == 1,
          "PR35 R6 P2 #2: 300-site.xml cannot be put back after the registration: not started, nothing removed")
    check(errors[#errors]:find("调整配置片段失败", 1, true) ~= nil and errors[#errors]:find("300-site.xml", 1, true) ~= nil,
          "PR35 R6 P2 #2: reported: " .. tostring(errors[#errors]))
end

-- Registered again with the --module-dir it had, nothing else changed: no rescan needed, the same
-- fragments, and the service starts.
setupModuleDirUpgrade(keelhostSite)
do
    local ok = postSetupRegisteringAgain(nil)
    check(ok == true and files[siteFragment] == true and files[frontFragment .. ".disabled"] == true
          and not loggedLine("scanning the modules again") and loggedLine("compared with the module scan once registered again"),
          "PR35 R6 P2 #2: registered again as scanned: confirmed, nothing rescanned: " .. table.concat(errors, " | "))
end

-- The legacy HostVM.exe registration with --module-dir "D:\Site Mods" gone after the scan (removed
-- after StartSetup stopped it): registered again for TaijiHost.exe with those arguments, compared
-- with the scan as registered (the executable this setup registered), started, leftovers removed.
setupModuleDirUpgrade('"' .. legacyHostExe .. '" --module-dir "D:\\Site Mods" daemon HostVM')
do
    local ok = postSetupRegisteringAgain(nil)
    check(ok == true and #errors == 0 and hasCommand("service install HostVM")
          and hasCommand("setbinpath HostVM " .. keelhostSite) and registry[hostvmKey].imagepath == keelhostSite
          and serviceStates["HostVM"] == "running" and files[siteFragment] == true and files[frontFragment .. ".disabled"] == true
          and files[lower(legacyHostExe)] == false and #PendingPausedServices() == 0,
          "PR35 R6 P2 #2: legacy registration gone: registered again for TaijiHost.exe with its --module-dir: "
          .. table.concat(errors, " | "))
end

-- Gone again right after PostSetup registered it: refused, not started.
setupModuleDirUpgrade(keelhostPlain)
do
    local origConfirm = ConfirmHostModuleScan
    ConfirmHostModuleScan = function(svc, exe, registeredHere)
        if registeredHere then
            registry[hostvmKey] = nil
            serviceStates["HostVM"] = nil
        end
        return origConfirm(svc, exe, registeredHere)
    end
    local ok = postSetupRegisteringAgain(nil)
    ConfirmHostModuleScan = origConfirm
    check(ok == false and hasCommand("service install HostVM") and not hasCommand(keelhostStart)
          and files[lower(legacyHostExe)] == true and errors[#errors]:find("(not registered)", 1, true) ~= nil,
          "PR35 R6 P2 #2: gone again after the registration: not started: " .. tostring(errors[#errors]))
end

-- Gone as the scan is confirmed and registered by someone else right after: not the service
-- scanned, neither configured nor started.
setupModuleDirUpgrade(keelhostPlain)
do
    local origConfirm = ConfirmHostModuleScan
    local calls = 0
    ConfirmHostModuleScan = function(...)
        calls = calls + 1
        local a, b, c = origConfirm(...)
        if calls == 1 then
            registry[hostvmKey] = {imagepath = otherKeelHost}
            serviceStates["HostVM"] = "stopped"
        end
        return a, b, c
    end
    local ok = postSetupRegisteringAgain(nil)
    ConfirmHostModuleScan = origConfirm
    check(ok == false and calls == 1 and not hasCommand("service install") and untouched(otherKeelHost)
          and #PendingPausedServices() == 1 and errors[#errors]:find("(not registered)", 1, true) ~= nil,
          "PR35 R6 P2 #2: registered by someone else after the confirmation: left as found: " .. tostring(errors[#errors]))
end

-- The registration the scan read could not be read (a dangling --module-dir), and it is gone: what
-- it had cannot be kept, so it is not registered again without it.
setupModuleDirUpgrade('"' .. keelhostExe .. '" --module-dir')
do
    local ok = postSetupRegisteringAgain(nil)
    check(ok == false and not hasCommand("service install") and not hasCommand(keelhostStart)
          and files[lower(legacyHostExe)] == true
          and errors[#errors]:find("could not be read, and is gone", 1, true) ~= nil,
          "PR35 R6 P2 #2: unreadable registration gone: not registered again without it: " .. tostring(errors[#errors]))
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 7 P1: the executable the host service may run is fixed before the module scan is
-- confirmed, and every read and every repeated scan is held to it. The reviewer's case: keelhost.xml
-- gets KEELHOST_MODULE_PATH "D:\Site Mods" as RemoveStaleHostFiles starts (the scan is repeated),
-- and as ReconcileHostFragments starts the ImagePath is pointed at Other.exe and kept so. The
-- repeated scan finds Other.exe: the service is left as found at once, nothing of that scan is
-- kept (no fragment changes), nothing is written, started (also not by the restore) or removed.
----------------------------------------------------------------------------------------------------
-- Points the ImagePath at `image` (nil: no ImagePath value) whenever ReconcileHostFragments starts;
-- the function returned undoes that and returns how often it started.
local function reconcilingOnto(image)
    local origReconcile = ReconcileHostFragments
    local entered = 0
    ReconcileHostFragments = function(...)
        entered = entered + 1
        registry[hostvmKey].imagepath = image
        return origReconcile(...)
    end
    return function()
        ReconcileHostFragments = origReconcile
        return entered
    end
end
-- Nothing written over `image`, nothing started, nothing of the legacy host removed, the fragments
-- as the first scan left them (300-site.xml disabled), the record of the pause kept and reported by
-- the restore as left as found.
local function leftOn(image)
    return registry[hostvmKey] ~= nil and registry[hostvmKey].imagepath == image
        and not hasCommand("service start HostVM") and not hasCommand("net.exe start HostVM")
        and serviceStates["HostVM"] ~= "running"
        and files[lower(legacyHostExe)] == true and not hasCommand("delete " .. legacyHostExe)
        and files[siteFragment .. ".disabled"] == true and files[siteFragment] ~= true
        and #PendingPausedServices() == 1 and loggedLine("left as found, not started")
end
local function changeSite()
    fileText[siteConfigPath] = siteModsXml
end

-- (1) Registration kept (TaijiHost.exe already): Other.exe from the repeated scan on.
setupModuleDirUpgrade(keelhostPlain)
do
    local undo = reconcilingOnto(otherImage)
    local ok = postSetupChangingScope(changeSite)
    local entered = undo()
    check(entered == 1 and ok == false and not hasCommand("setbinpath") and leftOn(otherImage),
          "PR35 R7 P1 (kept): Other.exe at the repeated scan: not written over, not started, nothing removed: "
          .. table.concat(commands, " ; "))
    check(errors[#errors]:find("另一个可执行文件", 1, true) ~= nil and errors[#errors]:find("Other.exe", 1, true) ~= nil
          and loggedLine("nothing of it kept, no fragment changed") and ui.visible["errortiplab"] ~= true,
          "PR35 R7 P1 (kept): reported, nothing of the repeated scan kept: " .. tostring(errors[#errors]))
end

-- (2) Registration kept, still the legacy HostVM.exe: the switch is not written over Other.exe.
setupModuleDirUpgrade('"' .. legacyHostExe .. '" daemon HostVM')
do
    local undo = reconcilingOnto(otherImage)
    local ok = postSetupChangingScope(changeSite)
    local entered = undo()
    check(entered == 1 and ok == false and not hasCommand("setbinpath") and leftOn(otherImage)
          and errors[#errors]:find("Other.exe", 1, true) ~= nil,
          "PR35 R7 P1 (kept, HostVM.exe): Other.exe at the repeated scan: not switched, not started: "
          .. tostring(errors[#errors]))
end

-- (3) Registration kept, its ImagePath unreadable at the repeated scan: left as found the same way.
setupModuleDirUpgrade(keelhostPlain)
do
    local undo = reconcilingOnto(nil)
    local ok = postSetupChangingScope(changeSite)
    local entered = undo()
    check(entered == 1 and ok == false and not hasCommand("setbinpath") and leftOn(nil),
          "PR35 R7 P1 (kept, unreadable): unreadable ImagePath at the repeated scan: left as found: "
          .. tostring(errors[#errors]))
end

-- (4) Registration gone and registered again here: Other.exe from the repeated scan on, after
-- `service install`: neither the --module-dir write nor the start reaches it.
setupModuleDirUpgrade(keelhostPlain)
do
    local undo = reconcilingOnto(otherImage)
    local ok = postSetupRegisteringAgain(nil, changeSite)
    local entered = undo()
    check(entered == 1 and ok == false and hasCommand("service install HostVM") and not hasCommand("setbinpath")
          and leftOn(otherImage),
          "PR35 R7 P1 (registered again): Other.exe at the repeated scan: not written over, not started: "
          .. table.concat(commands, " ; "))
    check(errors[#errors]:find("另一个可执行文件", 1, true) ~= nil and errors[#errors]:find("Other.exe", 1, true) ~= nil,
          "PR35 R7 P1 (registered again): reported: " .. tostring(errors[#errors]))
end

-- (5) The same with --module-dir arguments to carry over: written once, over the registration this
-- setup made and read back, then the repeated scan finds Other.exe: never written over, not started.
setupModuleDirUpgrade(keelhostSite)
do
    local undo = reconcilingOnto(otherImage)
    local ok = postSetupRegisteringAgain(nil, changeSite)
    local entered = undo()
    check(entered == 1 and ok == false and countCommand("setbinpath") == 1
          and firstIndex("setbinpath HostVM " .. keelhostSite) < lastIndex(versionCapture)
          and registry[hostvmKey].imagepath == otherImage and not hasCommand("service start HostVM")
          and serviceStates["HostVM"] ~= "running" and files[lower(legacyHostExe)] == true
          and #PendingPausedServices() == 1,
          "PR35 R7 P1 (registered again, --module-dir): Other.exe not written over, not started: "
          .. table.concat(commands, " ; "))
end

-- (6) The scan itself read Other.exe (pointed there after StartSetup paused TaijiHost.exe, or found
-- it stopped): no executable this setup may configure, refused as it is confirmed, before anything
-- is written or started.
for _, initial in ipairs({"running", "stopped"}) do
    setupModuleDirUpgrade(keelhostPlain, nil, nil, nil, initial)
    local recorded = #PendingPausedServices()
    registry[hostvmKey].imagepath = otherImage
    local ok = PostSetup()
    check(ok == false and not hasCommand("setbinpath") and not hasCommand("service start HostVM")
          and registry[hostvmKey].imagepath == otherImage and files[lower(legacyHostExe)] == true
          and #PendingPausedServices() == recorded and reportedChanged() and errors[#errors]:find("Other.exe", 1, true) ~= nil,
          "PR35 R7 P1 (scanned Other.exe, was " .. initial .. "): refused before anything is written or started: "
          .. tostring(errors[#errors]))
end

-- (7) The scan read the legacy HostVM.exe, but StopSelectedComponents paused TaijiHost.exe: not the
-- service paused, not switched over.
setupModuleDirUpgrade(keelhostPlain)
registry[hostvmKey].imagepath = '"' .. legacyHostExe .. '" daemon HostVM'
do
    local ok = PostSetup()
    check(ok == false and not hasCommand("setbinpath") and not hasCommand("service start HostVM")
          and registry[hostvmKey].imagepath == '"' .. legacyHostExe .. '" daemon HostVM'
          and #PendingPausedServices() == 1 and reportedChanged(),
          "PR35 R7 P1 (scanned HostVM.exe, paused TaijiHost.exe): not switched, not started: " .. tostring(errors[#errors]))
end

-- (8) Controls: the same repeated scans with the ImagePath as it was: the fragments follow, the
-- service starts.
setupModuleDirUpgrade(keelhostPlain)
do
    local undo = reconcilingOnto(keelhostPlain)
    local ok = postSetupChangingScope(changeSite)
    local entered = undo()
    check(entered == 1 and ok == true and #errors == 0 and files[siteFragment] == true
          and serviceStates["HostVM"] == "running" and #PendingPausedServices() == 0,
          "PR35 R7 P1 (kept, control): repeated scan of TaijiHost.exe: 300-site.xml active, started: "
          .. table.concat(errors, " | "))
end
setupModuleDirUpgrade(keelhostPlain)
do
    local undo = reconcilingOnto(keelhostPlain)
    local ok = postSetupRegisteringAgain(nil, changeSite)
    local entered = undo()
    check(entered == 1 and ok == true and #errors == 0 and files[siteFragment] == true
          and serviceStates["HostVM"] == "running" and #PendingPausedServices() == 0,
          "PR35 R7 P1 (registered again, control): repeated scan of TaijiHost.exe: 300-site.xml active, started: "
          .. table.concat(errors, " | "))
end

-- (9) ConfirmHostModuleScan itself leaves the service as found, at once: a restore run the moment
-- it returns reports it so and does not start it (nor refuse it only because its ImagePath changed).
setupModuleDirUpgrade(keelhostPlain)
do
    local origConfirm = ConfirmHostModuleScan
    local heldAtOnce = nil
    ConfirmHostModuleScan = function(...)
        local ok, msg, registered, leftAsFound = origConfirm(...)
        if leftAsFound then
            local mark = #logs
            local restored = RestorePausedServices()
            local logged = false
            for i = mark + 1, #logs do
                if logs[i]:find("left as found, not started", 1, true) then logged = true end
            end
            heldAtOnce = restored == false and logged
        end
        return ok, msg, registered, leftAsFound
    end
    local undo = reconcilingOnto(otherImage)
    local ok = postSetupChangingScope(changeSite)
    undo()
    ConfirmHostModuleScan = origConfirm
    check(ok == false and heldAtOnce == true and not hasCommand("service start HostVM") and #PendingPausedServices() == 1,
          "PR35 R7 P1: the conflict is held by ConfirmHostModuleScan itself: " .. tostring(heldAtOnce))
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 7 P2 #1: what the handover reads decides. The reviewer's case: legacy executables
-- left, no record of the pause (it was stopped), start_pending at all 21 reads of the wait, stopped
-- at the 22nd (the handover's): the start failed, setup fails, nothing removed. Kept start_pending
-- through the 22nd read keeps the slow-start convention: handed over, the leftovers kept.
----------------------------------------------------------------------------------------------------
local function pendingReads(n, last)
    local list = {}
    for i = 1, n do list[i] = "start_pending" end
    if last then list[n + 1] = last end
    return list
end
for _, initial in ipairs({"stopped", "running"}) do
    setupModuleDirUpgrade(keelhostPlain, nil, nil, nil, initial)
    local recorded = #PendingPausedServices()
    local seen = {}
    local ok, removals = postSetupStartReading(pendingReads(21, "stopped"), function(n, state) seen[n] = state end)
    check(recorded == (initial == "running" and 1 or 0) and seen[21] == "start_pending" and seen[22] == "stopped"
          and ok == false and #removals == 0 and files[lower(legacyHostExe)] == true
          and not hasCommand("delete " .. legacyHostExe),
          "PR35 R7 P2 #1 (was " .. initial .. "): 21 x start_pending, stopped at the handover: setup fails, nothing removed: "
          .. table.concat(errors, " | "))
    check(errors[#errors]:find("未能以 TaijiHost.exe 启动", 1, true) ~= nil and errors[#errors]:find("stopped", 1, true) ~= nil,
          "PR35 R7 P2 #1 (was " .. initial .. "): reported with the state the handover read: " .. tostring(errors[#errors]))

    setupModuleDirUpgrade(keelhostPlain, nil, nil, nil, initial)
    seen = {}
    ok, removals = postSetupStartReading(pendingReads(22), function(n, state) seen[n] = state end)
    check(seen[22] == "start_pending" and ok == true and #errors == 0 and #removals == 0
          and files[lower(legacyHostExe)] == true and #PendingPausedServices() == 0
          and loggedLine("the legacy host executables are kept"),
          "PR35 R7 P2 #1 (was " .. initial .. "): start_pending through the handover: slow start handed over, leftovers kept: "
          .. table.concat(errors, " | "))
end

-- No leftovers, no record: the handover's read is the only one, and stopped there fails setup
-- (nothing restores it); with a record the restore starts it once more (R6 #4), as before.
setupModuleDirUpgrade(keelhostPlain, nil, nil, nil, "stopped")
files[lower(legacyHostExe)] = false
do
    local ok, removals = postSetupStartReading({"stopped"})
    check(ok == false and #removals == 0 and errors[#errors]:find("未能以 TaijiHost.exe 启动", 1, true) ~= nil,
          "PR35 R7 P2 #1 (no leftovers, no record): stopped at the handover fails setup: " .. tostring(errors[#errors]))
end
-- No leftovers, handed over still starting, stopped by the read that would confirm it running.
for _, initial in ipairs({"stopped", "running"}) do
    setupModuleDirUpgrade(keelhostPlain, nil, nil, nil, initial)
    files[lower(legacyHostExe)] = false
    local ok, removals = postSetupStartReading({"start_pending", "stopped"})
    check(ok == false and #removals == 0 and errors[#errors]:find("未能以 TaijiHost.exe 启动", 1, true) ~= nil
          and errors[#errors]:find("stopped", 1, true) ~= nil,
          "PR35 R7 P2 #1 (no leftovers, was " .. initial .. "): handed over starting, then stopped: setup fails: "
          .. tostring(errors[#errors]))
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 7 P2 #2: a registration gone since the scan passes on the registry type of its
-- ImagePath too. The reviewer's case: --module-dir "%SITE%\Mods" in a REG_SZ ImagePath, the
-- registration gone, a new one REG_EXPAND_SZ as the service control manager makes it: refused before
-- anything is registered, as for a registration still there. REG_EXPAND_SZ is carried over.
----------------------------------------------------------------------------------------------------
for _, flip in ipairs({true, false}) do
    setupModuleDirUpgrade(siteImage)
    imagePathKind = "sz"
    local ok = postSetupRegisteringAgain(nil, flip and function() imagePathKind = "expand_sz" end or nil)
    local label = "PR35 R7 P2 #2 (REG_SZ" .. (flip and ", registered again as REG_EXPAND_SZ" or "") .. ")"
    check(ok == false and not hasCommand("service install") and not hasCommand("setbinpath")
          and not hasCommand("service start HostVM") and files[lower(legacyHostExe)] == true
          and not hasCommand("delete " .. legacyHostExe),
          label .. ": % refused before anything is registered, written or started: " .. table.concat(commands, " ; "))
    check(errors[#errors]:find("REG_EXPAND_SZ", 1, true) ~= nil and errors[#errors]:find("the registration that went", 1, true) ~= nil,
          label .. ": reported: " .. tostring(errors[#errors]))
end
setupModuleDirUpgrade(siteImage)
do
    local ok = postSetupRegisteringAgain(nil)
    check(ok == true and #errors == 0 and hasCommand("service install HostVM")
          and hasCommand("setbinpath HostVM " .. siteKeelHost) and registry[hostvmKey].imagepath == siteKeelHost
          and serviceStates["HostVM"] == "running" and files[lower(legacyHostExe)] == false,
          "PR35 R7 P2 #2 (REG_EXPAND_SZ): registered again with --module-dir \"%SITE%\\Mods\" as it was: "
          .. table.concat(errors, " | "))
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 8 P1 #1: a registration the module scan read running no executable this setup may
-- configure is refused as the scan is confirmed, also when it is gone by then, and nothing the scan
-- read of it is carried over to a service registered again. The reviewer's case: the service runs
-- TaijiHost.exe as StartSetup pauses it (or finds it stopped), is pointed at Other.exe with
-- --module-dir "D:\Site Mods" before the scan, and its registration goes after the scan (as
-- RemoveStaleHostFiles starts).
----------------------------------------------------------------------------------------------------
local otherSiteImage = (otherImage:gsub(" daemon", [[ --module-dir "D:\Site Mods" daemon]]))
-- Nothing registered, written, started (by setup or by the restore) or removed.
local function nothingDone()
    return not hasCommand("service install") and not hasCommand("setbinpath")
        and not hasCommand("service start HostVM") and not hasCommand("net.exe start HostVM")
        and files[lower(legacyHostExe)] == true and not hasCommand("delete " .. legacyHostExe)
end
for _, initial in ipairs({"running", "stopped"}) do
    setupModuleDirUpgrade(keelhostPlain, nil, nil, nil, initial)
    local recorded = #PendingPausedServices()
    registry[hostvmKey].imagepath = otherSiteImage
    local origConfirm = ConfirmHostModuleScan
    local first = nil
    ConfirmHostModuleScan = function(...)
        local a, b, c, d = origConfirm(...)
        first = first or {a, b, c, d}
        return a, b, c, d
    end
    local ok = postSetupRegisteringAgain(nil)
    ConfirmHostModuleScan = origConfirm
    local label = "PR35 R8 P1 #1 (scanned Other.exe, registration gone, was " .. initial .. ")"
    check(recorded == (initial == "running" and 1 or 0) and ok == false and nothingDone() and registry[hostvmKey] == nil
          and #PendingPausedServices() == recorded,
          label .. ": nothing registered, written, started or removed: " .. table.concat(commands, " ; "))
    check(first ~= nil and first[1] == false and first[4] == true
          and not loggedLine("compared with the module scan once registered again"),
          label .. ": refused as the scan is confirmed, before the registration is taken as gone")
    check(reportedChanged() and errors[#errors]:find("Other.exe", 1, true) ~= nil
          and errors[#errors]:find("Site Mods", 1, true) == nil,
          label .. ": reported, nothing of Other.exe carried over: " .. tostring(errors[#errors]))
    check(initial ~= "running" or loggedLine("left as found, not started"),
          label .. ": held: the restore does not start it either")
end

-- The registration taken as gone all the same (a confirmation that accepts it, as before this
-- round): what the scan read of Other.exe was never kept, so nothing is registered with its
-- --module-dir, nor at all.
for _, initial in ipairs({"running", "stopped"}) do
    setupModuleDirUpgrade(keelhostPlain, nil, nil, nil, initial)
    local recorded = #PendingPausedServices()
    registry[hostvmKey].imagepath = otherSiteImage
    local origConfirm = ConfirmHostModuleScan
    ConfirmHostModuleScan = function(svc, exe, registeredHere)
        if not registeredHere and registry[hostvmKey] == nil then
            return true, nil, false
        end
        return origConfirm(svc, exe, registeredHere)
    end
    local ok = postSetupRegisteringAgain(nil)
    ConfirmHostModuleScan = origConfirm
    local label = "PR35 R8 P1 #1 (gone taken as gone, was " .. initial .. ")"
    check(ok == false and nothingDone() and registry[hostvmKey] == nil and #PendingPausedServices() == recorded,
          label .. ": not registered again with Other.exe's --module-dir: " .. table.concat(commands, " ; "))
    check(reportedChanged() and errors[#errors]:find("Other.exe", 1, true) ~= nil,
          label .. ": reported: " .. tostring(errors[#errors]))
end

-- Controls: the legacy HostVM.exe (the one paused) scanned with --module-dir "D:\Site Mods" and
-- gone is registered again with it (Round 6 P2 #2 above); TaijiHost.exe scanned and gone, as well.
setupModuleDirUpgrade(keelhostSite, nil, nil, nil, "stopped")
do
    local ok = postSetupRegisteringAgain(nil)
    check(ok == true and #errors == 0 and hasCommand("service install HostVM")
          and registry[hostvmKey].imagepath == keelhostSite and serviceStates["HostVM"] == "running",
          "PR35 R8 P1 #1 (control, TaijiHost.exe scanned, was stopped): registered again with its --module-dir: "
          .. table.concat(errors, " | "))
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 8 P1 #2: PostSetup goes by what the confirmation accepted, whether or not the
-- --module-dir arguments could be parsed: the service is read once more as the confirmation
-- returns. Another executable is left as found (never taken for the legacy one because it is not
-- TaijiHost.exe); the same one with other arguments is confirmed again (the modules scanned again,
-- the fragments following) before anything is written or started.
----------------------------------------------------------------------------------------------------
-- ConfirmHostModuleScan with `after(n)` run as its n-th call returns successfully, its four results
-- passed on as they are; the function returned undoes that and returns the number of calls.
local function confirmingThen(after)
    local origConfirm = ConfirmHostModuleScan
    local calls = 0
    ConfirmHostModuleScan = function(...)
        calls = calls + 1
        local a, b, c, d = origConfirm(...)
        if a then after(calls) end
        return a, b, c, d
    end
    return function()
        ConfirmHostModuleScan = origConfirm
        return calls
    end
end
local legacyDangling = '"' .. legacyHostExe .. '" --module-dir'

-- (1) The reviewer's case: the legacy HostVM.exe with a dangling --module-dir (nothing the scan
-- could parse), pointed at Other.exe as the confirmation returns.
for _, initial in ipairs({"running", "stopped"}) do
    setupModuleDirUpgrade(legacyDangling, nil, nil, nil, initial)
    local recorded = #PendingPausedServices()
    local undo = confirmingThen(function() registry[hostvmKey].imagepath = otherImage end)
    local ok = PostSetup()
    local calls = undo()
    local label = "PR35 R8 P1 #2 (dangling --module-dir, then Other.exe, was " .. initial .. ")"
    check(recorded == (initial == "running" and 1 or 0) and ok == false and calls == 1
          and not hasCommand("setbinpath") and not hasCommand("service start HostVM")
          and not hasCommand("net.exe start HostVM") and registry[hostvmKey].imagepath == otherImage
          and files[lower(legacyHostExe)] == true and not hasCommand("delete " .. legacyHostExe)
          and #PendingPausedServices() == recorded,
          label .. ": Other.exe not written over, nothing started or removed: " .. table.concat(commands, " ; "))
    check(errors[#errors]:find("另一个可执行文件", 1, true) ~= nil and errors[#errors]:find("Other.exe", 1, true) ~= nil
          and errors[#errors]:find(legacyDangling, 1, true) ~= nil,
          label .. ": reported with what was confirmed and what is there now: " .. tostring(errors[#errors]))
    check(initial ~= "running" or loggedLine("left as found, not started"),
          label .. ": held: the restore does not start it either")
end
-- Control: nothing changed after the confirmation: a dangling --module-dir is not switched over,
-- nothing is written that would drop it.
for _, initial in ipairs({"running", "stopped"}) do
    setupModuleDirUpgrade(legacyDangling, nil, nil, nil, initial)
    local ok = PostSetup()
    check(ok == false and not hasCommand("setbinpath") and not hasCommand(keelhostStart)
          and registry[hostvmKey].imagepath == legacyDangling and files[lower(legacyHostExe)] == true
          and errors[#errors]:find("--module-dir 参数", 1, true) ~= nil,
          "PR35 R8 P1 #2 (dangling --module-dir, unchanged, was " .. initial .. "): not switched, nothing written: "
          .. tostring(errors[#errors]))
end

-- (2) The reviewer's direct-start case: TaijiHost.exe without --module-dir (300-site.xml disabled by
-- the scan), pointed at --module-dir "D:\Site Mods" as the confirmation returns: the same
-- executable, confirmed again, the modules scanned again, 300-site.xml active before the start.
for _, initial in ipairs({"running", "stopped"}) do
    setupModuleDirUpgrade(keelhostPlain, nil, nil, nil, initial)
    local undo = confirmingThen(function() registry[hostvmKey].imagepath = keelhostSite end)
    local ok, disabledAtScan = postSetupChangingScope(function() end)
    local calls = undo()
    local label = "PR35 R8 P1 #2 (TaijiHost.exe, then --module-dir \"D:\\Site Mods\", was " .. initial .. ")"
    check(ok == true and disabledAtScan == true and #errors == 0 and calls == 2
          and registry[hostvmKey].imagepath == keelhostSite and serviceStates["HostVM"] == "running"
          and countCommand(keelhostStart) == 1 and not hasCommand("setbinpath") and #PendingPausedServices() == 0,
          label .. ": confirmed again, then started: " .. table.concat(errors, " | "))
    check(files[siteFragment] == true and not files[siteFragment .. ".disabled"] and files[frontFragment .. ".disabled"] == true
          and finishNotice():find("200-frontsensor.xml", 1, true) ~= nil and finishNotice():find("300-site.xml", 1, true) == nil,
          label .. ": 300-site.xml active, no .disabled left, the finish page lists frontsensor only: " .. finishNotice())
    check(loggedLine("changed as the module scan was confirmed") and loggedLine("scanning the modules again")
          and lastIndex(versionCapture) < firstIndex(keelhostStart),
          label .. ": scanned again before the start")
end

-- (3) The switch: the legacy HostVM.exe without --module-dir, given --module-dir "D:\Site Mods" as
-- the confirmation returns: confirmed again, switched with those arguments, 300-site.xml active.
setupModuleDirUpgrade('"' .. legacyHostExe .. '" daemon HostVM')
do
    local legacySite = '"' .. legacyHostExe .. '" --module-dir "D:\\Site Mods" daemon HostVM'
    local undo = confirmingThen(function() registry[hostvmKey].imagepath = legacySite end)
    local ok = PostSetup()
    local calls = undo()
    check(ok == true and #errors == 0 and calls == 2 and countCommand("setbinpath") == 1
          and hasCommand("setbinpath HostVM " .. keelhostSite) and registry[hostvmKey].imagepath == keelhostSite
          and serviceStates["HostVM"] == "running" and files[siteFragment] == true
          and not files[siteFragment .. ".disabled"] and files[lower(legacyHostExe)] == false,
          "PR35 R8 P1 #2 (HostVM.exe, then --module-dir): confirmed again, switched with it, 300-site.xml active: "
          .. table.concat(errors, " | "))
end

-- (4) TaijiHost.exe accepted, then the legacy HostVM.exe (an executable PostSetup could switch from,
-- but not the one accepted): left as found, not switched, not started.
setupModuleDirUpgrade(keelhostPlain)
do
    local legacyImage = '"' .. legacyHostExe .. '" daemon HostVM'
    local undo = confirmingThen(function() registry[hostvmKey].imagepath = legacyImage end)
    local ok = PostSetup()
    local calls = undo()
    check(ok == false and calls == 1 and not hasCommand("setbinpath") and not hasCommand("service start HostVM")
          and not hasCommand("net.exe start HostVM") and registry[hostvmKey].imagepath == legacyImage
          and files[lower(legacyHostExe)] == true and #PendingPausedServices() == 1
          and loggedLine("left as found, not started") and errors[#errors]:find("另一个可执行文件", 1, true) ~= nil,
          "PR35 R8 P1 #2 (TaijiHost.exe, then HostVM.exe): not switched, not started: " .. tostring(errors[#errors]))
end

-- (5) Registered again here: --module-dir "D:\Site Mods" given as the confirmation of the new
-- registration returns: confirmed again, 300-site.xml active before the start.
setupModuleDirUpgrade(keelhostPlain)
do
    local undo = confirmingThen(function(n) if n == 2 then registry[hostvmKey].imagepath = keelhostSite end end)
    local ok = postSetupRegisteringAgain(nil)
    local calls = undo()
    check(ok == true and #errors == 0 and calls == 3 and hasCommand("service install HostVM")
          and registry[hostvmKey].imagepath == keelhostSite and serviceStates["HostVM"] == "running"
          and files[siteFragment] == true and not files[siteFragment .. ".disabled"]
          and lastIndex(versionCapture) < firstIndex(keelhostStart),
          "PR35 R8 P1 #2 (registered again, then --module-dir): confirmed again, 300-site.xml active: "
          .. table.concat(errors, " | "))
end

-- (6) Gone as the confirmation returns: confirmed again (gone), registered again, started.
setupModuleDirUpgrade(keelhostPlain)
do
    local undo = confirmingThen(function(n)
        if n == 1 then
            registry[hostvmKey] = nil
            serviceStates["HostVM"] = nil
        end
    end)
    local ok = PostSetup()
    local calls = undo()
    check(ok == true and #errors == 0 and calls == 3 and hasCommand("service install HostVM")
          and registry[hostvmKey].imagepath == keelhostPlain and serviceStates["HostVM"] == "running"
          and loggedLine("compared with the module scan once registered again"),
          "PR35 R8 P1 #2 (gone after the confirmation): confirmed again, registered again, started: "
          .. table.concat(errors, " | "))
end

-- (7) Other arguments again after every confirmation: setup gives up after the third, nothing
-- written or started, also not by the restore (it was running: held, Round 9 P1).
for _, initial in ipairs({"running", "stopped"}) do
    setupModuleDirUpgrade(keelhostPlain, nil, nil, nil, initial)
    local undo = confirmingThen(function(n)
        registry[hostvmKey].imagepath = '"' .. keelhostExe .. '" --module-dir "D:\\Mods' .. n .. '" daemon HostVM'
    end)
    local ok = PostSetup()
    local calls = undo()
    check(ok == false and calls == 3 and not hasCommand("setbinpath") and not hasCommand(keelhostStart)
          and not hasCommand("net.exe start HostVM") and files[lower(legacyHostExe)] == true
          and errors[#errors]:find("kept changing while setup confirmed the module scan", 1, true) ~= nil,
          "PR35 R8 P1 #2 (changing after every confirmation, was " .. initial .. "): fails after the third, not started: "
          .. tostring(errors[#errors]))
end

-- (8) No module scan to confirm (the registry API it reads with is missing): what is read as the
-- confirmation returns is what PostSetup goes by, and only the legacy HostVM.exe is switched over;
-- Other.exe in its directory is not (never taken for it because it is not TaijiHost.exe).
for _, case in ipairs({{"Other.exe", otherImage, false}, {"HostVM.exe", '"' .. legacyHostExe .. '" daemon HostVM', true}}) do
    setupModuleDirUpgrade(case[2], nil, nil, nil, "stopped")
    local origQuery = installx.RegQueryValue
    installx.RegQueryValue = nil
    local ok = PostSetup()
    installx.RegQueryValue = origQuery
    local label = "PR35 R8 P1 #2 (no scan, " .. case[1] .. ")"
    if case[3] then
        check(ok == true and #errors == 0 and hasCommand("setbinpath HostVM " .. keelhostPlain)
              and registry[hostvmKey].imagepath == keelhostPlain and serviceStates["HostVM"] == "running"
              and files[lower(legacyHostExe)] == false,
              label .. ": switched over and started: " .. table.concat(errors, " | "))
    else
        check(ok == false and not hasCommand("setbinpath") and not hasCommand("service start HostVM")
              and not hasCommand("net.exe start HostVM") and registry[hostvmKey].imagepath == otherImage
              and files[lower(legacyHostExe)] == true and not hasCommand("delete " .. legacyHostExe)
              and reportedChanged() and errors[#errors]:find("Other.exe", 1, true) ~= nil,
              label .. ": not switched, not started, nothing removed: " .. tostring(errors[#errors]))
    end
end

-- (9) The executable is fixed before anything is read again: the ImagePath could not be read as the
-- scan read it, and runs TaijiHost.exe (the one paused) as the scan is confirmed: that is the one
-- fixed, the modules are scanned again, the fragments follow, and the service starts.
setupModuleDirUpgrade(keelhostPlain)
do
    local origQuery = installx.RegQueryValue
    local failing = true
    installx.RegQueryValue = function(root, path, name)
        if failing and lower(path) == hostvmKey and lower(name) == "imagepath" then
            return nil, 5, "value"
        end
        return origQuery(root, path, name)
    end
    local ok = postSetupChangingScope(function() failing = false end)
    installx.RegQueryValue = origQuery
    check(ok == true and #errors == 0 and serviceStates["HostVM"] == "running" and loggedLine("scanning the modules again")
          and files[siteFragment .. ".disabled"] == true and files[siteFragment] ~= true,
          "PR35 R8 P1 #2 (ImagePath unreadable at the scan, TaijiHost.exe as it is confirmed): scanned again, started: "
          .. table.concat(errors, " | "))
end

-- (10) Pointed at Other.exe (with --module-dir "D:\Site Mods") after the scan: the confirmation
-- compares the executable before anything else, so it is refused at its first read, before any
-- scan is repeated for it.
setupModuleDirUpgrade(keelhostPlain)
do
    local origReconcile = ReconcileHostFragments
    local entered = 0
    ReconcileHostFragments = function(...)
        entered = entered + 1
        return origReconcile(...)
    end
    local ok = postSetupChangingScope(function() registry[hostvmKey].imagepath = otherSiteImage end)
    ReconcileHostFragments = origReconcile
    check(ok == false and entered == 0 and not hasCommand("setbinpath") and leftOn(otherSiteImage)
          and errors[#errors]:find("属于另一处安装", 1, true) ~= nil,
          "PR35 R8 P1 #2 (Other.exe after the scan): refused at the first read, no scan repeated: " .. tostring(errors[#errors]))
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 9 P1: a confirmation that fails because the fragments may no longer match what the
-- host service is started with (one that cannot be put back, a value that keeps changing, the
-- confirmations running out) leaves the service as found: never started on them, also not by the
-- restore, whatever executable it runs. The reviewer's cases: TaijiHost.exe without --module-dir,
-- given --module-dir "D:\Site Mods" as the first confirmation returns and 300-site.xml that cannot
-- be put back; and the ImagePath switching between the two after every confirmation.
----------------------------------------------------------------------------------------------------
-- Nothing started, by setup or by the restore; the record of the pause (held: the restore reports
-- it left as found) and the legacy host kept.
local function heldNotStarted(recorded, initial)
    return countCommand("service start HostVM") == 0 and countCommand("net.exe start HostVM") == 0
        and serviceStates["HostVM"] ~= "running" and #PendingPausedServices() == recorded
        and files[lower(legacyHostExe)] == true and not hasCommand("delete " .. legacyHostExe)
        and (initial ~= "running" or loggedLine("left as found, not started"))
end
for _, initial in ipairs({"running", "stopped"}) do
    -- (1) 300-site.xml cannot be put back after the confirmation found --module-dir "D:\Site Mods".
    setupModuleDirUpgrade(keelhostPlain, nil, nil, nil, initial)
    local recorded = #PendingPausedServices()
    local origMove = installx.FilePathMove
    installx.FilePathMove = function(src, dst)
        if lower(dst) == siteFragment then
            table.insert(commands, "move refused " .. src .. " -> " .. dst)
            return false, 5
        end
        return origMove(src, dst)
    end
    local undo = confirmingThen(function(n) if n == 1 then registry[hostvmKey].imagepath = keelhostSite end end)
    local ok = PostSetup()
    local calls = undo()
    installx.FilePathMove = origMove
    local label = "PR35 R9 P1 (300-site.xml cannot be put back, was " .. initial .. ")"
    check(recorded == (initial == "running" and 1 or 0) and ok == false and calls == 2 and hasCommand("move refused")
          and heldNotStarted(recorded, initial) and not hasCommand("setbinpath")
          and registry[hostvmKey].imagepath == keelhostSite and files[siteFragment .. ".disabled"] == true,
          label .. ": not started, also not by the restore, the record and the legacy host kept: "
          .. table.concat(commands, " ; "))
    check(errors[#errors]:find("调整配置片段失败", 1, true) ~= nil and errors[#errors]:find("300-site.xml", 1, true) ~= nil,
          label .. ": reported: " .. tostring(errors[#errors]))

    -- (2) The ImagePath switching between --module-dir "D:\Site Mods" and none after every
    -- confirmation: the confirmations run out, the fragments decided for the other one.
    setupModuleDirUpgrade(keelhostPlain, nil, nil, nil, initial)
    undo = confirmingThen(function(n)
        registry[hostvmKey].imagepath = (n % 2 == 1) and keelhostSite or keelhostPlain
    end)
    ok = PostSetup()
    calls = undo()
    label = "PR35 R9 P1 (switching after every confirmation, was " .. initial .. ")"
    check(ok == false and calls == 3 and heldNotStarted(recorded, initial) and not hasCommand("setbinpath")
          and registry[hostvmKey].imagepath == keelhostSite and files[siteFragment .. ".disabled"] == true,
          label .. ": not started, also not by the restore, the record and the legacy host kept: "
          .. table.concat(commands, " ; "))
    check(errors[#errors]:find("kept changing while setup confirmed the module scan", 1, true) ~= nil,
          label .. ": reported: " .. tostring(errors[#errors]))

    -- (3) KEELHOST_MODULE_PATH changing at every read while the confirmation scans again: its own
    -- rounds run out.
    setupModuleDirUpgrade(keelhostPlain, nil, nil, nil, initial)
    local origQuery = installx.RegQueryValue
    local reads, drifting = 0, false
    installx.RegQueryValue = function(root, path, name)
        if drifting and lower(path) == hostvmKey and lower(name) == "environment" then
            reads = reads + 1
            return {"KEELHOST_MODULE_PATH=D:\\Mods" .. reads}, "multi_sz"
        end
        return origQuery(root, path, name)
    end
    ok = postSetupChangingScope(function() drifting = true end)
    installx.RegQueryValue = origQuery
    label = "PR35 R9 P1 (Environment changing at every read, was " .. initial .. ")"
    check(ok == false and reads >= 6 and heldNotStarted(recorded, initial) and not hasCommand("setbinpath")
          and errors[#errors]:find("kept changing while setup read them", 1, true) ~= nil,
          label .. ": not started, also not by the restore: " .. tostring(errors[#errors]))
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 9 P2: registered again here, the service read as its confirmation returns must be
-- registered, readable and run the TaijiHost.exe `service install` registered, with a scan to confirm
-- or without one; and right before the start, whichever way it got there, it is read once more.
-- The reviewer's case: no scan (the registry API it reads with is missing), the registration gone
-- after the scan, Other.exe as the second confirmation (the registration's) returns.
----------------------------------------------------------------------------------------------------
for _, scanned in ipairs({false, true}) do
    for _, initial in ipairs({"running", "stopped"}) do
        setupModuleDirUpgrade(keelhostPlain, nil, nil, nil, initial)
        local recorded = #PendingPausedServices()
        local origQuery = installx.RegQueryValue
        if not scanned then installx.RegQueryValue = nil end
        local undo = confirmingThen(function(n) if n == 2 then registry[hostvmKey].imagepath = otherImage end end)
        local ok = postSetupRegisteringAgain(nil)
        local calls = undo()
        installx.RegQueryValue = origQuery
        local label = "PR35 R9 P2 (" .. (scanned and "scan" or "no scan") .. ", Other.exe after the registration's"
                      .. " confirmation, was " .. initial .. ")"
        check(ok == false and calls == 2 and hasCommand("service install HostVM") and heldNotStarted(recorded, initial)
              and registry[hostvmKey].imagepath == otherImage and not hasCommand("setbinpath"),
              label .. ": nothing started after the install, also not by the restore, nothing removed: "
              .. table.concat(commands, " ; "))
        check(errors[#errors]:find("另一个可执行文件", 1, true) ~= nil and errors[#errors]:find("Other.exe", 1, true) ~= nil,
              label .. ": reported: " .. tostring(errors[#errors]))
    end
end

-- Right before the start: TaijiHost.exe accepted and read once more as accepted, then Other.exe as
-- the start is about to be sent (the read right before it finds it): not started, also not by the
-- restore.
for _, initial in ipairs({"running", "stopped"}) do
    setupModuleDirUpgrade(keelhostPlain, nil, nil, nil, initial)
    local recorded = #PendingPausedServices()
    local origGet = installx.RegGetValue
    local armed, swapped = false, false
    installx.RegGetValue = function(root, path, name)
        if armed and not swapped and lower(path) == hostvmKey and lower(name) == "imagepath" then
            swapped = true
            registry[hostvmKey].imagepath = otherImage
        end
        return origGet(root, path, name)
    end
    local undo = confirmingThen(function() armed = true end)
    local ok = PostSetup()
    undo()
    installx.RegGetValue = origGet
    check(ok == false and swapped and heldNotStarted(recorded, initial) and registry[hostvmKey].imagepath == otherImage
          and not hasCommand("setbinpath") and reportedChanged() and errors[#errors]:find("Other.exe", 1, true) ~= nil,
          "PR35 R9 P2 (Other.exe right before the start, was " .. initial .. "): not started, also not by the restore: "
          .. tostring(errors[#errors]))
end

-- No scan, and the registration made here gone, or its ImagePath no longer readable, as its
-- confirmation returns: refused at that read, named as what `service install` registered.
for _, case in ipairs({{"gone", "(not registered)"}, {"unreadable", "(ImagePath unreadable)"}}) do
    for _, initial in ipairs({"running", "stopped"}) do
        setupModuleDirUpgrade(keelhostPlain, nil, nil, nil, initial)
        local recorded = #PendingPausedServices()
        local origQuery = installx.RegQueryValue
        installx.RegQueryValue = nil
        local undo = confirmingThen(function(n)
            if n ~= 2 then return end
            if case[1] == "gone" then
                registry[hostvmKey] = nil
                serviceStates["HostVM"] = nil
            else
                registry[hostvmKey].imagepath = nil
            end
        end)
        local ok = postSetupRegisteringAgain(nil)
        local calls = undo()
        installx.RegQueryValue = origQuery
        check(ok == false and calls == 2 and hasCommand("service install HostVM") and heldNotStarted(recorded, initial)
              and errors[#errors]:find(keelhostExe, 1, true) ~= nil and errors[#errors]:find(case[2], 1, true) ~= nil,
              "PR35 R9 P2 (no scan, registration " .. case[1] .. " after its confirmation, was " .. initial
              .. "): refused, not started: " .. tostring(errors[#errors]))
    end
end

-- With a scan to confirm, a registration made here that is gone is refused by ConfirmHostModuleScan
-- itself, independently of the read after it (two checks, each refusing on its own).
setupModuleDirUpgrade(keelhostPlain)
do
    local origConfirm = ConfirmHostModuleScan
    local result = nil
    ConfirmHostModuleScan = function(svc, exe, registeredHere)
        if registeredHere then
            registry[hostvmKey] = nil
            serviceStates["HostVM"] = nil
            local a, b, c, d = origConfirm(svc, exe, registeredHere)
            result = {a, b}
            return a, b, c, d
        end
        return origConfirm(svc, exe, registeredHere)
    end
    local ok = postSetupRegisteringAgain(nil)
    ConfirmHostModuleScan = origConfirm
    check(ok == false and result ~= nil and result[1] == false
          and tostring(result[2]):find("(not registered)", 1, true) ~= nil and not hasCommand(keelhostStart),
          "PR35 R9 P2 (registration made here gone): refused by the confirmation itself: " .. tostring(result and result[2]))
end

----------------------------------------------------------------------------------------------------
-- PR #35 Round 10 P1: right before the start, the ImagePath must be exactly the command line the
-- fragments were reconciled with (as confirmed, as switched here and read back, or as confirmed
-- once registered again), not only one that runs TaijiHost.exe. The reviewer's cases: the same
-- TaijiHost.exe given or losing --module-dir "D:\Site Mods" at the read right before the start
-- (keelhostPlain -> keelhostSite, keelhostSite -> keelhostPlain), running or stopped: left as found,
-- never started, also not by the restore, the legacy host kept, the fragments as reconciled.
----------------------------------------------------------------------------------------------------
-- installx.RegGetValue with the HostVM ImagePath set to `image` at the `nth` read of it once
-- `armed()` says so; the function returned undoes that and returns whether it was set.
local function imageAtRead(image, nth, armed)
    local origGet = installx.RegGetValue
    local reads, swapped = 0, false
    installx.RegGetValue = function(root, path, name)
        if not swapped and armed() and lower(path) == hostvmKey and lower(name) == "imagepath" then
            reads = reads + 1
            if reads == nth then
                swapped = true
                registry[hostvmKey].imagepath = image
            end
        end
        return origGet(root, path, name)
    end
    return function()
        installx.RegGetValue = origGet
        return swapped
    end
end
-- Refused by the read right before the start, naming the command line read and the one expected.
local function refusedBeforeStart(found, expected)
    return tostring(errors[#errors]):find("changed before the service was started；当前 " .. found .. "，期望 "
                                          .. expected .. "）", 1, true) ~= nil
end
-- 300-site.xml as reconciled for `image`: active with --module-dir "D:\Site Mods", disabled without.
local function siteFragmentFor(image)
    if image == keelhostSite then
        return files[siteFragment] == true and files[siteFragment .. ".disabled"] ~= true
    end
    return files[siteFragment] ~= true and files[siteFragment .. ".disabled"] == true
end
local r10Changes = {{keelhostPlain, keelhostSite}, {keelhostSite, keelhostPlain}}
local function r10Label(case)
    return (case[1] == keelhostPlain and "keelhostPlain -> keelhostSite" or "keelhostSite -> keelhostPlain")
end

-- (1) Started as it is: TaijiHost.exe confirmed once, the read right before the start finds the
-- other command line.
for _, case in ipairs(r10Changes) do
    for _, initial in ipairs({"running", "stopped"}) do
        setupModuleDirUpgrade(case[1], nil, nil, nil, initial)
        local recorded = #PendingPausedServices()
        local confirmed = false
        local undoConfirm = confirmingThen(function() confirmed = true end)
        local undoRead = imageAtRead(case[2], 1, function() return confirmed end)
        local ok = PostSetup()
        local swapped, calls = undoRead(), undoConfirm()
        local label = "PR35 R10 P1 (started as it is, " .. r10Label(case) .. " right before the start, was " .. initial .. ")"
        check(ok == false and swapped and calls == 1 and heldNotStarted(recorded, initial)
              and registry[hostvmKey].imagepath == case[2] and not hasCommand("setbinpath") and siteFragmentFor(case[1]),
              label .. ": not started, also not by the restore, legacy host kept: " .. table.concat(commands, " ; "))
        check(refusedBeforeStart(case[2], case[1]), label .. ": reported: " .. tostring(errors[#errors]))
    end
end

-- (2) Switched here from the legacy HostVM.exe: the command line written and read back, then the
-- other one at the read right before the start.
for _, case in ipairs(r10Changes) do
    for _, initial in ipairs({"running", "stopped"}) do
        local legacyImage = case[1] == keelhostSite and '"' .. legacyHostExe .. '" --module-dir "D:\\Site Mods" daemon HostVM'
                            or '"' .. legacyHostExe .. '" daemon HostVM'
        setupModuleDirUpgrade(legacyImage, nil, nil, nil, initial)
        local recorded = #PendingPausedServices()
        local origSet = installx.ServiceSetBinaryPath
        local written = false
        installx.ServiceSetBinaryPath = function(...)
            local a, b = origSet(...)
            written = true
            return a, b
        end
        local undoRead = imageAtRead(case[2], 2, function() return written end)
        local ok = PostSetup()
        local swapped = undoRead()
        installx.ServiceSetBinaryPath = origSet
        local label = "PR35 R10 P1 (switched from " .. legacyImage .. ", " .. r10Label(case) .. " right before the start, was "
                      .. initial .. ")"
        check(ok == false and swapped and heldNotStarted(recorded, initial) and registry[hostvmKey].imagepath == case[2]
              and countCommand("setbinpath") == 1 and hasCommand("setbinpath HostVM " .. case[1]) and siteFragmentFor(case[1]),
              label .. ": not started, also not by the restore, legacy host kept: " .. table.concat(commands, " ; "))
        check(refusedBeforeStart(case[2], case[1]), label .. ": reported: " .. tostring(errors[#errors]))
    end
end

-- (3) Registered again here (with --module-dir "D:\Site Mods" carried over, or without arguments):
-- confirmed after the registration, then the other command line at the read right before the start.
for _, case in ipairs(r10Changes) do
    for _, initial in ipairs({"running", "stopped"}) do
        setupModuleDirUpgrade(case[1], nil, nil, nil, initial)
        local recorded = #PendingPausedServices()
        local confirmedHere = false
        local undoConfirm = confirmingThen(function(n) if n == 2 then confirmedHere = true end end)
        local undoRead = imageAtRead(case[2], 1, function() return confirmedHere end)
        local ok = postSetupRegisteringAgain(nil)
        local swapped, calls = undoRead(), undoConfirm()
        local label = "PR35 R10 P1 (registered again, " .. r10Label(case) .. " right before the start, was " .. initial .. ")"
        check(ok == false and swapped and calls == 2 and hasCommand("service install HostVM")
              and heldNotStarted(recorded, initial) and registry[hostvmKey].imagepath == case[2]
              and countCommand("setbinpath") == (case[1] == keelhostSite and 1 or 0) and siteFragmentFor(case[1]),
              label .. ": not started, also not by the restore, legacy host kept: " .. table.concat(commands, " ; "))
        check(refusedBeforeStart(case[2], case[1]), label .. ": reported: " .. tostring(errors[#errors]))
    end
end

print("Component selection: " .. count .. " cases passed")
