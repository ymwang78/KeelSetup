-- Run from the repository root: lua tests/test_install_permissions.lua
-- PrepareInstallRoot, PrepareDataServiceDirectory and RestoreVendorDirectories of install_base.lua,
-- and that the copy embedded in LuaExtention.cpp is the same.
local function read(path)
    local file = assert(io.open(path, "rb"))
    local text = file:read("a"):gsub("\r\n", "\n")
    file:close()
    return text
end
local function section(text)
    local first = assert(text:find("-- Components packed unchanged", 1, true))
    return text:sub(first, assert(text:find("function RunBatchFile", first, true)) - 1)
end
assert(section(read("libsrc/InstallXpress/install_base.lua")) == section(read("libsrc/InstallXpress/LuaExtention.cpp")),
       "embedded base library differs from install_base.lua")

local ROOT = "C:\\TaijiControl"
local present, hardened, refused, calls
installx = {
    LogPrint = function(text) if text:find("WARNING", 1, true) then table.insert(calls, "warning") end end,
    FilePathExists = function(path) return present[path] == true end,
    FilePathIsHardened = function() if hardened == nil then return nil, 5 end return hardened end,
    FilePathCreateInheriting = function(path) table.insert(calls, "create " .. path) return true end,
    FilePathDelete = function(path) table.insert(calls, "delete " .. path) return true end,
    FilePathSecure = function(path, users, private)
        table.insert(calls, "secure " .. path:sub(#ROOT + 2) .. (private and "{" .. table.concat(private, ";") .. "}" or "")
            .. (users and "" or " private"))
        if refused == path then return false, path, 1307 end
        return true
    end,
    FilePathRestoreInheritance = function(path) table.insert(calls, "restore " .. path) return 1, nil, 0 end,
}
dofile("libsrc/InstallXpress/install_base.lua")

local function run(names, isHardened, refusal, create)
    present, hardened, refused, calls = {[ROOT] = names ~= nil}, isHardened, refusal, {}
    for _, name in ipairs(names or {}) do present[ROOT .. "\\" .. name] = true end
    local ok, problem = PrepareInstallRoot(ROOT, create)
    return ok, table.concat(calls, ","), problem
end
local function expect(wantOk, wantCalls, ok, got)
    assert(ok == wantOk and got == wantCalls, tostring(ok) .. ": " .. got)
end
-- A new root, with what the run creates; a refusal there stops the setup.
expect(true, "create " .. ROOT .. ",secure Common,secure TaiJiMPC5", run(nil, false, nil, {"Common", "TaiJiMPC5"}))
expect(false, "create " .. ROOT .. ",secure Common", run(nil, false, ROOT .. "\\Common", {"Common", "TaiJiMPC5"}))
-- A root with other permissions, or unreadable ones, is not touched, nor is anything in it.
expect(true, "", run({"Common", "TaiJiDataSvc\\data"}, false))
expect(true, "warning", run({"Common"}, nil))
-- A hardened one: what it alone may have protected is secured before it is opened.
expect(true, "secure Common,secure TaiJiMPC5,secure TaijiHost5{keelhost.d;hostvm.d},secure TaiJiDataSvc\\data private,restore " .. ROOT,
       run({"TaiJiDataSvc\\data", "TaijiHost5", "TaiJiMPC5", "Common", "TaiJiPYSim", "KeelBase"}, true))
-- It stays hardened when one of them cannot be, and the setup goes on.
expect(true, "secure Common,warning", run({"Common", "Tools"}, true, ROOT .. "\\Common"))
-- A drive has no permissions of ours.
present, calls = {["E:"] = true}, {}
assert(PrepareInstallRoot("E:") == true and #calls == 0)

-- A new data service; an existing one is left alone; a refused one leaves nothing behind.
local SVC = ROOT .. "\\TaiJiDataSvc"
present, refused, calls = {}, nil, {}
assert(PrepareDataServiceDirectory(ROOT) == true)
assert(table.concat(calls, ",") == "create " .. SVC .. ",secure TaiJiDataSvc\\data private")
present, calls = {[SVC] = true}, {}
assert(PrepareDataServiceDirectory(ROOT) == true and #calls == 0)
present, refused, calls = {}, SVC .. "\\data", {}
assert(PrepareDataServiceDirectory(ROOT) == false and calls[#calls] == "delete " .. SVC)

calls = {}
RestoreVendorDirectories(ROOT)
assert(table.concat(calls, ",") == "restore " .. SVC .. ",restore " .. ROOT .. "\\TaiJiDataClient,restore " .. ROOT .. "\\TaiJiPYSim")
print("Install permissions passed")
