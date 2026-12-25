-- No SCM or filesystem access. Exercise the shared batch and registration checks.
dofile("libsrc/InstallXpress/install_base.lua")
local root = "C:\\Test Site"
local dir = root .. "\\TaiJiDataClient\\"
local state, image, app, result, change, calls, logged
local function registered()
    state, image, app = "running", '"' .. dir .. 'bin\\nssm.exe"', dir .. "DataCollector.exe"
end
installx = {
    ServiceState = function() return state end,
    RegQueryValue = function(_, _, name)
        if not image then return nil, 2, "key" end
        if name == "ImagePath" then return image, "expand_sz" end
        return app, "sz"
    end,
    Sleep = function() end,
    LogPrint = function(line) logged = line end,
    FilePathExists = function() return true end,
    ProcessCaptureOutput = function(command)
        calls = calls + 1
        assert(command:find('TaijiDataCollector.bat" <nul', 1, true))
        if change then
            if command:find("uninstall_", 1, true) then state, image, app = nil, nil, nil
            else registered() end
        end
        return result
    end
}
calls, change, result = 0, true, 0
assert(RunDataCollectorBatch(root, false))
assert(logged == nil)
-- As delivered, config.ini names no tag file: the collector exits, and NSSM pauses before it starts
-- it again. That is registered and working; setup says what to configure.
state = "paused"
assert(DataCollectorState(root) == "running")
state, image, app = nil, nil, nil
local register = registered
registered = function() register() state = "paused" end
assert(RunDataCollectorBatch(root, false) and logged:find("tag_csv_path", 1, true))
registered = register
assert(RunDataCollectorBatch(root, true) and state == nil)
registered()
state, calls = "paused", 1
app = "C:\\other.exe"
assert(DataCollectorState(root) == "conflict")
assert(not RunDataCollectorBatch(root, true) and calls == 1)
registered()
image = "C:\\other\\bin\\nssm.exe"
assert(not RunDataCollectorBatch(root, true) and calls == 1)
registered()
change = false
assert(not RunDataCollectorBatch(root, true))
change, result = true, 1
assert(not RunDataCollectorBatch(root, true))
registered()
result = 0
assert(RunDataCollectorBatch(root, true))
installx.RegQueryValue = function() return nil, 5, "key" end
assert(DataCollectorState(root) == "conflict")
print("DataCollector ownership, status and batch results passed")
