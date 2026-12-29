-- Run from the repository root: lua tests/test_taijimpc5_hostvm5.lua
-- Verifies that TaijiMPC5's Install.lua and UnInstall.lua:
--   1. Manage HostVM5 internally via HostVM5\KeelHost.exe + HostVM5\keelhost.xml (while keeping
--      the HostVM5 directory and HostVM5 Windows service name);
--   2. Migrate legacy HostVM5 upgrades (HostVM5\HostVM.exe + hostvm.xml + hostvm.d\ -> KeelHost.exe
--      + keelhost.xml + keelhost.d\, cleaning all legacy HostVM5 entries so KeelHost.exe starts);
--   3. Coexist safely with TaijiMPC6 under both the new "KeelHost" service/dir and legacy "HostVM"
--      service/dir (including migrated "HostVM" -> KeelHost\KeelHost.exe);
--   4. Enforce ImagePath ownership before stopping or removing HostVM5.

local HKLM = 2
local HKCR = 0
local INSTALL_SCRIPT = "projects/TaijiMPC/Install/Install.lua"
local UNINSTALL_SCRIPT = "projects/TaijiMPC/UnInstall/res/UnInstall.lua"

local function norm(path)
    return tostring(path or ""):gsub("/", "\\"):gsub("\\+$", ""):lower()
end

local function listContains(list, needle)
    for _, v in ipairs(list or {}) do
        if v == needle then return true end
    end
    return false
end

local function listContainsLower(list, needle)
    local target = needle:lower()
    for _, v in ipairs(list or {}) do
        if tostring(v):lower() == target then return true end
    end
    return false
end

