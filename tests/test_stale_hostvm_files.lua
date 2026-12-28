-- Run from the repository root: lua tests/test_stale_hostvm_files.lua
-- RemoveStaleHostFiles() deletes:
--   1. TaijiHost6\modules\py\zcepy.dll once TaijiHost6\zcepy.dll is present;
--   2. Any forbidden legacy entry inside TaijiHost6\ (HostVM.exe, hostctrl.exe, hostvm.xml,
--      hostvm.default.xml, hostvm.d, install_python_env.bat) so TaijiHost.exe never refuses to start;
--   3. Legacy executables in HostVM\ (HostVM\HostVM.exe, HostVM\hostctrl.exe) after migrating to
--      TaijiHost6\, while preserving passive backups like HostVM\hostvm.xml.
-- PostSetup() runs it when it installs TaijiHost6, before the service starts, and stops the setup
-- when any deletion fails.
local ROOT = "C:\\Test path\\中文"
local KEELHOST = ROOT .. "\\TaijiHost6\\"
local LEGACY = ROOT .. "\\HostVM\\"
local STALE = KEELHOST .. "modules\\py\\zcepy.dll"
local SITE_PKGS = ROOT .. "\\WinPy313\\python\\Lib\\site-packages"
local PYHOSTVM = SITE_PKGS .. "\\pyhostvm"
local PYHOSTVM_DIST = SITE_PKGS .. "\\pyhostvm-1.2.3.dist-info"
local PYHOSTVM_PTH = SITE_PKGS .. "\\pyhostvm.pth"
local fs, siteDirs, siteFiles, deletes, moves, errors, logs, calls, failDelete, failMove

-- Everything PostSetup() might call past the TaijiHost6 checks is recorded, so a case can tell that
-- the setup stopped before it.
installx = setmetatable({
    FilePathExists = function(path) return fs[path] ~= nil end,
    -- The binding clears the read-only flag itself, so only failDelete (a locked file, no
    -- permission) makes it fail.
    FilePathDelete = function(path)
        table.insert(deletes, path)
        if failDelete or not fs[path] then return false end
        fs[path] = nil
        return true
    end,
    FilePathMove = function(src, dst)
        table.insert(moves, src .. " -> " .. dst)
        if failMove or not fs[src] then return false, 5 end
        fs[dst] = fs[src]
        fs[src] = nil
        return true, 0
    end,
    FilePathListDirs = function(dir)
        if dir == SITE_PKGS then return siteDirs end
        return {}
    end,
    FilePathListFiles = function(dir)
        if dir == SITE_PKGS then return siteFiles end
        return {}
    end,
    RegGetValue = function() return nil end,
    RegQueryValue = function() return nil, 2, "key" end,
    FileReadText = function() return nil, 2 end,
    LogPrint = function(message) table.insert(logs, message) end,
}, {
    __index = function(_, name)
        return function() table.insert(calls, name) end
    end,
})
HRootKey = {HKEY_LOCAL_MACHINE = 2}
ErrorHint = function(message) table.insert(errors, message) end
AllowDataClientWrites = function() end  -- install_base.lua
assert(loadfile("projects/TaijiMPC6/Install/Install.lua"))()
ResetInstallPath(ROOT)

local function reset()
    deletes, moves, errors, logs, calls, failDelete, failMove = {}, {}, {}, {}, {}, false, false
    siteDirs, siteFiles = {}, {}
    fs = {
        [KEELHOST .. "zce.dll"] = "zce",
        [KEELHOST .. "zcepy.dll"] = "zcepy",
        [KEELHOST .. "modules\\py\\kh_py.dll"] = "py module",
    }
