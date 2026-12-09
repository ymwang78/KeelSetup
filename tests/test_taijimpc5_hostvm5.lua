-- Run from the repository root: lua tests/test_taijimpc5_hostvm5.lua
-- Verifies that TaijiMPC5's Install.lua and UnInstall.lua only manage HostVM5 and TaiJiMPC5,
-- and coexist safely with TaijiMPC6 (HostVM service, TaiJiMPC6 client, shared directories,
-- shared registry keys, and Start Menu folder).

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

    local function fileDelete(path)
        table.insert(state.deleted, path)
        local p = norm(path)
        state.files[p] = nil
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
-- 1. Install: KillProcesses stops only TaiJiMPC5\TaiJiMPC.exe and HostVM5\HostVM.exe
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT)
    env.KillProcesses()

    assert(not listContainsLower(state.killed, "TaiJiMPC.exe"), "must not kill TaiJiMPC.exe by name")
    assert(not listContainsLower(state.killed, "HostVM.exe"), "must not kill HostVM.exe by name")
    assert(listContainsLower(state.stoppedAtPath, "C:\\TaijiControl\\TaiJiMPC5\\TaiJiMPC.exe"),
           "must stop TaiJiMPC5\\TaiJiMPC.exe by path")
    assert(listContainsLower(state.stoppedAtPath, "C:\\TaijiControl\\HostVM5\\HostVM.exe"),
           "must stop HostVM5\\HostVM.exe by path")
    for _, e in ipairs(state.executed) do
        assert(e.cmd:find("HostVM5\\HostVM.exe", 1, true), "unexpected HostVM command: " .. e.cmd)
        assert(e.cmd:find("HostVM5", 1, true), "must target HostVM5 service: " .. e.cmd)
        assert(not e.cmd:find("\\HostVM\\", 1, true), "must not invoke TaijiMPC6 HostVM: " .. e.cmd)
    end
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
-- 3. Install: Running TaijiMPC6 HostVM skips existing WinPy313 and Common (and TaiJiDataSvc)
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\WinPy313",
            "C:\\TaijiControl\\Common",
            "C:\\TaijiControl\\TaiJiDataSvc",
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM"] = {
                ImagePath = "\"C:\\TaijiControl\\HostVM\\HostVM.exe\" daemon HostVM",
            },
        },
        services = {
            HostVM = "running",
        },
    })
    assert(env.IsTaijiMPC6HostVMRunning() == true)
    env.StartSetup()
    assert(#state.unzipCalls == 1)
    local call = state.unzipCalls[1]
    assert(#call.ids == 1 and call.ids[1] == 134, "must skip WinPy313.7z and TaiJiDataSvc.7z")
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
-- 4. Install: Running HostVM with unquoted ImagePath, WinPy313 exists but Common missing
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\WinPy313",
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM"] = {
                ImagePath = "C:\\TaijiControl\\HostVM\\HostVM.exe service run HostVM",
            },
        },
        services = {
            HostVM = "start_pending",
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
-- 5. Install: Stopped HostVM does NOT skip WinPy313 or Common
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\WinPy313",
            "C:\\TaijiControl\\Common",
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM"] = {
                ImagePath = "\"C:\\TaijiControl\\HostVM\\HostVM.exe\"",
            },
        },
        services = {
            HostVM = "stopped",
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
-- 6. Install: Running HostVM in another root (or HostVM5) does NOT skip WinPy313/Common
----------------------------------------------------------------------------------------------------
for _, imagePath in ipairs({
    "\"D:\\Other\\HostVM\\HostVM.exe\" daemon HostVM",
    "\"C:\\TaijiControl\\HostVM5\\HostVM.exe\" daemon HostVM",
}) do
    local env, state = loadScript(INSTALL_SCRIPT, {
        files = {
            "C:\\TaijiControl",
            "C:\\TaijiControl\\WinPy313",
            "C:\\TaijiControl\\Common",
        },
        registry = {
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM"] = {
                ImagePath = imagePath,
            },
        },
        services = {
            HostVM = "running",
        },
    })
    assert(env.IsTaijiMPC6HostVMRunning() == false, imagePath)
    env.StartSetup()
    local call = state.unzipCalls[1]
    assert(listContains(call.ids, 139), imagePath)
    assert(call.skip == nil, imagePath)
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
--    skips install_taijiopcsim.bat if TaiJiOPCSim service already exists, and starts HostVM5
----------------------------------------------------------------------------------------------------
do
    local env, state = loadScript(INSTALL_SCRIPT, {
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
        if e.cmd == "\"C:\\TaijiControl\\HostVM5\\HostVM.exe\" service install HostVM5" then installed5 = true end
        if e.cmd == "\"C:\\TaijiControl\\HostVM5\\HostVM.exe\" service start HostVM5" then started5 = true end
        assert(not e.cmd:find("\\HostVM\\", 1, true), "must not touch TaijiMPC6 HostVM: " .. e.cmd)
    end
    assert(installed5 and started5, "must install and start HostVM5")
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
----------------------------------------------------------------------------------------------------
do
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
            ["SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment"] = {
                Path = "C:\\Windows;C:\\TaijiControl\\WinPy313\\python;C:\\TaijiControl\\WinPy313\\python\\Scripts",
                PYTHONHOME = "C:\\TaijiControl\\WinPy313\\python",
            },
        },
    })
    env.OnInitialize()
    assert(env.HasTaijiMPC6() == false)
    env.PreSetup()

    assert(not listContainsLower(state.killed, "TaiJiMPC.exe"), "must not kill TaiJiMPC.exe by name")
    assert(not listContainsLower(state.killed, "HostVM.exe"), "must not kill HostVM.exe by name")
    assert(listContainsLower(state.stoppedAtPath, "C:\\TaijiControl\\TaiJiMPC5\\TaiJiMPC.exe"))
    assert(listContainsLower(state.stoppedAtPath, "C:\\TaijiControl\\HostVM5\\HostVM.exe"))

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
            ["Software\\TaijiControl\\TaiJiMPC6\\Components"] = {["TaijiMPC.HostVM"] = "6.0.0.1"},
            ["Software\\TaijiControl\\PythonEnv"] = {InstallPath = "C:\\TaijiControl\\WinPy313\\python"},
            ["Software\\WOW6432Node\\TaijiControl"] = {InstallPath = "C:\\TaijiControl"},
            ["Software\\WOW6432Node\\TaijiControl\\TaiJiMPC5"] = {Version = "5.2.41.3"},
            ["Software\\WOW6432Node\\TaijiControl\\TaiJiMPC6"] = {Version = "6.0.0.1"},
            ["Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\TaiJiMPC5"] = {DisplayName = "Tai-Ji MPC5"},
            ["Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\TaiJiMPC6"] = {DisplayName = "Tai-Ji MPC6"},
            ["SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run"] = {TaijiMPC = "C:\\TaijiControl\\TaiJiMPC6\\TaiJiMPC.exe"},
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
    assert(listContainsLower(state.stoppedAtPath, "C:\\TaijiControl\\HostVM5\\HostVM.exe"))
    assert(#state.batches == 0, "must not run shared uninstall batch scripts")
    for _, e in ipairs(state.executed) do
        assert(not e.cmd:lower():find("haspdinst", 1, true), "must not uninstall HASP driver")
        assert(not e.cmd:lower():find("unregserver", 1, true), "must not unregister TaiJiOPCSim")
        assert(not e.cmd:lower():find("rmdir", 1, true), "must not remove non-empty Start Menu folder")
        assert(not e.cmd:find("\\HostVM\\", 1, true), "must not stop/remove TaijiMPC6 HostVM")
    end

    -- Registry: only TaiJiMPC5 removed; InstallPath, PythonEnv, TaiJiMPC6, Components preserved.
    assert(state.registry["software\\taijicontrol\\taijimpc5"] == nil)
    assert(state.registry["software\\wow6432node\\taijicontrol\\taijimpc5"] == nil)
    assert(state.registry["software\\taijicontrol"].installpath == "C:\\TaijiControl")
    assert(state.registry["software\\taijicontrol\\taijimpc6"].version == "6.0.0.1")
    assert(state.registry["software\\taijicontrol\\taijimpc6\\components"]["taijimpc.hostvm"] == "6.0.0.1")
    assert(state.registry["software\\taijicontrol\\pythonenv"].installpath == "C:\\TaijiControl\\WinPy313\\python")
    assert(state.registry["software\\wow6432node\\taijicontrol\\taijimpc6"].version == "6.0.0.1")
    assert(state.registry["software\\microsoft\\windows\\currentversion\\uninstall\\taijimpc5"] == nil)
    assert(state.registry["software\\microsoft\\windows\\currentversion\\uninstall\\taijimpc6"] ~= nil)
    assert(state.registry["software\\microsoft\\windows\\currentversion\\run"].taijimpc == "C:\\TaijiControl\\TaiJiMPC6\\TaiJiMPC.exe")
    assert(state.registry["system\\currentcontrolset\\control\\session manager\\environment"].path == "C:\\Windows;C:\\TaijiControl\\WinPy313\\python")
    assert(state.registry["system\\currentcontrolset\\control\\session manager\\environment"].pythonhome == "C:\\TaijiControl\\WinPy313\\python")

    -- Directories: only HostVM5 deleted; shared dirs and HostVM / TaiJiMPC6 kept.
    assert(listContainsLower(state.deleted, "C:\\TaijiControl\\HostVM5"))
    for _, kept in ipairs({"WinPy313", "Win32", "TaiJiDataSvc", "TaiJiDataClient", "TaijiPYSim", "TaiJiOPCSim", "Common", "HostVM", "TaiJiMPC6"}) do
        assert(not listContainsLower(state.deleted, "C:\\TaijiControl\\" .. kept), "must keep " .. kept)
    end
    assert(listContainsLower(state.deleted, "C:\\Users\\Public\\Desktop\\TaiJiMPC5.lnk"))
    assert(not listContainsLower(state.deleted, "C:\\Users\\Public\\Desktop\\TaiJiMPC6.lnk"))
    assert(listContainsLower(state.deleted, startMenuGroup .. "\\TaiJiMPC5.lnk"))
    assert(not listContainsLower(state.deleted, startMenuGroup .. "\\TaiJiMPC6.lnk"))
    count = count + 1
end

----------------------------------------------------------------------------------------------------
-- 12. UnInstall: Coexisting HostVM service (headless server, no TaiJiMPC6.exe) keeps shared dirs
----------------------------------------------------------------------------------------------------
do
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
            ["SYSTEM\\CurrentControlSet\\Services\\HostVM"] = {
                ImagePath = "\"D:\\Custom 目录\\HostVM\\HostVM.exe\" daemon HostVM",
            },
            ["SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run"] = {
                TaijiMPC = "D:\\Custom 目录\\TaiJiMPC5\\TaiJiMPC.exe",
            },
        },
    })
    env.OnInitialize()
    assert(env.HasTaijiMPC6() == true)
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