local function makeState(opts)
    opts = opts or {}
    local files = {}
    for _, p in ipairs(opts.files or {}) do
        files[norm(p)] = true
    end
    local dirFiles = {}
    for dir, list in pairs(opts.dirFiles or {}) do
        local copy = {}
        for i, name in ipairs(list) do copy[i] = name end
        dirFiles[norm(dir)] = copy
    end
    local dirSubdirs = {}
    for dir, list in pairs(opts.dirSubdirs or {}) do
        local copy = {}
        for i, name in ipairs(list) do copy[i] = name end
        dirSubdirs[norm(dir)] = copy
    end
    local registry = {}
    for keyPath, values in pairs(opts.registry or {}) do
        local k = keyPath:lower()
        registry[k] = {}
        for name, val in pairs(values) do
            registry[k][name:lower()] = val
        end
    end
    local services = {}
    for name, st in pairs(opts.services or {}) do
        services[name:lower()] = st
    end
    local options = {}
    for name, sel in pairs(opts.options or {}) do
        options[name] = sel
    end
    local failDelete = {}
    for _, p in ipairs(opts.failDelete or {}) do
        failDelete[norm(p)] = true
    end
    local failMove = {}
    for _, p in ipairs(opts.failMove or {}) do
        failMove[norm(p)] = true
    end
    local args = {}
    for k, v in pairs(opts.args or {}) do
        args[k] = v
    end

    local state = {
        files = files,
        fileText = opts.fileText or {},
        dirFiles = dirFiles,
        dirSubdirs = dirSubdirs,
        registry = registry,
        services = services,
        options = options,
        args = args,
        failServiceConfig = opts.failServiceConfig == true,
        uiEnabled = {},
        uiVisible = {},
        killed = {},
        stoppedAtPath = {},
        executed = {},
        batches = {},
        copied = {},
        moved = {},
        deleted = {},
        unzipCalls = {},
        shortcuts = {},
        progress = {},
        logs = {},
        regDeletedKeys = {},
        regDeletedValues = {},
        setupFailed = nil,
    }

    local function regGet(root, path, name)
        if root ~= HKLM then return nil end
        local key = path:lower()
        local entry = state.registry[key]
        if entry == nil then return nil end
        if name == "" then return true end
        return entry[name:lower()]
    end

    local function regSet(root, path, name, value)
        if root ~= HKLM then return true end
        local key = path:lower()
        state.registry[key] = state.registry[key] or {}
        state.registry[key][name:lower()] = value
        return true
    end

    local function regDeleteKey(root, path, name)
        if root ~= HKLM then return true end
        local full = (path .. "\\" .. name):lower()
        table.insert(state.regDeletedKeys, path .. "\\" .. name)
        for k in pairs(state.registry) do
            if k == full or k:sub(1, #full + 1) == full .. "\\" then
                state.registry[k] = nil
            end
        end
        return true
    end

    local function regDeleteValue(root, path, name)
        if root ~= HKLM then return true end
        table.insert(state.regDeletedValues, path .. "|" .. name)
        local key = path:lower()
        if state.registry[key] then
            state.registry[key][name:lower()] = nil
        end
        return true
    end

    local function fileCopy(src, dst, failIfExists)
        if not state.files[norm(src)] then return false, 2 end
        if failIfExists and state.files[norm(dst)] then return false, 80 end
        table.insert(state.copied, src .. " -> " .. dst)
        state.files[norm(dst)] = true
        return true, 0
    end

    local function fileMove(src, dst)
        local sp = norm(src)
        local dp = norm(dst)
        if failMove[sp] or not state.files[sp] then return false, 5 end
        table.insert(state.moved, src .. " -> " .. dst)
        state.files[dp] = true
        state.files[sp] = nil
        local children = {}
        for k, v in pairs(state.files) do
            if k:sub(1, #sp + 1) == sp .. "\\" then children[k] = v end
        end
        for k, v in pairs(children) do
            state.files[dp .. k:sub(#sp + 1)] = v
            state.files[k] = nil
        end
        return true, 0
    end

    local function fileDelete(path)
        table.insert(state.deleted, path)
        local p = norm(path)
        if failDelete[p] then return false end
        state.files[p] = nil
        for k in pairs(state.files) do
            if k:sub(1, #p + 1) == p .. "\\" then state.files[k] = nil end
        end
        -- If deleting a file inside a tracked dirFiles folder, remove it from that listing too.
        local parent, leaf = p:match("^(.*)\\([^\\]+)$")
        if parent and state.dirFiles[parent] then
            local kept = {}
            for _, f in ipairs(state.dirFiles[parent]) do
                if f:lower() ~= leaf then table.insert(kept, f) end
            end
            state.dirFiles[parent] = kept
        end
        return true
    end

    local env = setmetatable({}, {__index = _G})
    assert(loadfile("libsrc/InstallXpress/install_base.lua", "t", env))()
    env.HRootKey = {
        HKEY_CLASSES_ROOT = HKCR,
        HKEY_LOCAL_MACHINE = HKLM,
    }
    env.CSIDL = {
        COMMON_DESKTOPDIRECTORY = 25,
        COMMON_STARTMENU = 22,
    }
    env.DataCollectorState = function() return state.services.taijidatacollector or "absent" end
    env.RunDataCollectorBatch = function() return true end
    env.RunBatchFile = function(path, wait)
        table.insert(state.batches, {path = path, wait = wait})
        return true
    end
    env.ErrorHint = function(msg)
        state.errorHint = msg
    end
    env.installx = {
        LogPrint = function(line) state.logs[#state.logs + 1] = line end,
        SysACP = function() return 936 end,
        SysGetArg = function(name) return state.args[name] end,
        SetupFailed = function(reason) state.setupFailed = reason return true end,
        RunAsAdmin = function() return true end,
        DiskFreeSpace = function() return 10 * 1024 * 1024 * 1024 end,
        DuiText = function() return true end,
        DuiVisible = function(ctrl, visible)
            if visible == nil then return state.uiVisible[ctrl] == true end
            state.uiVisible[ctrl] = visible
            return true
        end,
        DuiEnable = function(ctrl, enabled)
            state.uiEnabled[ctrl] = enabled
            return true
        end,
        DuiWindowPos = function() return true end,
        DuiSetBkImage = function() return true end,
        DuiProgress = function(ctrl, pct, text)
            table.insert(state.progress, {ctrl = ctrl, pct = pct, text = text})
            return true
        end,
        DuiOptionSelect = function(name)
            return state.options[name] == true
        end,
        FilePathExists = function(path)
            return state.files[norm(path)] == true
        end,
        FilePathMkdir = function(path)
            state.files[norm(path)] = true
            return true
        end,
        FilePathCopy = fileCopy,
        FilePathMove = fileMove,
        FilePathDelete = fileDelete,
        FilePathListFiles = function(path)
            return state.dirFiles[norm(path)] or {}
        end,
        FilePathListDirs = function(path)
            if path:match("[^\\]+$") == "TaiJiDataSvc" then return {"bin", "data"} end
            return state.dirSubdirs[norm(path)] or {}
        end,
        FileReadText = function(path)
            for k, v in pairs(state.fileText) do
                if norm(k) == norm(path) then return v, 0 end
            end
            return nil, 2
        end,
        FilePathCreateShortCut = function(lnk, target, workdir, desc)
            table.insert(state.shortcuts, {lnk = lnk, target = target, workdir = workdir, desc = desc})
            return true
        end,
        FilePathGetSpecialLocation = function(csidl)
            if csidl == 25 then return "C:\\Users\\Public\\Desktop" end
            if csidl == 22 then return "C:\\ProgramData\\Microsoft\\Windows\\Start Menu" end
            return ""
        end,
        FilePathUnzip = function(resourceIDs, dir, skipPrefixes)
            table.insert(state.unzipCalls, {ids = resourceIDs, dir = dir, skip = skipPrefixes})
            return true
        end,
        ProcessKill = function(name)
            table.insert(state.killed, name)
            return true
        end,
        ProcessStopAtPath = function(path)
            table.insert(state.stoppedAtPath, path)
            return true, 0
        end,
        ProcessExecute = function(cmd, hidden, wait)
            table.insert(state.executed, {cmd = cmd, hidden = hidden, wait = wait})
            if cmd:find("service start TaijiHost5", 1, true) then state.services.taijihost5 = "running" end
            if cmd:find("stop TaijiHost5", 1, true) then state.services.taijihost5 = "stopped" end
            if cmd:find("stop HostVM5", 1, true) then state.services.hostvm5 = "stopped" end
            -- Reflect service remove/delete/install/config in the mock registry.
            local removed = cmd:match("service remove ([%w%._%-]+)$") or cmd:match("sc%.exe delete ([%w%._%-]+)$")
            if removed then
                state.registry[("system\\currentcontrolset\\services\\" .. removed):lower()] = nil
            elseif not state.failServiceConfig then
                local exe, svc = cmd:match('^"([^"]+)"%s+service%s+install%s+([%w%._%-]+)$')
                if exe and svc then
                    state.registry[("system\\currentcontrolset\\services\\" .. svc):lower()] = {
                        imagepath = '"' .. exe .. '" daemon ' .. svc,
                    }
                else
                    local scSvc, scBin = cmd:match('^sc%.exe%s+config%s+([%w%._%-]+)%s+binPath=%s+"(.+)"$')
                    if scSvc and scBin then
                        scBin = scBin:gsub('\\"', '"')
                        local key = ("system\\currentcontrolset\\services\\" .. scSvc):lower()
                        state.registry[key] = state.registry[key] or {}
                        state.registry[key].imagepath = scBin
                    end
                end
            end
            return true
        end,
        ServiceState = function(name)
            return state.services[name:lower()]
        end,
        RegGetValue = function(root, path, name)
            if path:find("Runtimes\\x86", 1, true) then
                path = "SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"
            end
            return regGet(root, path, name)
        end,
        FilePathCreateInheriting = function() return true end,
        FilePathIsHardened = function() return false end,
        FilePathRestoreInheritance = function() return 0, nil, 0 end,
        FilePathSecure = function() return true end,
        FilePathAllowUsersModify = function(path, directory)
            state.allowed = state.allowed or {}
            table.insert(state.allowed, path .. (directory and " dir" or " file"))
            if state.denyAllow then return false, path, 5 end
            return true
        end,
        RegGetDefaultValue = function() return nil end,
        RegSetValue = regSet,
        RegDeleteKey = regDeleteKey,
        RegDeleteValue = regDeleteValue,
        SysPathAdd = function() return true end,
        SysEnvSet = function() return true end,
    }
    return env, state
end

local function loadScript(path, opts)
    local env, state = makeState(opts)
    assert(loadfile(path, "t", env))()
    return env, state
end

local count = 0

-- The client writes its .ini and log as an ordinary user: PostSetup, after the archive was unpacked,
-- opens exactly these two, and the config.ini of an installed TaiJiDataClient, running or not. A
-- failure is logged and does not stop the setup.
for _, case in ipairs({{}, {denied = true}, {collector = "stopped"}, {collector = "running"}, {collector = "stopped", denied = true}}) do
    local denied, config = case.denied, "C:\\TaijiControl\\TaiJiDataClient\\config.ini"
    local files = {"C:\\TaijiControl"}
    if case.collector then table.insert(files, config) end
    local env, state = loadScript(INSTALL_SCRIPT, {files = files, services = {TaiJiDataCollector = case.collector}})
    state.denyAllow = denied
    env.OnInitialize()
    pcall(env.PostSetup)
    local dir = "C:\\TaijiControl\\TaiJiMPC5\\"
    assert(#state.allowed == (case.collector and 3 or 2) and state.allowed[1] == dir .. "TaiJiMPC.ini file"
           and state.allowed[2] == dir .. "log dir" and state.allowed[3] == (case.collector and config .. " file" or nil),
           table.concat(state.allowed, "; "))
    local warnings = 0
    for _, line in ipairs(state.logs) do
        if line:find("WARNING: Users cannot write", 1, true) then warnings = warnings + 1 end
    end
    assert(warnings == (denied and #state.allowed or 0), "warnings " .. warnings)
    assert(#state.progress > 0 and state.progress[#state.progress].pct == 94, "setup went on")
    count = count + 1
end

-- An existing TaiJiMPC.ini is not overwritten; a first install gets the packaged one.
for _, existing in ipairs({false, true}) do
    local files = {"C:\\TaijiControl"}
    if existing then table.insert(files, "C:\\TaijiControl\\TaiJiMPC5\\TaiJiMPC.ini") end
    local env, state = loadScript(INSTALL_SCRIPT, {files = files})
    env.OnInitialize()
    env.StartSetup()
    assert(#state.unzipCalls == 1)
    assert(listContains(state.unzipCalls[1].skip, "TaiJiMPC5\\TaiJiMPC.ini") == existing, "existing " .. tostring(existing))
    assert(not listContains(state.unzipCalls[1].skip, "TaiJiMPC5"), "the client itself is always updated")
    count = count + 1
end

-- PostSetup moves the port of an ini from before TaijiHost5 once TaijiHost5 runs, keeps every other
-- byte, and opens the file to the users again after that (writing replaces it).
do
    local function ini(hostvm) return "\239\187\191[Multi-Language]\r\nLanguage = \214\208\r\nPort=36001\r\n\r\n" .. hostvm end
    local path = "C:\\TaijiControl\\TaiJiMPC5\\TaiJiMPC.ini"
    local host = "C:\\TaijiControl\\TaijiHost5\\"
    local function post(text, mode)
        local env, state = loadScript(INSTALL_SCRIPT, {
            files = {"C:\\TaijiControl", path, host .. "TaijiHost.exe", host .. "keelhost.xml", host .. "keelhost.default.xml"},
            fileText = {[path] = text},
            registry = {
                ["SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"] = {Installed = 1, Major = 14, Minor = 52, Bld = 37029},
                ["SOFTWARE\\Aladdin Knowledge Systems\\HASP\\Driver\\Installer"] = {DrvPkgVersion = "10.33"},
            },
            services = {TaiJiOPCSim = "running"},
        })
        local written, allowedBefore
        env.installx.FileWriteText = function(target, body)
            assert(target == path)
            assert(state.services.taijihost5 == "running", "changed before TaijiHost5 runs")
            if mode == "denied" then return false, 5 end
            written, allowedBefore = body, #state.allowed
            return true, 0
        end
        local run, read = env.installx.ProcessExecute, env.installx.FileReadText
        env.installx.ProcessExecute = function(cmd, ...)
            if mode == "no host" and cmd:find("service start TaijiHost5", 1, true) then return false end
            return run(cmd, ...)
        end
        env.installx.FileReadText = function(target)
            if target == path and type(mode) == "number" then return nil, mode end
            return read(target)
        end
        env.OnInitialize()
        assert((env.PostSetup() ~= false) == (mode ~= "no host"))
        assert(#state.allowed == (written and 4 or 2), "users can still write it")
        assert(written == nil or allowedBefore == 2, "opened again after it was replaced")
        return written, table.concat(state.logs, "\n")
    end
    local tail = "\r\nMPCVM=main\r\n[Recent Project]\r\nRecentFile0=D:\\\185\164\179\204\\a.ojp\r\nPort=36001\r\n"
    for before, after in pairs({
        ["[HostVM]\r\nHost=127.0.0.1\r\nPort=36001"] = "[HostVM]\r\nHost=127.0.0.1\r\nPort=22551",
        ["[hostvm]\r\nport =  36001 "] = "[hostvm]\r\nport =  22551 ",
        ["[HostVM]\nPort=36001\nHost = LocalHost"] = "[HostVM]\nPort=22551\nHost = LocalHost",
        ["  [ HostVM ]\r\nPort=36001 ; default"] = "  [ HostVM ]\r\nPort=22551 ; default",
        ["[HostVM]\r\nHost=\"127.0.0.1\"\r\nPort=\"36001\""] = "[HostVM]\r\nHost=\"127.0.0.1\"\r\nPort=\"22551\"",
        ["[HostVM]\r\nHost=\r\nPort=' 36001'"] = "[HostVM]\r\nHost=\r\nPort=' 22551'",
        ["[HostVM]\r\nHost=''\r\nPort=+036001"] = "[HostVM]\r\nHost=''\r\nPort=+022551",
    }) do
        local written = post(ini(before .. tail))
        assert(written == ini(after .. tail), tostring(written))
        count = count + 1
    end
    for _, kept in ipairs({
        "[HostVM]\r\nHost=127.0.0.1\r\nPort=22551", "[HostVM]\r\nHost=127.0.0.1\r\nPort=36002",
        "[HostVM]\r\nHost=127.0.0.1\r\nPort=360011", "[HostVM]\r\nHost=10.0.0.5\r\nPort=36001",
        "[HostVM]\r\n#Port=36001", "[HostVM]\r\nPort=22501\r\nPort=36001",
        "[HostVM]\r\nPort=22551\r\n[HostVM]\r\nPort=36001", "[HostVM]\r\nPort=", "",
        "[HostVM]\r\nHost=127.0.0.1\r\n[Other\r\nPort=36001", "[HostVM]\r\nPort=\"36001", "[HostVM]\r\n;Port=36001",
        "[HostVM]\r\nHost=\"10.0.0.5\"\r\nPort=36001", "[HostVM]\r\nPort=-36001", "[HostVM]\r\nPort=136001",
    }) do
        assert(post(ini(kept .. tail)) == nil, kept)
        count = count + 1
    end
    -- Nothing is changed where TaijiHost5 does not come up, and what cannot be done is logged.
    local old = ini("[HostVM]\r\nPort=36001" .. tail)
    for _, case in ipairs({{"no host"}, {"denied", "WARNING: cannot update [HostVM] Port"}, {2}, {32, "WARNING: cannot read " .. path .. ", error 32"},
                           {nil, "is UTF-16", "\255\254" .. old:gsub(".", "%0\0")}}) do
        local written, log = post(case[3] or old, case[1])
        assert(written == nil and (log:find(case[2] or "", 1, true)), log)
        assert(case[2] or not log:find("TaiJiMPC.ini", 1, true), log)
        count = count + 1
    end
end

-- The third-party directories are never secured (but for a new TaiJiDataSvc\data); earlier
-- installers' hardening of them is undone.
do
    local env, state = loadScript(INSTALL_SCRIPT, {files = {"C:\\TaijiControl"}})
    local restored = {}
    env.installx.FilePathSecure = function(path)
        assert(path == "C:\\TaijiControl\\TaiJiDataSvc\\data" or not (path == "C:\\TaijiControl"
            or path:find("TaiJiData", 1, true) or path:find("TaiJiPYSim", 1, true)), path)
        return true
    end
    env.installx.FilePathRestoreInheritance = function(path, subdirs)
        table.insert(restored, path:match("[^\\]+$") .. "[" .. table.concat(subdirs or {}, ";") .. "]")
        return 0, path, 5  -- a failure is logged, not fatal
    end
    env.StartSetup()
    assert(#state.unzipCalls == 1)
    assert(table.concat(restored, ",") ==
        "TaiJiDataSvc[],TaiJiDataClient[log;log\\datacollector;log\\dataviewer],TaiJiPYSim[]")
    count = count + 1
end

-- A first install creates the root unhardened before any FilePathSecure (which would create it
-- hardened), and still includes the data service whose directory it prepares.
do
    local env, state = loadScript(INSTALL_SCRIPT, {})
    local calls, present = {}, env.installx.FilePathExists
    local made = {}
    env.installx.FilePathExists = function(path) return made[path] or present(path) end
    env.installx.FilePathCreateInheriting = function(path) table.insert(calls, "create " .. path) made[path] = true return true end
    env.installx.FilePathSecure = function(path, users)
        table.insert(calls, "secure " .. path .. (users and "" or " private")) made[path] = true return true
    end
    env.installx.FilePathAllowUsersModify = function(path, directory)
        assert(directory == true) table.insert(calls, "open " .. path) return true
    end
    env.StartSetup()
    local root = "C:\\TaijiControl"
    local expected = {"create " .. root}
    for _, name in ipairs({"Common", "WinPy313", "Tools", "TaiJiMPC5",
                           "TaiJiMPC5_Projects", "TaijiHost5"}) do
        table.insert(expected, "secure " .. root .. "\\" .. name)
    end
    for _, call in ipairs({"secure " .. root .. "\\TaijiHost5\\keelhost.d private",
                           "create " .. root .. "\\TaiJiDataClient", "create " .. root .. "\\TaiJiPYSim", "create " .. root .. "\\TaiJiDataSvc",
                           "secure " .. root .. "\\TaiJiDataSvc\\data private",
                           "open " .. root .. "\\TaiJiMPC_Projects",
                           "open " .. root .. "\\TaiJiOPCSim"}) do table.insert(expected, call) end
    assert(table.concat(calls, "\n") == table.concat(expected, "\n"), table.concat(calls, "\n"))
    assert(#state.unzipCalls == 1)
    for _, prefix in ipairs(state.unzipCalls[1].skip or {}) do assert(prefix ~= "TaiJiDataSvc") end
    count = count + 1
end

-- TaiJiOPCSim: never secured on fresh or hardened-root upgrade; restores old hardening and grants
-- Users modify both before extraction (allowing ordinary-user pre-created directories) and after
-- extraction (covering freshly unpacked .ojp files). A junction (4395) or file (267) at
-- TaiJiOPCSim stops StartSetup before killing processes or extracting.
do
    local root = "C:\\TaijiControl"
    local opcsim = root .. "\\TaiJiOPCSim"
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {root, opcsim, opcsim .. "\\ojp\\Distillation.ojp",
                 root .. "\\WinPy313", root .. "\\WinPy313\\python\\python313.dll"},
    })
    local calls = {}
    env.installx.FilePathIsHardened = function(path) return path == root end
    env.installx.FilePathSecure = function(path)
        assert(path ~= opcsim, "TaiJiOPCSim must never be secured")
        table.insert(calls, "secure " .. path)
        return true
    end
    env.installx.FilePathCreateInheriting = function(path)
        assert(path ~= opcsim, "TaiJiOPCSim must not be owner-refused by FilePathCreateInheriting")
        return true
    end
    env.installx.FilePathRestoreInheritance = function(path)
        table.insert(calls, "restore " .. path)
        return 1, nil, 0
    end
    env.installx.FilePathAllowUsersModify = function(path, directory)
        table.insert(calls, (directory and "open " or "open file ") .. path)
        return true
    end
    env.StartSetup()
    assert(#state.unzipCalls == 1)
    local preRestore, preOpen
    for i, c in ipairs(calls) do
        if c == "restore " .. opcsim then preRestore = preRestore or i end
        if c == "open " .. opcsim then preOpen = preOpen or i end
    end
    assert(preRestore and preOpen and preRestore < preOpen, table.concat(calls, ","))
    local beforePost = #calls
    env.PostSetup()
    local postRestore, postOpen = false, false
    for i = beforePost + 1, #calls do
        if calls[i] == "restore " .. opcsim then postRestore = true end
        if calls[i] == "open " .. opcsim then postOpen = true end
    end
    assert(postRestore and postOpen, "PostSetup must re-open TaiJiOPCSim after extraction")
    count = count + 1
end

for _, errCode in ipairs({4395, 267, 5, 32}) do
    local root = "C:\\TaijiControl"
    local opcsim = root .. "\\TaiJiOPCSim"
    local env, state = loadScript(INSTALL_SCRIPT, {files = {root, opcsim}, args = {s = true}})
    local killed, sawStrict = false, false
    env.installx.FilePathAllowUsersModify = function(path, isDir, rejectNested)
        if path == opcsim then
            assert(isDir == true and rejectNested == true, "pre-extraction must reject nested links")
            sawStrict = true
            return false, path, errCode
        end
        return true
    end
    env.installx.ProcessStopAtPath = function() killed = true return true end
    assert(env.StartSetup() == false and #state.unzipCalls == 0 and not killed and sawStrict)
    assert(state.errorHint:find("TaiJiOPCSim", 1, true) and state.errorHint:find(tostring(errCode), 1, true), state.errorHint)
    assert(state.setupFailed and state.setupFailed:find("TaiJiOPCSim", 1, true), "silent /s must call SetupFailed: " .. tostring(state.setupFailed))
    count = count + 1
end

-- Projects below an unhardened root with something of a user: TaijiHost5's are secured on every
-- run, which refuses them, for SYSTEM loads them;
-- TaiJiMPC_Projects, the clients' default directory, is opened to them and never stops the setup.
for name, stops in pairs({TaiJiMPC5_Projects = true, TaiJiMPC_Projects = false}) do
    local root = "C:\\TaijiControl"
    local env, state = loadScript(INSTALL_SCRIPT, {files = {root, root .. "\\" .. name}})
    env.installx.FilePathCreateInheriting = function(path) assert(path ~= root .. "\\" .. name) return true end
    env.installx.FilePathSecure = function(path)
        if path ~= root .. "\\" .. name then return true end
        assert(stops, path)
        return false, path .. "\\a.py", 1307
    end
    local restoredIt, opened = false, false
    env.installx.FilePathRestoreInheritance = function(path) restoredIt = restoredIt or path == root .. "\\" .. name return 0, nil, 0 end
    env.installx.FilePathAllowUsersModify = function(path)
        if path ~= root .. "\\TaiJiMPC_Projects" then return true end
        assert(stops or restoredIt) opened = true
        return false, path, 4390
    end
    env.StartSetup()
    assert(#state.unzipCalls == (stops and 0 or 1) and opened == not stops, name)
    count = count + 1
end

local ROOT = "C:\\TaijiControl"
local function skips(state, name)
    for _, prefix in ipairs(state.unzipCalls[1].skip or {}) do
        if prefix == name then return true end
    end
    return false
end

-- An upgrade of a root an earlier version hardened: our directories first, then the root.
do
    local env, state = loadScript(INSTALL_SCRIPT, {files = {ROOT, ROOT .. "\\WinPy313", ROOT .. "\\TaiJiDataSvc", ROOT .. "\\TaiJiDataSvc\\data"}})
    local calls = {}
    env.installx.FilePathIsHardened = function(path) return path == ROOT end
    env.installx.FilePathSecure = function(path) table.insert(calls, "secure " .. path) return true end
    env.installx.FilePathRestoreInheritance = function(path) table.insert(calls, "restore " .. path) return 1, nil, 0 end
    env.StartSetup()
    local at = {}
    for i, call in ipairs(calls) do at[call] = at[call] or i end
    local opened = assert(at["restore " .. ROOT])
    assert(at["secure " .. ROOT .. "\\WinPy313"] < opened and at["secure " .. ROOT .. "\\TaiJiDataSvc\\data"] < opened)
    assert(opened < at["restore " .. ROOT .. "\\TaiJiDataSvc"] and #state.unzipCalls == 1)
    assert(skips(state, "TaiJiDataSvc"), "installed data service kept")
    count = count + 1
end

-- The empty TaiJiDataSvc of a failed run is installed by the next one.
do
    local env, state = loadScript(INSTALL_SCRIPT, {files = {ROOT, ROOT .. "\\TaiJiDataSvc"}})
    env.installx.FilePathListDirs = function(path) return path:match("[^\\]+$") == "TaiJiDataSvc" and {"data"} or {} end
    env.StartSetup()
    assert(#state.unzipCalls == 1 and not skips(state, "TaiJiDataSvc"))
    count = count + 1
end

-- A directory this run fills that is a link or another user's stops it before anything is stopped.
for _, name in ipairs({"WinPy313", "TaiJiDataClient", "TaiJiPYSim"}) do
    local env, state = loadScript(INSTALL_SCRIPT, {files = {ROOT, ROOT .. "\\" .. name}})
    local killed = false
    env.installx.FilePathCreateInheriting = function(path)
        if path == ROOT .. "\\" .. name then return false, path, 1307 end
        return true
    end
    env.installx.ProcessKill = function() killed = true return true end
    assert(env.StartSetup() == false and #state.unzipCalls == 0 and not killed)
    assert(state.errorHint:find(name, 1, true) and state.errorHint:find("1307", 1, true), state.errorHint)
    count = count + 1
end

-- MPC6's host runs, but Common is missing: the directory just created does not count as present.
do
    local host = ROOT .. "\\TaijiHost6\\TaijiHost.exe"
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {ROOT, host, ROOT .. "\\WinPy313", ROOT .. "\\WinPy313\\python\\python313.dll"},
        registry = {["SYSTEM\\CurrentControlSet\\Services\\TaijiHost6"] = {ImagePath = '"' .. host .. '" daemon TaijiHost6'}},
        services = {TaijiHost6 = "running"},
    })
    local made, present = {}, env.installx.FilePathExists
    env.installx.FilePathExists = function(path) return made[path] or present(path) end
    env.installx.FilePathSecure = function(path) made[path] = true return true end
    env.StartSetup()
    assert(#state.unzipCalls == 1 and skips(state, "WinPy313") and not skips(state, "Common\\hasp"))
    count = count + 1
end

-- The uninstaller removes the collector without touching the permissions of its directory.
do
    local env = loadScript(UNINSTALL_SCRIPT, {files = {ROOT, ROOT .. "\\TaiJiDataClient"}, services = {TaiJiDataCollector = "running"}})
    local removed = false
    env.RunDataCollectorBatch = function(_, remove) removed = remove return true end
    env.installx.FilePathSecure = function(path) error("secured " .. path) end
    env.OnInitialize()
    assert(env.PreSetup() ~= false and removed == true)
    count = count + 1
end

for _, prior in ipairs({"running", "stopped"}) do
    local exe = "C:\\TaijiControl\\TaijiHost5\\TaijiHost.exe"
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {exe},
        registry = {["SYSTEM\\CurrentControlSet\\Services\\TaijiHost5"] = {
            ImagePath = '"' .. exe .. '" daemon TaijiHost5'}},
        services = {TaijiHost5 = prior},
    })
    env.installx.FilePathSecure = function(path)
        assert(not path:find("\\hostvm.d", 1, true), "must not create empty legacy directory")
        return true
    end
    local run = env.installx.ProcessExecute
    env.installx.ProcessExecute = function(cmd, ...)
        if cmd == "net.exe start TaijiHost5" then
            assert(prior == "running")
            state.services.taijihost5 = "running"
        end
        return run(cmd, ...)
    end
    env.StartSetup()
    assert(#state.unzipCalls == 1 and state.services.taijihost5 == "stopped")
    env.OnInstallAborted()
    assert(state.services.taijihost5 == prior)
    count = count + 1
end

for _, prior in ipairs({"running", "stopped"}) do
    local root = "C:\\TaijiControl\\HostVM5"
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {root, root .. "\\KeelHost.exe", root .. "\\site.xml", root .. "\\hostvm.d"},
        dirFiles = {[root] = {"site.xml"}},
        registry = {["SYSTEM\\CurrentControlSet\\Services\\HostVM5"] = {
            ImagePath = '"' .. root .. '\\KeelHost.exe" daemon HostVM5'}},
        services = {HostVM5 = prior},
    })
    local private = {}
    env.installx.FilePathSecure = function(path, readable)
        if not readable then private[path] = true end
        return true
    end
    env.installx.FilePathCopy = function() return false end
    local run = env.installx.ProcessExecute
    env.installx.ProcessExecute = function(cmd, ...)
        if cmd == "net.exe start HostVM5" then
            assert(prior == "running")
            state.services.hostvm5 = "running"
        end
        return run(cmd, ...)
    end
    assert(env.StartSetup() == false and state.services.hostvm5 == prior)
    assert(private["C:\\TaijiControl\\TaijiHost5\\keelhost.d"] and private["C:\\TaijiControl\\TaijiHost5\\hostvm.d"])
    assert(#state.unzipCalls == 0)
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 1. Install: KillProcesses stops only TaiJiMPC5\TaiJiMPC.exe and owned HostVM5\KeelHost.exe
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl\\HostVM5\\KeelHost.exe",
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM5"] = {
                ImagePath = "\"C:\\TaijiControl\\HostVM5\\KeelHost.exe\" daemon HostVM5",
            },
        },
        services = {HostVM5 = "running"},
    })
    env.KillProcesses()

    assert(not listContainsLower(state.killed, "TaiJiMPC.exe"), "must not kill TaiJiMPC.exe by name")
    assert(not listContainsLower(state.killed, "HostVM.exe"), "must not kill HostVM.exe by name")
    assert(not listContainsLower(state.killed, "KeelHost.exe"), "must not kill KeelHost.exe by name")
    assert(listContainsLower(state.stoppedAtPath, "C:\\TaijiControl\\TaiJiMPC5\\TaiJiMPC.exe"),
           "must stop TaiJiMPC5\\TaiJiMPC.exe by path")
    assert(listContainsLower(state.stoppedAtPath, "C:\\TaijiControl\\HostVM5\\KeelHost.exe"),
           "must stop HostVM5\\KeelHost.exe by path")
    -- R1-06: KillProcesses only stops the owned service; it never deletes/recreates it.
    assert(#state.executed == 1)
    assert(state.executed[1].cmd == "\"C:\\TaijiControl\\HostVM5\\KeelHost.exe\" service stop HostVM5")
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 1b. Install: KillProcesses refuses to stop or remove a foreign HostVM5 service in another root
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM5"] = {
                ImagePath = "\"D:\\Other\\HostVM5\\KeelHost.exe\" daemon HostVM5",
            },
        },
        services = {HostVM5 = "running"},
    })
    assert(env.HostVM5ServiceIsOurs() == false)
    env.KillProcesses()
    assert(#state.executed == 0, "must not touch foreign HostVM5 service")
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 2. Install: Fresh install (no TaijiMPC6) extracts SOFT1, SOFT2, SOFT3 with no skipPrefixes
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT)
    env.StartSetup()
    assert(#state.unzipCalls == 1)
    local call = state.unzipCalls[1]
    assert(#call.ids == 3 and call.ids[1] == 134 and call.ids[2] == 139 and call.ids[3] == 140)
    assert(call.skip == nil, "fresh install must have nil skipPrefixes")
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 3. Install: Running TaijiMPC6 host service skips existing WinPy313 and Common (and TaiJiDataSvc)
--    Covers all three TaijiMPC6 layouts:
--      (a) new KeelHost service -> KeelHost\KeelHost.exe
--      (b) migrated legacy HostVM service -> KeelHost\KeelHost.exe
--      (c) un-migrated legacy HostVM service -> HostVM\HostVM.exe
----------------------------------------------------------------------------------------------------
for _, spec in ipairs({
    {svc = "KeelHost", img = "\"C:\\TaijiControl\\KeelHost\\KeelHost.exe\" daemon KeelHost"},
    {svc = "HostVM",   img = "\"C:\\TaijiControl\\KeelHost\\KeelHost.exe\" daemon HostVM"},
    {svc = "HostVM",   img = "\"C:\\TaijiControl\\HostVM\\HostVM.exe\" daemon HostVM"},
}) do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\WinPy313",
            "C:\\TaijiControl\\WinPy313\\python\\python313.dll",
            "C:\\TaijiControl\\Common",
            "C:\\TaijiControl\\TaiJiDataSvc",
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\" .. spec.svc] = {
                ImagePath = spec.img,
            },
        },
        services = {
            [spec.svc] = "running",
        },
    })
    assert(env.IsTaijiMPC6HostVMRunning() == true, spec.img)
    env.StartSetup()
    assert(#state.unzipCalls == 1)
    local call = state.unzipCalls[1]
    assert(#call.ids == 1 and call.ids[1] == 134, "must skip WinPy313.7z and TaiJiDataSvc.7z for " .. spec.img)
    assert(listContains(call.skip, "WinPy313"), "must skip WinPy313 entries")
    assert(listContains(call.skip, "Common\\Ident32") and not listContains(call.skip, "Common"),
           "skip loaded components, preserve runtime installer extraction")
    assert(listContains(call.skip, "TaiJiDataSvc"), "must skip TaiJiDataSvc entries")

    -- Progress for SOFT1 spans 5..90 when WinPy313.7z is skipped.
    env.OnUnzipProgress(134, 100, 100, 1000, 1000)
    assert(#state.progress == 1 and state.progress[1].pct == 90,
           "expected 90%, got " .. tostring(state.progress[1] and state.progress[1].pct))
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 3b. R2-01 + R2-02: Coexisting TaijiMPC6 skipping WinPy313 fails closed BEFORE KillProcesses or
--     locking the UI when python313.dll is missing; coexisting pyhostvm alongside python313.dll is allowed
----------------------------------------------------------------------------------------------------
do
    -- Non-silent install with running legacy HostVM + running HostVM5: must NOT stop HostVM5 or
    -- disable closebtn / hide starinstallbtn when python313.dll is missing!
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\WinPy313",
            "C:\\TaijiControl\\HostVM5\\HostVM.exe",
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM"] = {
                ImagePath = "\"C:\\TaijiControl\\HostVM\\HostVM.exe\" daemon HostVM",
            },
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM5"] = {
                ImagePath = "\"C:\\TaijiControl\\HostVM5\\HostVM.exe\" daemon HostVM5",
            },
        },
        services = {HostVM = "running", HostVM5 = "running"},
    })
    assert(env.StartSetup() == false, "R2-01: must fail closed when skipped WinPy313 lacks python313.dll")
    assert(#state.unzipCalls == 0, "R2-01: must abort before extraction")
    assert(#state.executed == 0, "R2-01: must NOT stop HostVM5 before python313.dll preflight")
    assert(#state.stoppedAtPath == 0 and #state.killed == 0, "R2-01: must NOT kill any process before preflight")
    assert(state.uiEnabled["closebtn"] ~= false, "R2-01: close button must stay enabled")
    assert(state.uiVisible["starinstallbtn"] ~= false, "R2-01: install button must not be hidden")
    assert(state.errorHint and state.errorHint:find("python313.dll", 1, true))
    count = count + 1

    -- Silent mode also calls SetupFailed and does not stop HostVM5.
    local envSilent, stateSilent = loadScript(INSTALL_SCRIPT, {
        args = {s = true},
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\WinPy313",
            "C:\\TaijiControl\\HostVM5\\HostVM.exe",
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM"] = {
                ImagePath = "\"C:\\TaijiControl\\HostVM\\HostVM.exe\" daemon HostVM",
            },
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM5"] = {
                ImagePath = "\"C:\\TaijiControl\\HostVM5\\HostVM.exe\" daemon HostVM5",
            },
        },
        services = {HostVM = "running", HostVM5 = "running"},
    })
    assert(envSilent.StartSetup() == false)
    assert(#stateSilent.executed == 0 and #stateSilent.stoppedAtPath == 0)
    assert(stateSilent.setupFailed and stateSilent.setupFailed:find("python313.dll", 1, true))
    count = count + 1

    -- R2-02: Legacy pyhostvm without pykeelhost in shared WinPy313 MUST succeed!
    local env2, state2 = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\WinPy313",
            "C:\\TaijiControl\\WinPy313\\python\\python313.dll",
            "C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm",
        },
        registry = {
            ["SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"] = {
                Installed = 1, Major = 14, Minor = 52, Bld = 37029,
            },
            ["SOFTWARE\\Aladdin Knowledge Systems\\HASP\\Driver\\Installer"] = {
                DrvPkgVersion = "10.33",
            },
            ["SYSTEM\\CurrentControlSet\\Services\\KeelHost"] = {
                ImagePath = "\"C:\\TaijiControl\\KeelHost\\KeelHost.exe\" daemon KeelHost",
            },
        },
        services = {KeelHost = "running"},
    })
    env2.StartSetup()
    assert(#state2.unzipCalls == 1, "R2-02: legacy pyhostvm without pykeelhost must proceed")
    assert(listContains(state2.unzipCalls[1].skip, "WinPy313"))
    assert(not listContains(state2.unzipCalls[1].skip, "HostVM5"))
    assert(env2.PostSetup() == false, "Missing private adapter must block HostVM5 startup")
    assert(state2.errorHint:find("start_tjmpc5.py", 1, true))
    local host = "C:\\TaijiControl\\TaijiHost5\\"
    for _, name in ipairs({"TaijiHost.exe", "start_tjmpc5.py", "mpc5_python\\tj010_0432_start.py",
        "mpc5_python\\tj010.ptl", "mpc5_python\\tj010_0432\\__init__.py"}) do
        state2.files[norm(host .. name)] = true
    end
    assert(env2.PostSetup() == false)
    assert(state2.errorHint:find("Controller007", 1, true))
    state2.files[norm(host .. "mpc5_python\\tj010_0432\\tj007pyInterface\\Controller007.cp313-win_amd64.pyd")] = true
    assert(env2.PostSetup() ~= false, "MPC5 private adapter must work without shared pykeelhost")
    assert(state2.files[norm("C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm")])
    assert(not state2.registry[norm("Software\\TaijiControl\\PythonEnv")])
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 4. Install: Running KeelHost with unquoted ImagePath, WinPy313 exists but Common missing
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\WinPy313",
            "C:\\TaijiControl\\WinPy313\\python\\python313.dll",
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\KeelHost"] = {
                ImagePath = "C:\\TaijiControl\\KeelHost\\KeelHost.exe daemon KeelHost",
            },
        },
        services = {
            KeelHost = "start_pending",
        },
    })
    env.StartSetup()
    local call = state.unzipCalls[1]
    assert(#call.ids == 2 and call.ids[1] == 134 and call.ids[2] == 140)
    assert(listContains(call.skip, "WinPy313"))
    assert(not listContains(call.skip, "Common"), "missing Common must still be extracted")
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 5. Install: Stopped KeelHost / HostVM does NOT skip WinPy313 or Common
----------------------------------------------------------------------------------------------------
for _, spec in ipairs({
    {svc = "KeelHost", img = "\"C:\\TaijiControl\\KeelHost\\KeelHost.exe\""},
    {svc = "HostVM",   img = "\"C:\\TaijiControl\\HostVM\\HostVM.exe\""},
}) do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\WinPy313",
            "C:\\TaijiControl\\Common",
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\" .. spec.svc] = {
                ImagePath = spec.img,
            },
        },
        services = {
            [spec.svc] = "stopped",
        },
    })
    assert(env.IsTaijiMPC6HostVMRunning() == false)
    env.StartSetup()
    local call = state.unzipCalls[1]
    assert(#call.ids == 3 and call.ids[1] == 134 and call.ids[2] == 139 and call.ids[3] == 140)
    assert(call.skip == nil)
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 6. Install: Running KeelHost/HostVM in another root (or HostVM5) does NOT skip WinPy313/Common
----------------------------------------------------------------------------------------------------
for _, spec in ipairs({
    {svc = "KeelHost", img = "\"D:\\Other\\KeelHost\\KeelHost.exe\" daemon KeelHost"},
    {svc = "HostVM",   img = "\"D:\\Other\\HostVM\\HostVM.exe\" daemon HostVM"},
    {svc = "HostVM",   img = "\"C:\\TaijiControl\\HostVM5\\KeelHost.exe\" daemon HostVM"},
}) do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\WinPy313",
            "C:\\TaijiControl\\Common",
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\" .. spec.svc] = {
                ImagePath = spec.img,
            },
        },
        services = {
            [spec.svc] = "running",
        },
    })
    assert(env.IsTaijiMPC6HostVMRunning() == false, spec.img)
    env.StartSetup()
    local call = state.unzipCalls[1]
    assert(listContains(call.ids, 139), spec.img)
    assert(call.skip == nil, spec.img)
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 7. Install: Running TaiJiDataCollector and TaiJiOPCSim services skip their shared dirs
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\WinPy313",
            "C:\\TaijiControl\\WinPy313\\python\\python313.dll",
            "C:\\TaijiControl\\TaiJiDataClient",
            "C:\\TaijiControl\\TaiJiPYSim",
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\TaiJiDataCollector"] = {
                ImagePath = "\"C:\\TaijiControl\\TaiJiDataClient\\bin\\nssm.exe\"",
            },
            ["SYSTEM\\CurrentControlSet\\Services\\TaiJiOPCSim"] = {
                ImagePath = "\"C:\\TaijiControl\\TaiJiPYSim\\opcserver_win_i386\\taiji-opcsim-server.exe\"",
            },
        },
        services = {
            TaiJiDataCollector = "running",
            TaiJiOPCSim = "running",
        },
    })
    env.StartSetup()
    local call = state.unzipCalls[1]
    assert(not listContains(call.ids, 139), "WinPy313.7z skipped when DataCollector holds python3.dll")
    assert(listContains(call.skip, "WinPy313"))
    assert(listContains(call.skip, "TaiJiDataClient"))
    assert(listContains(call.skip, "TaiJiPYSim"))
    count = count + 1
