-- Run from the repository root: lua tests/test_hasp_runtime.lua
local installed, commands
local installer = "C:\\TaijiControl\\Common\\hasp\\haspdinst.exe"
local present, logs, marker = true, {}, nil
local after  -- DrvPkgVersion once haspdinst has run
installx = {
    FilePathExists = function(path)
        assert(path == installer, path)
        return present
    end,
    RegGetValue = function(root, path, key)
        assert(root == HRootKey.HKEY_LOCAL_MACHINE)
        assert(path == "SOFTWARE\\Aladdin Knowledge Systems\\HASP\\Driver\\Installer")
        assert(key == "DrvPkgVersion")
        return installed
    end,
    ProcessExecute = function(command)
        table.insert(commands, command)
        installed = after
    end,
    LogPrint = function(message) table.insert(logs, message) end,
    RegSetValue = function(root, path, key, value)
        assert(root == HRootKey.HKEY_LOCAL_MACHINE)
        assert(path == "Software\\TaijiControl\\TaiJiMPC6" and key == "HaspRuntime")
        marker = value
    end,
}
HRootKey = {HKEY_LOCAL_MACHINE = 0x80000002}
local haspdinst = "\"" .. installer .. "\" -install -nomsg"
-- DrvPkgVersion -> whether haspdinst runs. The 8.x/9.x/10.31 rows were skipped or inverted by the
-- old string comparison against "8.31".
local cases = {
    {nil, true},
    {"", true},
    {"8.31", true},
    {"8.41", true},
    {"9.12", true},
    {"10.21", true},
    {"10.31", true},
    {"10", true},
    {"10.33", false},
    {"10.33.0", false},
    {"10.33.1", false},
    {"10.40", false},
    {"10.100", false},
    {"11.0", false},
    {"10.3x", true},
    {"10..33", true},
    {"10.33.", true},
    {" 10.33", true},
    {1033, true},
}
local count = 0
for _, script in ipairs({"projects/TaijiMPC/Install/Install.lua", "projects/TaijiMPC6/Install/Install.lua"}) do
    InstallHaspRuntime = nil
    assert(loadfile(script))()
    present = true
    for _, case in ipairs(cases) do
        installed, after, commands, marker = case[1], "10.33", {}, nil
        InstallHaspRuntime()
        local label = script .. " " .. tostring(case[1])
        if case[2] then
            assert(#commands == 1 and commands[1] == haspdinst, label)
        else
            assert(#commands == 0, label)
        end
        -- TaijiMPC6 records the driver only when the machine had none.
        local none = case[1] == nil or case[1] == ""
        assert(marker == (none and script:find("TaijiMPC6", 1, true) and "10.33" or nil), "marker " .. label)
        count = count + 1
    end
    if script == "projects/TaijiMPC6/Install/Install.lua" then
        present, installed, commands, logs, marker = false, nil, {}, {}, nil
        InstallHaspRuntime()
        assert(#commands == 0 and marker == nil, "missing driver installer must not run")
        assert(#logs == 1 and logs[1]:find(installer, 1, true), "log the missing driver installer once")
        count = count + 1
        -- haspdinst failed: no version afterwards, so setup must not claim the driver.
        -- A failed upgrade leaves the old version: logged, and not recorded either.
        for _, failed in ipairs({"none", "empty", "8.41"}) do
            present, installed, commands, logs, marker = true, nil, {}, {}, nil
            after = failed
            if failed == "none" then after = nil elseif failed == "empty" then after = "" else installed = failed end
            InstallHaspRuntime()
            assert(#commands == 1 and commands[1] == haspdinst, "failed install " .. failed)
            assert(marker == nil, "a failed install must not be recorded: " .. failed)
            assert(#logs == 1 and logs[1]:find("not installed", 1, true), "log the failed install: " .. failed)
            count = count + 1
        end
    end
end
print("HASP run-time installer: " .. count .. " cases passed")
