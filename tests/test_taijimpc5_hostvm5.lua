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

    local state = {
        files = files,
        dirFiles = dirFiles,
        registry = registry,
        services = services,
        options = options,
        killed = {},
        stoppedAtPath = {},
        executed = {},
        batches = {},
        copied = {},
        deleted = {},
        unzipCalls = {},
        shortcuts = {},
        progress = {},
        regDeletedKeys = {},
        regDeletedValues = {},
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
    env.HRootKey = {
        HKEY_CLASSES_ROOT = HKCR,
        HKEY_LOCAL_MACHINE = HKLM,
    }
    env.CSIDL = {
        COMMON_DESKTOPDIRECTORY = 25,
        COMMON_STARTMENU = 22,
    }
    env.RunBatchFile = function(path, wait)
        table.insert(state.batches, {path = path, wait = wait})
        return true
    end
    env.ErrorHint = function(msg)
        state.errorHint = msg
    end
    env.installx = {
        LogPrint = function() end,
        SysACP = function() return 936 end,
        RunAsAdmin = function() return true end,
        DiskFreeSpace = function() return 10 * 1024 * 1024 * 1024 end,
        DuiText = function() return true end,
        DuiVisible = function() return false end,
        DuiEnable = function() return true end,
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
        FilePathDelete = fileDelete,
        FilePathListFiles = function(path)
            return state.dirFiles[norm(path)] or {}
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
            -- Reflect service remove/delete in the mock registry so PostSetup sees the updated SCM state.
            local removed = cmd:match("service remove ([%w%._%-]+)$") or cmd:match("sc%.exe delete ([%w%._%-]+)$")
            if removed then
                state.registry[("system\\currentcontrolset\\services\\" .. removed):lower()] = nil
            end
            return true
        end,
        ServiceState = function(name)
            return state.services[name:lower()]
        end,
        RegGetValue = regGet,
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
    assert(#state.executed == 2)
    assert(state.executed[1].cmd == "\"C:\\TaijiControl\\HostVM5\\KeelHost.exe\" service stop HostVM5")
    assert(state.executed[2].cmd == "\"C:\\TaijiControl\\HostVM5\\KeelHost.exe\" service remove HostVM5")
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
    assert(listContains(call.skip, "Common"), "must skip Common entries")
    assert(listContains(call.skip, "TaiJiDataSvc"), "must skip TaiJiDataSvc entries")

    -- Progress for SOFT1 spans 5..90 when WinPy313.7z is skipped.
    env.OnUnzipProgress(134, 100, 100, 1000, 1000)
    assert(#state.progress == 1 and state.progress[1].pct == 90,
           "expected 90%, got " .. tostring(state.progress[1] and state.progress[1].pct))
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

----------------------------------------------------------------------------------------------------
-- 8. Install: PostSetup does NOT run install_python_env.bat, writes WinPy313 PythonEnv,
--    skips install_taijiopcsim.bat if TaiJiOPCSim service already exists, and installs & starts
--    HostVM5 via HostVM5\KeelHost.exe
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl\\HostVM5\\KeelHost.exe",
            "C:\\TaijiControl\\HostVM5\\keelhost.xml",
            "C:\\TaijiControl\\HostVM5\\keelhost.default.xml",
        },
        registry = {
            ["SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"] = {
                Installed = 1, Major = 14, Minor = 51, Bld = 36231,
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
        if e.cmd == "\"C:\\TaijiControl\\HostVM5\\KeelHost.exe\" service install HostVM5" then installed5 = true end
        if e.cmd == "\"C:\\TaijiControl\\HostVM5\\KeelHost.exe\" service start HostVM5" then started5 = true end
        assert(not e.cmd:find("\\HostVM\\", 1, true), "must not touch TaijiMPC6 HostVM: " .. e.cmd)
        assert(not e.cmd:find("\\KeelHost\\", 1, true), "must not touch TaijiMPC6 KeelHost: " .. e.cmd)
    end
    assert(installed5 and started5, "must install and start HostVM5 using KeelHost.exe")
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 8b. Install: Legacy HostVM5 upgrade (HostVM5\HostVM.exe + hostvm.xml + hostvm.d\) migrates
--     config & fragments to keelhost.xml / keelhost.d\, removes all legacy files so KeelHost.exe
--     starts cleanly, and re-registers HostVM5 service to HostVM5\KeelHost.exe
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\HostVM5\\HostVM.exe",
            "C:\\TaijiControl\\HostVM5\\hostctrl.exe",
            "C:\\TaijiControl\\HostVM5\\hostvm.xml",
            "C:\\TaijiControl\\HostVM5\\hostvm.default.xml",
            "C:\\TaijiControl\\HostVM5\\hostvm.d",
            "C:\\TaijiControl\\HostVM5\\hostvm.d\\100-site.xml",
        },
        dirFiles = {
            ["C:\\TaijiControl\\HostVM5\\hostvm.d"] = {"100-site.xml"},
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM5"] = {
                ImagePath = "\"C:\\TaijiControl\\HostVM5\\HostVM.exe\" daemon HostVM5",
            },
            ["SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"] = {
                Installed = 1, Major = 14, Minor = 51, Bld = 36231,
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
    -- KillProcesses stopped & removed old HostVM5 via HostVM5\HostVM.exe and stopped process by path.
    assert(listContainsLower(state.stoppedAtPath, "C:\\TaijiControl\\HostVM5\\HostVM.exe"))
    local stoppedOld, removedOld = false, false
    for _, e in ipairs(state.executed) do
        if e.cmd == "\"C:\\TaijiControl\\HostVM5\\HostVM.exe\" service stop HostVM5" then stoppedOld = true end
        if e.cmd == "\"C:\\TaijiControl\\HostVM5\\HostVM.exe\" service remove HostVM5" then removedOld = true end
    end
    assert(stoppedOld and removedOld, "must stop and remove old HostVM5 service via HostVM5\\HostVM.exe")
    -- StartSetup skipped HostVM5\keelhost.xml during extraction so legacy hostvm.xml is not shadowed.
    assert(listContains(state.unzipCalls[1].skip, "HostVM5\\keelhost.xml"),
           "must skip bundled HostVM5\\keelhost.xml when migrating legacy HostVM5\\hostvm.xml")

    -- Simulate extraction of new HostVM5\KeelHost.exe and keelhost.default.xml
    state.files[norm("C:\\TaijiControl\\HostVM5\\KeelHost.exe")] = true
    state.files[norm("C:\\TaijiControl\\HostVM5\\keelhost.default.xml")] = true
    state.executed = {}
    assert(env.PostSetup() ~= false)

    -- Migrated hostvm.xml -> keelhost.xml and hostvm.d\100-site.xml -> keelhost.d\100-site.xml.
    assert(listContains(state.copied, "C:\\TaijiControl\\HostVM5\\hostvm.xml -> C:\\TaijiControl\\HostVM5\\keelhost.xml"),
           "must migrate HostVM5\\hostvm.xml -> HostVM5\\keelhost.xml")
    assert(listContains(state.copied, "C:\\TaijiControl\\HostVM5\\hostvm.d\\100-site.xml -> C:\\TaijiControl\\HostVM5\\keelhost.d\\100-site.xml"),
           "must migrate HostVM5\\hostvm.d\\100-site.xml")
    assert(state.files[norm("C:\\TaijiControl\\HostVM5\\keelhost.xml")] == true)
    assert(state.files[norm("C:\\TaijiControl\\HostVM5\\keelhost.d\\100-site.xml")] == true)
    -- Every legacy HostVM5 file/dir that could conflict or make KeelHost.exe refuse startup was deleted.
    for _, legacy in ipairs({"HostVM.exe", "hostctrl.exe", "hostvm.xml", "hostvm.default.xml", "hostvm.d"}) do
        assert(not state.files[norm("C:\\TaijiControl\\HostVM5\\" .. legacy)], "must delete legacy HostVM5\\" .. legacy)
    end
    local installedNew, startedNew = false, false
    for _, e in ipairs(state.executed) do
        if e.cmd == "\"C:\\TaijiControl\\HostVM5\\KeelHost.exe\" service install HostVM5" then installedNew = true end
        if e.cmd == "\"C:\\TaijiControl\\HostVM5\\KeelHost.exe\" service start HostVM5" then startedNew = true end
    end
    assert(installedNew and startedNew, "must re-register and start HostVM5 with KeelHost.exe")
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 8c. Install: Failure deleting legacy HostVM5\hostvm.xml aborts PostSetup before service/registry
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl\\HostVM5\\KeelHost.exe",
            "C:\\TaijiControl\\HostVM5\\keelhost.xml",
            "C:\\TaijiControl\\HostVM5\\hostvm.xml",
        },
        failDelete = {
            "C:\\TaijiControl\\HostVM5\\hostvm.xml",
        },
        registry = {
            ["SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"] = {
                Installed = 1, Major = 14, Minor = 51, Bld = 36231,
            },
        },
    })
    assert(env.PostSetup() == false, "PostSetup must fail if legacy HostVM5\\hostvm.xml cannot be deleted")
    assert(state.errorHint and state.errorHint:find("hostvm.xml", 1, true))
    assert(state.registry["software\\taijicontrol\\taijimpc5"] == nil, "registry untouched on failure")
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 8d. Install: Second upgrade of migrated HostVM5 preserves existing HostVM5\keelhost.xml
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\HostVM5\\KeelHost.exe",
            "C:\\TaijiControl\\HostVM5\\keelhost.xml",
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM5"] = {
                ImagePath = "\"C:\\TaijiControl\\HostVM5\\KeelHost.exe\" daemon HostVM5",
            },
            ["SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"] = {
                Installed = 1, Major = 14, Minor = 51, Bld = 36231,
            },
            ["SOFTWARE\\Aladdin Knowledge Systems\\HASP\\Driver\\Installer"] = {
                DrvPkgVersion = "10.33",
            },
        },
    })
    env.StartSetup()
    assert(listContains(state.unzipCalls[1].skip, "HostVM5\\keelhost.xml"),
           "must preserve existing HostVM5\\keelhost.xml on subsequent upgrade")
    assert(env.PostSetup() ~= false)
    assert(#state.copied == 0, "must not overwrite existing HostVM5\\keelhost.xml")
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
    assert(not listContainsLower(state.killed, "HostVM.exe"), "must not kill HostVM.exe by name")
    assert(not listContainsLower(state.killed, "KeelHost.exe"), "must not kill KeelHost.exe by name")
    assert(listContainsLower(state.stoppedAtPath, "C:\\TaijiControl\\TaiJiMPC5\\TaiJiMPC.exe"))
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

    for _, dir in ipairs({"HostVM5", "WinPy313", "Win32", "TaiJiDataSvc", "TaiJiDataClient", "TaijiPYSim", "TaiJiOPCSim", "Common"}) do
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
    assert(listContainsLower(state.deleted, "C:\\TaijiControl\\HostVM5"))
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

    assert(listContainsLower(state.deleted, "D:\\Custom 目录\\HostVM5"))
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

    assert(listContainsLower(state.deleted, "C:\\TaijiControl\\HostVM5"))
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