end

-- The config.ini of TaiJiDataClient is opened to the users after the extraction, not before: on an
-- upgrade, which keeps the file, and with the collector running, whose directory is not extracted.
for _, collector in ipairs({"stopped", "running"}) do
    local client = "C:\\TaijiControl\\TaiJiDataClient"
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {"C:\\TaijiControl", "C:\\TaijiControl\\WinPy313", "C:\\TaijiControl\\WinPy313\\python\\python313.dll",
                 client, client .. "\\config.ini"},
        registry = {["SYSTEM\\CurrentControlSet\\Services\\TaiJiDataCollector"] = {ImagePath = "\"" .. client .. "\\bin\\nssm.exe\""}},
        services = {TaiJiDataCollector = collector},
    })
    local function opened()
        local n = 0
        for _, item in ipairs(state.allowed or {}) do if item == client .. "\\config.ini file" then n = n + 1 end end
        return n
    end
    env.StartSetup()
    assert(#state.unzipCalls == 1 and opened() == 0, "not before the extraction")
    assert(listContains(state.unzipCalls[1].skip, client:match("[^\\]+$") .. (collector == "running" and "" or "\\config.ini")))
    env.PostSetup()
    assert(opened() == 1, collector .. ": opened after the extraction")
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 8. Install: PostSetup does NOT run install_python_env.bat, writes WinPy313 PythonEnv,
--    skips install_taijiopcsim.bat if TaiJiOPCSim service already exists, and installs & starts
--    TaijiHost5 via TaijiHost5\TaijiHost.exe
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl\\TaijiHost5\\TaijiHost.exe",
            "C:\\TaijiControl\\TaijiHost5\\keelhost.xml",
            "C:\\TaijiControl\\TaijiHost5\\keelhost.default.xml",
        },
        registry = {
            ["SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"] = {
                Installed = 1, Major = 14, Minor = 52, Bld = 37029,
            },
            ["SOFTWARE\\Aladdin Knowledge Systems\\HASP\\Driver\\Installer"] = {
                DrvPkgVersion = "10.33",
            },
        },
        services = {
            TaiJiOPCSim = "running",
        },
    })
    assert(env.PostSetup() ~= false)
    for _, b in ipairs(state.batches) do
        assert(not b.path:lower():find("install_python_env.bat", 1, true),
               "must not run obsolete install_python_env.bat: " .. b.path)
        assert(not b.path:lower():find("install_taijiopcsim.bat", 1, true),
               "must skip install_taijiopcsim.bat when TaiJiOPCSim service exists")
    end
    local py64 = state.registry["software\\taijicontrol\\pythonenv"]
    local py32 = state.registry["software\\wow6432node\\taijicontrol\\pythonenv"]
    assert(py64 and py64.installpath == "C:\\TaijiControl\\WinPy313\\python" and py64.pythonpath == "C:\\TaijiControl\\WinPy313\\python" and py64.version == "3.13")
    assert(py32 and py32.installpath == "C:\\TaijiControl\\WinPy313\\python" and py32.pythonpath == "C:\\TaijiControl\\WinPy313\\python" and py32.version == "3.13")

    local installed5, started5 = false, false
    for _, e in ipairs(state.executed) do
        if e.cmd == "\"C:\\TaijiControl\\TaijiHost5\\TaijiHost.exe\" service install TaijiHost5" then installed5 = true end
        if e.cmd == "\"C:\\TaijiControl\\TaijiHost5\\TaijiHost.exe\" service start TaijiHost5" then started5 = true end
        assert(not e.cmd:find("\\HostVM\\", 1, true), "must not touch TaijiMPC6 HostVM: " .. e.cmd)
        assert(not e.cmd:find("\\KeelHost\\", 1, true), "must not touch TaijiMPC6 KeelHost: " .. e.cmd)
    end
    assert(installed5 and started5, "must install and start TaijiHost5 using TaijiHost.exe")
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 8b. Install: Legacy HostVM5 upgrade (R1-05, R1-06, R1-07, R1-08):
--     - Stops old HostVM5 without deleting the service (in-place sc.exe config in PostSetup)
--     - Refreshes HostVM5\keelhost.xml from Win32.7z (product config, never permanently skipped)
--     - Migrates HostVM5\hostvm.d\*.xml -> keelhost.d\, backs up hostvm.xml & hostvm.d to safe
--       non-refusal names (legacy-backup-hostvm.xml / legacy-backup-hostvm.d)
--     - Cleans ALL legacy package residue: app-local VC CRT DLLs, modules\py\zcepy.dll, non-py
--       modules under modules\ (e.g. TaijiMPC), xds_client.dll, openblas_xoptcon.dll,
--       install_python_env.bat, HostVM.exe, hostctrl.exe, hostvm.default.xml, and WinPy313 pyhostvm
--     - Reconfigures HostVM5 in place via sc.exe config + read-back verification and starts it
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\HostVM5",
            "C:\\TaijiControl\\HostVM5\\HostVM.exe",
            "C:\\TaijiControl\\HostVM5\\hostctrl.exe",
            "C:\\TaijiControl\\HostVM5\\hostvm.xml",
            "C:\\TaijiControl\\HostVM5\\hostvm.default.xml",
            "C:\\TaijiControl\\HostVM5\\hostvm.d",
            "C:\\TaijiControl\\HostVM5\\hostvm.d\\100-site.xml",
            "C:\\TaijiControl\\HostVM5\\msvcp140.dll",
            "C:\\TaijiControl\\HostVM5\\vcruntime140.dll",
            "C:\\TaijiControl\\HostVM5\\vcruntime140_1.dll",
            "C:\\TaijiControl\\HostVM5\\concrt140.dll",
            "C:\\TaijiControl\\HostVM5\\vcomp140.dll",
            "C:\\TaijiControl\\HostVM5\\xds_client.dll",
            "C:\\TaijiControl\\HostVM5\\openblas_xoptcon.dll",
            "C:\\TaijiControl\\HostVM5\\install_python_env.bat",
            "C:\\TaijiControl\\HostVM5\\zcepy.dll",
            "C:\\TaijiControl\\HostVM5\\modules",
            "C:\\TaijiControl\\HostVM5\\modules\\py",
            "C:\\TaijiControl\\HostVM5\\modules\\py\\zcepy.dll",
            "C:\\TaijiControl\\HostVM5\\modules\\TaijiMPC",
            "C:\\TaijiControl\\HostVM5\\modules\\TaijiMPC\\kh_taijimpc.dll",
            "C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm",
            "C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm-1.2.3.dist-info",
            "C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm.pth",
        },
        dirFiles = {
            ["C:\\TaijiControl\\TaijiHost5\\hostvm.d"] = {"100-site.xml"},
            ["C:\\TaijiControl\\HostVM5"] = {
                "hostvm.xml", "msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll",
                "concrt140.dll", "vcomp140.dll", "KeelHost.exe", "zcepy.dll",
            },
            ["C:\\TaijiControl\\HostVM5\\hostvm.d"] = {"100-site.xml"},
            ["C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages"] = {"pyhostvm.pth"},
        },
        dirSubdirs = {
            ["C:\\TaijiControl\\HostVM5"] = {"hostvm.d", "modules"},
            ["C:\\TaijiControl\\TaijiHost5\\modules"] = {"py", "TaijiMPC"},
            ["C:\\TaijiControl\\HostVM5\\modules"] = {"py", "TaijiMPC"},
            ["C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages"] = {"pyhostvm", "pyhostvm-1.2.3.dist-info", "pykeelhost"},
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM5"] = {
                ImagePath = "\"C:\\TaijiControl\\HostVM5\\HostVM.exe\" daemon HostVM5",
            },
            ["SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"] = {
                Installed = 1, Major = 14, Minor = 52, Bld = 37029,
            },
            ["SOFTWARE\\Aladdin Knowledge Systems\\HASP\\Driver\\Installer"] = {
                DrvPkgVersion = "10.33",
            },
        },
        services = {
            HostVM5 = "running",
        },
    })
    env.StartSetup()
    -- R1-06: KillProcesses stopped old HostVM5 via HostVM5\HostVM.exe without deleting the service.
    assert(listContainsLower(state.stoppedAtPath, "C:\\TaijiControl\\HostVM5\\HostVM.exe"))
    local stoppedOld, removedOld = false, false
    for _, e in ipairs(state.executed) do
        if e.cmd == "\"C:\\TaijiControl\\HostVM5\\HostVM.exe\" service stop HostVM5" then stoppedOld = true end
        if e.cmd == "\"C:\\TaijiControl\\HostVM5\\HostVM.exe\" service remove HostVM5" then removedOld = true end
    end
    assert(stoppedOld and not removedOld, "must stop (not remove) old HostVM5 service via HostVM5\\HostVM.exe")
    -- R1-08: Win32.7z refreshes HostVM5\keelhost.xml (never permanently skipped).
    assert(state.unzipCalls[1].skip == nil or not listContains(state.unzipCalls[1].skip, "HostVM5\\keelhost.xml"),
           "must NOT skip product HostVM5\\keelhost.xml during Win32.7z extraction")

    -- Simulate extraction of new TaijiHost5\TaijiHost.exe, keelhost.xml, and keelhost.default.xml
    state.files[norm("C:\\TaijiControl\\TaijiHost5\\TaijiHost.exe")] = true
    state.files[norm("C:\\TaijiControl\\TaijiHost5\\keelhost.xml")] = true
    state.files[norm("C:\\TaijiControl\\TaijiHost5\\keelhost.default.xml")] = true
    state.executed = {}
    assert(env.PostSetup() ~= false)

    -- R1-07: hostvm.d\100-site.xml migrated; hostvm.xml and hostvm.d moved to safe backup names.
    assert(listContains(state.copied, "C:\\TaijiControl\\TaijiHost5\\hostvm.d\\100-site.xml -> C:\\TaijiControl\\TaijiHost5\\keelhost.d\\100-site.xml"),
           "must migrate TaijiHost5\\hostvm.d\\100-site.xml")
    assert(state.files[norm("C:\\TaijiControl\\TaijiHost5\\keelhost.xml")] == true)
    assert(state.files[norm("C:\\TaijiControl\\TaijiHost5\\keelhost.d\\100-site.xml")] == true)
    assert(state.files[norm("C:\\TaijiControl\\TaijiHost5\\legacy-backup-hostvm.xml")] == true,
           "must back up TaijiHost5\\hostvm.xml to safe name")
    assert(state.files[norm("C:\\TaijiControl\\TaijiHost5\\legacy-backup-hostvm.d")] == true,
           "must back up TaijiHost5\\hostvm.d to safe name")
    -- R1-05: Every legacy TaijiHost5 file/dir, app-local VC CRT, stale zcepy, extra module, and pyhostvm removed.
    for _, legacy in ipairs({
        "HostVM.exe", "hostctrl.exe", "hostvm.xml", "hostvm.default.xml", "hostvm.d",
        "msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll", "concrt140.dll", "vcomp140.dll",
        "xds_client.dll", "openblas_xoptcon.dll", "install_python_env.bat",
        "modules\\py\\zcepy.dll", "modules\\TaijiMPC",
    }) do
        assert(not state.files[norm("C:\\TaijiControl\\TaijiHost5\\" .. legacy)],
               "R1-05: must remove legacy TaijiHost5\\" .. legacy)
    end
    assert(state.files[norm("C:\\TaijiControl\\TaijiHost5\\modules\\py")] == true, "must keep modules\\py")
    assert(not state.files[norm("C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm")],
           "R2-02: must remove legacy WinPy313 pyhostvm when no legacy consumer remains")
    assert(not state.files[norm("C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm-1.2.3.dist-info")],
           "R2-02: must remove legacy pyhostvm dist-info metadata together with pyhostvm")
    assert(not state.files[norm("C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm.pth")],
           "R2-02: must remove legacy pyhostvm.pth together with pyhostvm")

    assert(state.registry["system\\currentcontrolset\\services\\hostvm5"] == nil)
    assert(state.registry["system\\currentcontrolset\\services\\taijihost5"].imagepath
           == '"C:\\TaijiControl\\TaijiHost5\\TaijiHost.exe" daemon TaijiHost5')
    assert(state.services.taijihost5 == "running")
    assert(state.files[norm("C:\\TaijiControl\\HostVM5\\hostvm.xml")], "rollback copy retained")
    count = count + 1