end
local count = 0
local function check(expected)
    assert(RemoveStaleHostFiles() == expected, "case " .. count)
    assert((#errors > 0) == not expected, "error hint " .. count)
    count = count + 1
end

-- A fresh install, or an upgrade from a package that already had the new layout: nothing to do.
reset(); check(true)
assert(#deletes == 0)

-- Upgrade over an install whose py module still carried zcepy.dll: only that copy goes.
reset(); fs[STALE] = "old zcepy"; check(true)
assert(fs[STALE] == nil and #deletes == 1 and deletes[1] == STALE)
assert(fs[KEELHOST .. "zcepy.dll"] == "zcepy" and fs[KEELHOST .. "modules\\py\\kh_py.dll"] == "py module")
assert(#logs == 1 and logs[1]:find(STALE, 1, true))

-- Old layout where modules\py\zcepy.dll is the only copy: it stays.
reset(); fs[KEELHOST .. "zcepy.dll"] = nil; fs[STALE] = "zcepy of this package"; check(true)
assert(fs[STALE] == "zcepy of this package" and #deletes == 0)
assert(#logs == 1 and logs[1]:find("Keep", 1, true))

-- Forbidden legacy entries inside TaijiHost6\ are handled safely: binaries/scripts are deleted,
-- while stray hostvm.xml / hostvm.d are moved to safe backup names (R1-07) so TaijiHost.exe starts
-- without silently discarding user files.
reset()
for _, entry in ipairs({"HostVM.exe", "hostctrl.exe", "hostvm.xml", "hostvm.default.xml", "hostvm.d", "install_python_env.bat"}) do
    fs[KEELHOST .. entry] = "legacy"
end
check(true)
assert(#deletes == 4, "expected 4 binary/script deletes, got " .. #deletes)
assert(#moves == 2, "expected 2 config/dir backup moves, got " .. #moves)
for _, entry in ipairs({"HostVM.exe", "hostctrl.exe", "hostvm.xml", "hostvm.default.xml", "hostvm.d", "install_python_env.bat"}) do
    assert(fs[KEELHOST .. entry] == nil, "should have cleared " .. entry)
end
assert(fs[KEELHOST .. "legacy-backup-hostvm.xml"] == "legacy")
assert(fs[KEELHOST .. "legacy-backup-hostvm.d"] == "legacy")

-- R2-02: Legacy WinPy313 pyhostvm package + dist-info + .pth are deleted when no legacy consumer remains.
reset()
fs[PYHOSTVM] = "legacy pyhostvm"
fs[PYHOSTVM_DIST] = "legacy dist-info"
fs[PYHOSTVM_PTH] = "legacy pth"
siteDirs = {"pyhostvm", "pyhostvm-1.2.3.dist-info", "pykeelhost"}
siteFiles = {"pyhostvm.pth"}
check(true)
assert(fs[PYHOSTVM] == nil and fs[PYHOSTVM_DIST] == nil and fs[PYHOSTVM_PTH] == nil and #deletes == 3)

-- R2-02 coexistence: when un-upgraded HostVM5\HostVM.exe exists, pyhostvm & metadata MUST stay!
reset()
fs[ROOT .. "\\HostVM5\\HostVM.exe"] = "legacy mpc5 host"
fs[PYHOSTVM] = "legacy pyhostvm"
fs[PYHOSTVM_DIST] = "legacy dist-info"
siteDirs = {"pyhostvm", "pyhostvm-1.2.3.dist-info"}
check(true)
assert(fs[PYHOSTVM] == "legacy pyhostvm" and fs[PYHOSTVM_DIST] == "legacy dist-info" and #deletes == 0)

-- Failure deleting legacy pyhostvm fails setup when no consumer remains.
reset()
fs[PYHOSTVM] = "locked pyhostvm"
failDelete = true
check(false)
assert(fs[PYHOSTVM] == "locked pyhostvm" and errors[1]:find("pyhostvm", 1, true))

-- Legacy HostVM\ executables are removed while HostVM\hostvm.xml backup is preserved.
reset()
fs[LEGACY .. "HostVM.exe"] = "old bin"
fs[LEGACY .. "hostctrl.exe"] = "old ctl"
fs[LEGACY .. "hostvm.xml"] = "site backup"
check(true)
assert(fs[LEGACY .. "HostVM.exe"] == nil and fs[LEGACY .. "hostctrl.exe"] == nil)
assert(fs[LEGACY .. "hostvm.xml"] == "site backup", "passive config backup preserved")

-- It cannot be deleted (still running, no permission): fail rather than start KeelHost.
reset(); fs[STALE] = "old zcepy"; failDelete = true; check(false)
assert(fs[STALE] == "old zcepy" and errors[1]:find(STALE, 1, true))

-- PostSetup() stops there too, before the runtimes, the registry and the service.
reset(); fs[STALE] = "old zcepy"; failDelete = true
ComponentSelected = function(key) return key == "TaijiMPC.KeelHost" end
InstallHostConfig = function() return true end
InstallHostFragments = function() return true end
assert(PostSetup() == false)
assert(#errors == 1 and errors[1]:find(STALE, 1, true), "stopped at the stale file: " .. tostring(errors[1]))
assert(#calls == 0, "PostSetup went on: " .. table.concat(calls, ", "))
count = count + 1

print("Stale TaijiHost6 files: " .. count .. " cases passed")
