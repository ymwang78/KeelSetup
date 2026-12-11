-- Run from the repository root: lua tests/test_stale_hostvm_files.lua
-- RemoveStaleHostFiles() deletes:
--   1. KeelHost\modules\py\zcepy.dll once KeelHost\zcepy.dll is present;
--   2. Any forbidden legacy entry inside KeelHost\ (HostVM.exe, hostctrl.exe, hostvm.xml,
--      hostvm.default.xml, hostvm.d, install_python_env.bat) so KeelHost.exe never refuses to start;
--   3. Legacy executables in HostVM\ (HostVM\HostVM.exe, HostVM\hostctrl.exe) after migrating to
--      KeelHost\, while preserving passive backups like HostVM\hostvm.xml.
-- PostSetup() runs it when it installs KeelHost, before the service starts, and stops the setup
-- when any deletion fails.
local ROOT = "C:\\Test path\\中文"
local KEELHOST = ROOT .. "\\KeelHost\\"
local LEGACY = ROOT .. "\\HostVM\\"
local STALE = KEELHOST .. "modules\\py\\zcepy.dll"
local fs, deletes, errors, logs, calls, failDelete

-- Everything PostSetup() might call past the KeelHost checks is recorded, so a case can tell that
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
    LogPrint = function(message) table.insert(logs, message) end,
}, {
    __index = function(_, name)
        return function() table.insert(calls, name) end
    end,
})
ErrorHint = function(message) table.insert(errors, message) end
assert(loadfile("projects/TaijiMPC6/Install/Install.lua"))()
ResetInstallPath(ROOT)

local function reset()
    deletes, errors, logs, calls, failDelete = {}, {}, {}, {}, false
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

-- Forbidden legacy entries inside KeelHost\ are removed (preventing KeelHost.exe startup refusal).
reset()
for _, entry in ipairs({"HostVM.exe", "hostctrl.exe", "hostvm.xml", "hostvm.default.xml", "hostvm.d", "install_python_env.bat"}) do
    fs[KEELHOST .. entry] = "legacy"
end
check(true)
assert(#deletes == 6)
for _, entry in ipairs({"HostVM.exe", "hostctrl.exe", "hostvm.xml", "hostvm.default.xml", "hostvm.d", "install_python_env.bat"}) do
    assert(fs[KEELHOST .. entry] == nil, "should have deleted " .. entry)
end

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
assert(#calls == 0, "PostSetup went on: " .. table.concat(calls, ", "))
count = count + 1

print("Stale KeelHost files: " .. count .. " cases passed")