end

-- 8c. Install: Failure moving legacy TaijiHost5\hostvm.xml to backup aborts PostSetup before registry
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl\\TaijiHost5\\TaijiHost.exe",
            "C:\\TaijiControl\\TaijiHost5\\keelhost.xml",
            "C:\\TaijiControl\\TaijiHost5\\hostvm.xml",
        },
        failMove = {
            "C:\\TaijiControl\\TaijiHost5\\hostvm.xml",
        },
        registry = {
            ["SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"] = {
                Installed = 1, Major = 14, Minor = 52, Bld = 37029,
            },
        },
    })
    assert(env.PostSetup() == false, "PostSetup must fail if legacy TaijiHost5\\hostvm.xml cannot be moved to backup")
    assert(state.errorHint and state.errorHint:find("hostvm.xml", 1, true))
    assert(state.registry["software\\taijicontrol\\taijimpc5"] == nil, "registry untouched on failure")
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 8d. Install: R1-08 — Subsequent upgrade of migrated TaijiHost5 refreshes product TaijiHost5\keelhost.xml
--     (aligned with origin/main and TaijiMPC5#95) and keeps TaijiHost5 service in place
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\TaijiHost5\\TaijiHost.exe",
            "C:\\TaijiControl\\TaijiHost5\\keelhost.xml",
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\TaijiHost5"] = {
                ImagePath = "\"C:\\TaijiControl\\TaijiHost5\\TaijiHost.exe\" daemon TaijiHost5",
            },
            ["SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"] = {
                Installed = 1, Major = 14, Minor = 52, Bld = 37029,
            },
            ["SOFTWARE\\Aladdin Knowledge Systems\\HASP\\Driver\\Installer"] = {
                DrvPkgVersion = "10.33",
            },
        },
    })
    env.StartSetup()
    assert(state.unzipCalls[1].skip == nil or not listContains(state.unzipCalls[1].skip, "TaijiHost5\\keelhost.xml"),
           "R1-08: must allow Win32.7z to refresh product TaijiHost5\\keelhost.xml on upgrade")
    assert(env.PostSetup() ~= false)
    assert(#state.copied == 0)
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 8e. Install: R1-06 — Failed sc.exe config read-back aborts PostSetup without starting TaijiHost5
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl\\TaijiHost5\\TaijiHost.exe",
            "C:\\TaijiControl\\TaijiHost5\\keelhost.xml",
        },
        failServiceConfig = true,
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\TaijiHost5"] = {
                ImagePath = "\"C:\\TaijiControl\\TaijiHost5\\HostVM.exe\" daemon TaijiHost5",
            },
            ["SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"] = {
                Installed = 1, Major = 14, Minor = 52, Bld = 37029,
            },
            ["SOFTWARE\\Aladdin Knowledge Systems\\HASP\\Driver\\Installer"] = {
                DrvPkgVersion = "10.33",
            },
        },
    })
    assert(env.PostSetup() == false, "R1-06: must fail PostSetup when TaijiHost5 ImagePath read-back mismatches")
    assert(state.errorHint and state.errorHint:find("TaijiHost5", 1, true))
    for _, e in ipairs(state.executed) do
        assert(not e.cmd:find("service start TaijiHost5", 1, true), "must not start service after failed reconfigure")
    end
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 8f. Install: R2-02 — MPC5 upgrading WinPy313 while an un-upgraded TaijiMPC6 HostVM exists MUST
--     preserve pyhostvm & its dist-info in shared WinPy313 so legacy TaijiMPC6 does not break
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\HostVM\\HostVM.exe",
            "C:\\TaijiControl\\TaijiHost5\\TaijiHost.exe",
            "C:\\TaijiControl\\TaijiHost5\\keelhost.xml",
            "C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm",
            "C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm-1.2.3.dist-info",
        },
        dirSubdirs = {
            ["C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages"] = {"pyhostvm", "pyhostvm-1.2.3.dist-info", "pykeelhost"},
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM"] = {
                ImagePath = "\"C:\\TaijiControl\\HostVM\\HostVM.exe\" daemon HostVM",
            },
            ["SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"] = {
                Installed = 1, Major = 14, Minor = 52, Bld = 37029,
            },
            ["SOFTWARE\\Aladdin Knowledge Systems\\HASP\\Driver\\Installer"] = {
                DrvPkgVersion = "10.33",
            },
        },
        services = {HostVM = "stopped"},
    })
    env.StartSetup()
    assert(env.PostSetup() ~= false)
    assert(state.files[norm("C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm")] == true,
           "R2-02: must preserve pyhostvm when un-upgraded TaijiMPC6 HostVM exists")
    assert(state.files[norm("C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm-1.2.3.dist-info")] == true,
           "R2-02: must preserve pyhostvm dist-info when un-upgraded TaijiMPC6 HostVM exists")
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 8g. Install: R3-01 — Official start_tjmpc6.py / start_tjmpc5.py mentioning "legacy pyhostvm is no
--     longer supported" in an error string must NOT block pyhostvm cleanup, while real dynamic
--     importlib.import_module("pyhostvm") in KeelHost\ MUST preserve pyhostvm
----------------------------------------------------------------------------------------------------
do
    local officialScript = [[
import os, sys, zce
try:
    from pykeelhost import tj010_start
except ModuleNotFoundError as exc:
    raise ImportError("pykeelhost is required (legacy pyhostvm is no longer supported)") from exc
tj010_start.RegistMeta()
]]
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\KeelHost",
            "C:\\TaijiControl\\KeelHost\\TaijiHost.exe",
            "C:\\TaijiControl\\KeelHost\\start_tjmpc6.py",
            "C:\\TaijiControl\\TaijiHost5",
            "C:\\TaijiControl\\TaijiHost5\\TaijiHost.exe",
            "C:\\TaijiControl\\TaijiHost5\\keelhost.xml",
            "C:\\TaijiControl\\TaijiHost5\\start_tjmpc5.py",
            "C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm",
            "C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm-1.2.3.dist-info",
        },
        fileText = {
            ["C:\\TaijiControl\\KeelHost\\start_tjmpc6.py"] = officialScript,
            ["C:\\TaijiControl\\TaijiHost5\\start_tjmpc5.py"] = officialScript,
        },
        dirFiles = {
            ["C:\\TaijiControl\\KeelHost"] = {"start_tjmpc6.py"},
            ["C:\\TaijiControl\\TaijiHost5"] = {"start_tjmpc5.py"},
        },
        dirSubdirs = {
            ["C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages"] = {"pyhostvm", "pyhostvm-1.2.3.dist-info", "pykeelhost"},
        },
        registry = {
            ["SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"] = {
                Installed = 1, Major = 14, Minor = 52, Bld = 37029,
            },
            ["SOFTWARE\\Aladdin Knowledge Systems\\HASP\\Driver\\Installer"] = {
                DrvPkgVersion = "10.33",
            },
        },
    })
    env.StartSetup()
    assert(env.PostSetup() ~= false)
    assert(not state.files[norm("C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm")],
           "R3-01: official start_tjmpc6/5 error strings must NOT block pyhostvm cleanup")
    assert(not state.files[norm("C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm-1.2.3.dist-info")])
    count = count + 1

    local env2, state2 = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\KeelHost",
            "C:\\TaijiControl\\KeelHost\\custom_worker.py",
            "C:\\TaijiControl\\TaijiHost5\\TaijiHost.exe",
            "C:\\TaijiControl\\TaijiHost5\\keelhost.xml",
            "C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm",
        },
        fileText = {
            ["C:\\TaijiControl\\KeelHost\\custom_worker.py"] = 'import importlib\nmod = importlib.import_module("pyhostvm.tj010_start")\n',
        },
        dirFiles = {
            ["C:\\TaijiControl\\KeelHost"] = {"custom_worker.py"},
        },
        dirSubdirs = {
            ["C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages"] = {"pyhostvm", "pykeelhost"},
        },
        registry = {
            ["SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"] = {
                Installed = 1, Major = 14, Minor = 52, Bld = 37029,
            },
            ["SOFTWARE\\Aladdin Knowledge Systems\\HASP\\Driver\\Installer"] = {
                DrvPkgVersion = "10.33",
            },
        },
    })
    env2.StartSetup()
    assert(env2.PostSetup() ~= false)
    assert(state2.files[norm("C:\\TaijiControl\\WinPy313\\python\\Lib\\site-packages\\pyhostvm")] == true,
           "R3-01: dynamic importlib.import_module('pyhostvm...') in KeelHost\\ must preserve pyhostvm")

    -- R4-01: Direct ScriptImportsPyHostVM coverage on MPC5 side (BOM, compound statements,
    -- backslash line continuation, triple quotes inside normal strings, and official scripts).
    assert(env2.ScriptImportsPyHostVM(officialScript) == false)
    assert(env2.ScriptImportsPyHostVM("\239\187\191" .. officialScript) == false)
    assert(env2.ScriptImportsPyHostVM('# import pyhostvm\n"""from pyhostvm import x"""\n') == false)
    for _, snippet in ipairs({
        "\239\187\191from pyhostvm import tj010_start\n",
        "\239\187\191import pyhostvm\n",
        "try: from pyhostvm import x\nexcept ImportError: pass\n",
        "if True: import pyhostvm\n",
        "from \\\n    pyhostvm import x\n",
        'Q = "\'\'\'"\nfrom pyhostvm import tj010_start\n',
        'm = importlib.import_module("pyhostvm")\n',
        "m = __import__('pyhostvm.tj010_start')\n",
    }) do
        assert(env2.ScriptImportsPyHostVM(snippet) == true, "R4-01 MPC5 must detect: " .. snippet)
    end
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 9. Install: _FinishInstall leaves TaiJiMPC6 autostart intact when bootstartbtn is unchecked
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        registry = {
            ["SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run"] = {
                TaijiMPC = "C:\\TaijiControl\\TaiJiMPC6\\TaiJiMPC.exe",
            },
        },
        options = {bootstartbtn = false},
    })
    env._FinishInstall()
    assert(state.registry["software\\microsoft\\windows\\currentversion\\run"].taijimpc == "C:\\TaijiControl\\TaiJiMPC6\\TaiJiMPC.exe",
           "must keep TaiJiMPC6 autostart")

    local env2, state2 = loadScript(INSTALL_SCRIPT, {
        registry = {
            ["SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run"] = {
                TaijiMPC = "C:\\TaijiControl\\TaiJiMPC5\\TaiJiMPC.exe",
            },
        },
        options = {bootstartbtn = false},
    })
    env2._FinishInstall()
    assert(state2.registry["software\\microsoft\\windows\\currentversion\\run"].taijimpc == nil,
           "must delete TaiJiMPC5 autostart when unchecked")
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 10. UnInstall: Standalone TaijiMPC5 full cleanup + empty Programs\TaijiControl removal
--     Covers both HostVM5\KeelHost.exe (new) and HostVM5\HostVM.exe (legacy) service registration.
----------------------------------------------------------------------------------------------------
for _, hostExe in ipairs({"KeelHost.exe", "HostVM.exe"}) do
    local startMenuGroup = "C:\\ProgramData\\Microsoft\\Windows\\Start Menu\\Programs\\TaijiControl"
    local env, state = loadScript(UNINSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl\\TaiJiOPCSim\\bin\\TaiJiOPCSim.exe",
            "C:\\TaijiControl\\Common\\hasp\\haspdinst.exe",
            "C:\\TaijiControl\\WinPy313",
            "C:\\TaijiControl\\Win32",
            "C:\\TaijiControl\\TaiJiDataSvc",
            "C:\\TaijiControl\\TaiJiDataClient",
            "C:\\TaijiControl\\TaijiPYSim",
            "C:\\TaijiControl\\TaiJiOPCSim",
            "C:\\TaijiControl\\HostVM5",
            "C:\\TaijiControl\\HostVM5\\" .. hostExe,
            "C:\\TaijiControl\\Common",
            "C:\\Users\\Public\\Desktop\\TaiJiMPC5.lnk",
            startMenuGroup,
            startMenuGroup .. "\\TaiJiMPC5.lnk",
        },
        dirFiles = {
            [startMenuGroup] = {"TaiJiMPC5.lnk"},
        },
        registry = {
            ["Software\\TaijiControl"] = {InstallPath = "C:\\TaijiControl"},
            ["Software\\TaijiControl\\TaiJiMPC5"] = {Version = "5.2.41.3"},
            ["Software\\TaijiControl\\PythonEnv"] = {InstallPath = "C:\\TaijiControl\\WinPy313\\python"},
            ["Software\\WOW6432Node\\TaijiControl"] = {InstallPath = "C:\\TaijiControl"},
            ["Software\\WOW6432Node\\TaijiControl\\TaiJiMPC5"] = {Version = "5.2.41.3"},
            ["Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\TaiJiMPC5"] = {DisplayName = "Tai-Ji MPC5"},
            ["SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run"] = {TaijiMPC = "C:\\TaijiControl\\TaiJiMPC5\\TaiJiMPC.exe"},
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM5"] = {
                ImagePath = "\"C:\\TaijiControl\\HostVM5\\" .. hostExe .. "\" daemon HostVM5",
            },
            ["SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment"] = {
                Path = "C:\\Windows;C:\\TaijiControl\\WinPy313\\python;C:\\TaijiControl\\WinPy313\\python\\Scripts",
                PYTHONHOME = "C:\\TaijiControl\\WinPy313\\python",
            },
        },
    })
    env.OnInitialize()
    assert(env.HasTaijiMPC6() == false)
    assert(env.HostVM5ServiceIsOurs() == true, hostExe)
    env.PreSetup()

    assert(not listContainsLower(state.killed, "TaiJiMPC.exe"), "must not kill TaiJiMPC.exe by name")
    assert(not listContainsLower(state.killed, "TaiJiOPCSim.exe"), "must not kill TaiJiOPCSim.exe by name")
    assert(not listContainsLower(state.killed, "HostVM.exe"), "must not kill HostVM.exe by name")
    assert(not listContainsLower(state.killed, "KeelHost.exe"), "must not kill KeelHost.exe by name")
    assert(listContainsLower(state.stoppedAtPath, "C:\\TaijiControl\\TaiJiMPC5\\TaiJiMPC.exe"))
    assert(listContainsLower(state.stoppedAtPath, "C:\\TaijiControl\\TaiJiOPCSim\\bin\\TaiJiOPCSim.exe"))
    assert(listContainsLower(state.stoppedAtPath, "C:\\TaijiControl\\HostVM5\\" .. hostExe))

    local stopped5, removed5 = false, false
    for _, e in ipairs(state.executed) do
        if e.cmd == "\"C:\\TaijiControl\\HostVM5\\" .. hostExe .. "\" service stop HostVM5" then stopped5 = true end
        if e.cmd == "\"C:\\TaijiControl\\HostVM5\\" .. hostExe .. "\" service remove HostVM5" then removed5 = true end
    end
    assert(stopped5 and removed5, "must stop and remove HostVM5 via " .. hostExe)

    assert(state.registry["software\\taijicontrol"] == nil)
    assert(state.registry["software\\taijicontrol\\taijimpc5"] == nil)
    assert(state.registry["software\\wow6432node\\taijicontrol"] == nil)
    assert(state.registry["software\\microsoft\\windows\\currentversion\\uninstall\\taijimpc5"] == nil)
    assert(state.registry["software\\microsoft\\windows\\currentversion\\run"].taijimpc == nil)
    assert(state.registry["system\\currentcontrolset\\control\\session manager\\environment"].path == "C:\\Windows")
    assert(state.registry["system\\currentcontrolset\\control\\session manager\\environment"].pythonhome == nil)

    for _, dir in ipairs({"WinPy313", "Win32", "TaiJiDataSvc", "TaiJiDataClient", "TaijiPYSim", "TaiJiOPCSim", "Common"}) do
        assert(listContainsLower(state.deleted, "C:\\TaijiControl\\" .. dir), "expected delete of " .. dir)
    end
    assert(listContainsLower(state.deleted, startMenuGroup .. "\\TaiJiMPC5.lnk"))
    local rmdirRan = false
    for _, e in ipairs(state.executed) do
        if e.cmd == 'cmd.exe /c rmdir "' .. startMenuGroup .. '"' then rmdirRan = true end
    end
    assert(rmdirRan, "must remove empty Programs\\TaijiControl directory")
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 10b. UnInstall: Foreign HostVM5 service (pointing outside install root) is NOT touched
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(UNINSTALL_SCRIPT, {
        files = {"C:\\TaijiControl\\HostVM5"},
        registry = {
            ["Software\\TaijiControl"] = {InstallPath = "C:\\TaijiControl"},
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM5"] = {
                ImagePath = "\"D:\\Other\\HostVM5\\KeelHost.exe\" daemon HostVM5",
            },
        },
    })
    env.OnInitialize()
    assert(env.HostVM5ServiceIsOurs() == false)
    env.PreSetup()
    for _, e in ipairs(state.executed) do
        assert(not e.cmd:find("HostVM5", 1, true), "must not touch foreign HostVM5 service: " .. e.cmd)
    end
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 11. UnInstall: Coexisting TaijiMPC6 (client present) keeps shared dirs, HASP, registry, PATH, menu
----------------------------------------------------------------------------------------------------
do
    local startMenuGroup = "C:\\ProgramData\\Microsoft\\Windows\\Start Menu\\Programs\\TaijiControl"
    local env, state = loadScript(UNINSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl\\TaiJiMPC6\\TaiJiMPC.exe",
            "C:\\TaijiControl\\TaiJiOPCSim\\bin\\TaiJiOPCSim.exe",
            "C:\\TaijiControl\\Common\\hasp\\haspdinst.exe",
            "C:\\TaijiControl\\TaiJiDataSvc\\uninstall_TaiJiDataSvc.bat",
            "C:\\TaijiControl\\WinPy313",
            "C:\\TaijiControl\\Win32",
            "C:\\TaijiControl\\TaiJiDataSvc",
            "C:\\TaijiControl\\TaiJiDataClient",
            "C:\\TaijiControl\\TaijiPYSim",
            "C:\\TaijiControl\\TaiJiOPCSim",
            "C:\\TaijiControl\\HostVM5",
            "C:\\TaijiControl\\HostVM5\\KeelHost.exe",
            "C:\\TaijiControl\\KeelHost",
            "C:\\TaijiControl\\HostVM",
            "C:\\TaijiControl\\Common",
            "C:\\Users\\Public\\Desktop\\TaiJiMPC5.lnk",
            "C:\\Users\\Public\\Desktop\\TaiJiMPC6.lnk",
            startMenuGroup,
            startMenuGroup .. "\\TaiJiMPC5.lnk",
            startMenuGroup .. "\\TaiJiMPC6.lnk",
        },
        dirFiles = {
            [startMenuGroup] = {"TaiJiMPC5.lnk", "TaiJiMPC6.lnk"},
        },
        registry = {
            ["Software\\TaijiControl"] = {InstallPath = "C:\\TaijiControl"},
            ["Software\\TaijiControl\\TaiJiMPC5"] = {Version = "5.2.41.3"},
            ["Software\\TaijiControl\\TaiJiMPC6"] = {Version = "6.0.0.1"},
            ["Software\\TaijiControl\\TaiJiMPC6\\Components"] = {["TaijiMPC.KeelHost"] = "6.0.0.1"},
            ["Software\\TaijiControl\\PythonEnv"] = {InstallPath = "C:\\TaijiControl\\WinPy313\\python"},
            ["Software\\WOW6432Node\\TaijiControl"] = {InstallPath = "C:\\TaijiControl"},
            ["Software\\WOW6432Node\\TaijiControl\\TaiJiMPC5"] = {Version = "5.2.41.3"},
            ["Software\\WOW6432Node\\TaijiControl\\TaiJiMPC6"] = {Version = "6.0.0.1"},
            ["Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\TaiJiMPC5"] = {DisplayName = "Tai-Ji MPC5"},
            ["Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\TaiJiMPC6"] = {DisplayName = "Tai-Ji MPC6"},
            ["SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run"] = {TaijiMPC = "C:\\TaijiControl\\TaiJiMPC6\\TaiJiMPC.exe"},
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM5"] = {
                ImagePath = "\"C:\\TaijiControl\\HostVM5\\KeelHost.exe\" daemon HostVM5",
            },
            ["SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment"] = {
                Path = "C:\\Windows;C:\\TaijiControl\\WinPy313\\python",
                PYTHONHOME = "C:\\TaijiControl\\WinPy313\\python",
            },
        },
    })
    env.OnInitialize()
    assert(env.HasTaijiMPC6() == true)
    env.PreSetup()

    assert(#state.killed == 0, "must not ProcessKill anything when TaijiMPC6 coexists")
    assert(listContainsLower(state.stoppedAtPath, "C:\\TaijiControl\\TaiJiMPC5\\TaiJiMPC.exe"))
    assert(listContainsLower(state.stoppedAtPath, "C:\\TaijiControl\\HostVM5\\KeelHost.exe"))
    assert(#state.batches == 0, "must not run shared uninstall batch scripts")
    for _, e in ipairs(state.executed) do
        assert(not e.cmd:lower():find("haspdinst", 1, true), "must not uninstall HASP driver")
        assert(not e.cmd:lower():find("unregserver", 1, true), "must not unregister TaiJiOPCSim")
        assert(not e.cmd:lower():find("rmdir", 1, true), "must not remove non-empty Start Menu folder")
        assert(not e.cmd:find("\\HostVM\\", 1, true), "must not stop/remove TaijiMPC6 HostVM")
        assert(not e.cmd:find("\\KeelHost\\", 1, true), "must not stop/remove TaijiMPC6 KeelHost")
    end

    -- Registry: only TaiJiMPC5 removed; InstallPath, PythonEnv, TaiJiMPC6, Components preserved.
    assert(state.registry["software\\taijicontrol\\taijimpc5"] == nil)
    assert(state.registry["software\\wow6432node\\taijicontrol\\taijimpc5"] == nil)
    assert(state.registry["software\\taijicontrol"].installpath == "C:\\TaijiControl")
    assert(state.registry["software\\taijicontrol\\taijimpc6"].version == "6.0.0.1")
    assert(state.registry["software\\taijicontrol\\taijimpc6\\components"]["taijimpc.keelhost"] == "6.0.0.1")
    assert(state.registry["software\\taijicontrol\\pythonenv"].installpath == "C:\\TaijiControl\\WinPy313\\python")
    assert(state.registry["software\\wow6432node\\taijicontrol\\taijimpc6"].version == "6.0.0.1")
    assert(state.registry["software\\microsoft\\windows\\currentversion\\uninstall\\taijimpc5"] == nil)
    assert(state.registry["software\\microsoft\\windows\\currentversion\\uninstall\\taijimpc6"] ~= nil)
    assert(state.registry["software\\microsoft\\windows\\currentversion\\run"].taijimpc == "C:\\TaijiControl\\TaiJiMPC6\\TaiJiMPC.exe")
    assert(state.registry["system\\currentcontrolset\\control\\session manager\\environment"].path == "C:\\Windows;C:\\TaijiControl\\WinPy313\\python")
    assert(state.registry["system\\currentcontrolset\\control\\session manager\\environment"].pythonhome == "C:\\TaijiControl\\WinPy313\\python")

    -- Directories: only HostVM5 deleted; shared dirs and KeelHost / HostVM / TaiJiMPC6 kept.
    assert(not listContainsLower(state.deleted, "C:\\TaijiControl\\HostVM5"))
    for _, kept in ipairs({"WinPy313", "Win32", "TaiJiDataSvc", "TaiJiDataClient", "TaijiPYSim", "TaiJiOPCSim", "Common", "KeelHost", "HostVM", "TaiJiMPC6"}) do
        assert(not listContainsLower(state.deleted, "C:\\TaijiControl\\" .. kept), "must keep " .. kept)
    end
    assert(listContainsLower(state.deleted, "C:\\Users\\Public\\Desktop\\TaiJiMPC5.lnk"))
    assert(not listContainsLower(state.deleted, "C:\\Users\\Public\\Desktop\\TaiJiMPC6.lnk"))
    assert(listContainsLower(state.deleted, startMenuGroup .. "\\TaiJiMPC5.lnk"))
    assert(not listContainsLower(state.deleted, startMenuGroup .. "\\TaiJiMPC6.lnk"))
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 12. UnInstall: Coexisting headless TaijiMPC6 host service keeps shared dirs
--     Covers new KeelHost service, migrated legacy HostVM -> KeelHost\, and old HostVM -> HostVM\.
----------------------------------------------------------------------------------------------------
for _, spec in ipairs({
    {svc = "KeelHost", img = "\"D:\\Custom 目录\\KeelHost\\KeelHost.exe\" daemon KeelHost"},
    {svc = "HostVM",   img = "\"D:\\Custom 目录\\KeelHost\\KeelHost.exe\" daemon HostVM"},
    {svc = "HostVM",   img = "\"D:\\Custom 目录\\HostVM\\HostVM.exe\" daemon HostVM"},
}) do
    local env, state = loadScript(UNINSTALL_SCRIPT, {
        files = {
            "D:\\Custom 目录\\WinPy313",
            "D:\\Custom 目录\\Common",
            "D:\\Custom 目录\\HostVM5",
        },
        registry = {
            ["Software\\TaijiControl"] = {InstallPath = "D:\\Custom 目录\\"},
            ["Software\\TaijiControl\\TaiJiMPC5"] = {Version = "5.2.41.3"},
            ["Software\\TaijiControl\\PythonEnv"] = {InstallPath = "D:\\Custom 目录\\WinPy313\\python"},
            ["SYSTEM\\CurrentControlSet\\Services\\" .. spec.svc] = {
                ImagePath = spec.img,
            },
            ["SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run"] = {
                TaijiMPC = "D:\\Custom 目录\\TaiJiMPC5\\TaiJiMPC.exe",
            },
        },
    })
    env.OnInitialize()
    assert(env.HasTaijiMPC6() == true, spec.img)
    env.PreSetup()

    assert(not listContainsLower(state.deleted, "D:\\Custom 目录\\HostVM5"))
    assert(not listContainsLower(state.deleted, "D:\\Custom 目录\\WinPy313"))
    assert(not listContainsLower(state.deleted, "D:\\Custom 目录\\Common"))
    assert(state.registry["software\\taijicontrol\\taijimpc5"] == nil)
    assert(state.registry["software\\taijicontrol"].installpath == "D:\\Custom 目录\\")
    assert(state.registry["software\\taijicontrol\\pythonenv"] ~= nil)
    -- Autostart pointed to TaiJiMPC5\TaiJiMPC.exe, so it is removed even while keeping shared dirs.
    assert(state.registry["software\\microsoft\\windows\\currentversion\\run"].taijimpc == nil)
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 13. UnInstall: Coexisting component-only TaijiMPC6 (registered + Uninstall\UnInstall.exe) keeps shared dirs
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(UNINSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl\\Uninstall\\UnInstall.exe",
            "C:\\TaijiControl\\WinPy313",
            "C:\\TaijiControl\\TaiJiDataSvc",
            "C:\\TaijiControl\\HostVM5",
        },
        registry = {
            ["Software\\TaijiControl"] = {InstallPath = "C:\\TaijiControl"},
            ["Software\\TaijiControl\\TaiJiMPC5"] = {Version = "5.2.41.3"},
            ["Software\\TaijiControl\\TaiJiMPC6"] = {Version = "6.0.0.1"},
            ["Software\\TaijiControl\\PythonEnv"] = {Version = "3.13"},
        },
    })
    env.OnInitialize()
    assert(env.HasTaijiMPC6() == true)
    env.PreSetup()

    assert(not listContainsLower(state.deleted, "C:\\TaijiControl\\HostVM5"))
    assert(not listContainsLower(state.deleted, "C:\\TaijiControl\\WinPy313"))
    assert(not listContainsLower(state.deleted, "C:\\TaijiControl\\TaiJiDataSvc"))
    assert(state.registry["software\\taijicontrol\\taijimpc5"] == nil)
    assert(state.registry["software\\taijicontrol\\taijimpc6"].version == "6.0.0.1")
    assert(state.registry["software\\taijicontrol\\pythonenv"].version == "3.13")
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 14. UnInstall: Coexisting KeelBase registry key is preserved on TaijiMPC5-only uninstall
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(UNINSTALL_SCRIPT, {
        registry = {
            ["Software\\TaijiControl"] = {InstallPath = "C:\\TaijiControl"},
            ["Software\\TaijiControl\\TaiJiMPC5"] = {Version = "5.2.41.3"},
            ["Software\\TaijiControl\\PythonEnv"] = {Version = "3.13"},
            ["Software\\TaijiControl\\KeelBase"] = {InstallPath = "C:\\KeelCon\\KeelBase"},
        },
    })
    env.OnInitialize()
    assert(env.HasTaijiMPC6() == false)
    env.PreSetup()

    assert(state.registry["software\\taijicontrol\\taijimpc5"] == nil)
    assert(state.registry["software\\taijicontrol\\pythonenv"] == nil)
    assert(state.registry["software\\taijicontrol"].installpath == nil)
    assert(state.registry["software\\taijicontrol\\keelbase"].installpath == "C:\\KeelCon\\KeelBase",
           "must keep KeelBase registry key")
    count = count + 1
end

print("TaijiMPC5 HostVM5 coexistence: " .. count .. " cases passed")
