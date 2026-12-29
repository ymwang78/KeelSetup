-- Run from the repository root: lua tests/test_install_permissions.lua
-- PrepareInstallRoot, PrepareDataServiceDirectory and RestoreVendorDirectories of install_base.lua,
-- and that the copy embedded in LuaExtention.cpp is the same.
local function read(path)
    local file = assert(io.open(path, "rb"))
    local text = file:read("a"):gsub("\r\n", "\n")
    file:close()
    return text
end
-- From the first function on; only the constants before them are laid out differently.
local function section(text)
    local first = assert(text:find("function DataCollectorRegistration", 1, true))
    return (text:sub(first):gsub("\n%)LUA\".*", "\n"))
end
assert(section(read("libsrc/InstallXpress/install_base.lua")) == section(read("libsrc/InstallXpress/LuaExtention.cpp")),
       "embedded base library differs from install_base.lua")

local ROOT = "C:\\TaijiControl"
local present, hardened, refused, calls
local listing = {}  -- directory -> {files, dirs}; false: cannot be listed
installx = {
    LogPrint = function(text) if text:find("WARNING", 1, true) then table.insert(calls, "warning") end end,
    FilePathExists = function(path) return present[path] == true end,
    FilePathIsHardened = function() if hardened == nil then return nil, 5 end return hardened end,
    FilePathCreateInheriting = function(path)
        table.insert(calls, "create " .. path)
        if refused == path then return false, path, 1307 end
        return true
    end,
    FilePathDelete = function(path) error("deleted " .. path) end,
    FilePathListFiles = function(path) if listing[path] == false then return nil, 5 end return (listing[path] or {{}})[1] end,
    FilePathListDirs = function(path) if listing[path] == false then return nil, 5 end return (listing[path] or {{}, {}})[2] end,
    FilePathSecure = function(path, users, private)
        table.insert(calls, "secure " .. path:sub(#ROOT + 2) .. (private and "{" .. table.concat(private, ";") .. "}" or "")
            .. (users and "" or " private"))
        if refused == path then return false, path, 1307 end
        return true
    end,
    FilePathRestoreInheritance = function(path) table.insert(calls, "restore " .. path) return 1, nil, 0 end,
    FilePathAllowUsersModify = function(path, directory, rejectNested)
        table.insert(calls, (directory and "open " or "open file ") .. path .. (rejectNested and " strict" or ""))
        if refused == path then return false, path, 4390 end
        return true
    end,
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
-- But what the run creates there is secured, and a refusal of that stops the setup.
expect(true, "create " .. ROOT .. "\\Common,secure WinPy313", run({"Common"}, false, nil, {"Common", "WinPy313"}))
expect(false, "create " .. ROOT .. "\\Common,secure WinPy313", run({"Common"}, false, ROOT .. "\\WinPy313", {"Common", "WinPy313", "Tools"}))
-- An existing one it fills keeps its permissions, but a link or another user's directory is refused,
-- below a hardened root too.
for _, isHardened in ipairs({false, true}) do
    expect(false, "create " .. ROOT .. "\\WinPy313", run({"WinPy313"}, isHardened, ROOT .. "\\WinPy313", {"WinPy313"}))
end
-- A hardened one: what it alone may have protected is secured before it is opened.
-- TaiJiOPCSim and TaiJiMPC_Projects stay out of OWN_DIRECTORIES and are never secured.
expect(true, "secure Common,secure TaiJiMPC5,secure TaijiHost5{keelhost.d;hostvm.d},secure TaiJiMPC5_Projects,secure TaiJiDataSvc\\data private,restore " .. ROOT,
       run({"TaiJiDataSvc\\data", "TaiJiMPC_Projects", "TaiJiMPC5_Projects", "TaiJiOPCSim", "TaijiHost5", "TaiJiMPC5", "Common", "TaiJiPYSim", "KeelBase"}, true))
-- It stays hardened when one of them cannot be, and the setup goes on.
expect(true, "secure Common,warning", run({"Common", "Tools"}, true, ROOT .. "\\Common"))
-- A drive has no permissions of ours.
present, hardened, calls = {["E:"] = true}, true, {}
assert(PrepareInstallRoot("E:") == true and #calls == 0)
assert(PrepareInstallRoot("E:/", {"Common"}) == true and #calls == 1 and calls[1]:find("^secure "))

-- A new data service; an installed one is left alone. The empty directory a failed setup left is not
-- an installed one, so that the next run installs it.
local SVC = ROOT .. "\\TaiJiDataSvc"
present, refused, calls = {}, nil, {}
assert(PrepareDataServiceDirectory(ROOT) == true)
assert(table.concat(calls, ",") == "create " .. SVC .. ",secure TaiJiDataSvc\\data private")
for _, installed in ipairs({{[SVC] = {{}, {"bin", "data"}}}, {[SVC] = {{"x.bat"}, {}}}, {[SVC] = {{}, {"bin"}}}, {[SVC] = false},
                            {[SVC] = {{}, {"data"}}, [SVC .. "\\data"] = {{"PG_VERSION"}, {}}},
                            {[SVC] = {{}, {"data"}}, [SVC .. "\\data"] = {{}, {"base"}}},
                            {[SVC] = {{}, {"data"}}, [SVC .. "\\data"] = false}}) do
    present, listing, calls = {[SVC] = true}, installed, {}
    assert(DataServiceInstalled(ROOT) and PrepareDataServiceDirectory(ROOT) == true and #calls == 0)
end
for _, shell in ipairs({{}, {[SVC] = {{}, {"data"}}}}) do
    present, listing, calls = {[SVC] = true}, shell, {}
    assert(not DataServiceInstalled(ROOT) and PrepareDataServiceDirectory(ROOT) == true)
    assert(table.concat(calls, ",") == "create " .. SVC .. ",secure TaiJiDataSvc\\data private")
end
present, refused, calls = {}, SVC .. "\\data", {}
assert(PrepareDataServiceDirectory(ROOT) == false)

present, refused, calls = {}, ROOT .. "\\TaiJiPYSim", {}
assert(PrepareVendorDirectories(ROOT, {"TaiJiDataClient"}) == true)
assert(select(2, PrepareVendorDirectories(ROOT, {"TaiJiPYSim"})) == refused and #calls == 2)

calls = {}
RestoreVendorDirectories(ROOT)
assert(table.concat(calls, ",") == "restore " .. SVC .. ",restore " .. ROOT .. "\\TaiJiDataClient,restore " .. ROOT .. "\\TaiJiPYSim")

-- TaiJiMPC_Projects: opened to Users on every run, created only when asked; a failure is logged.
local PROJECTS = ROOT .. "\\TaiJiMPC_Projects"
for _, case in ipairs({{true, true, "restore " .. PROJECTS .. ",open " .. PROJECTS}, {true, false, "restore " .. PROJECTS .. ",open " .. PROJECTS},
                       {false, true, "open " .. PROJECTS}, {false, false, ""}, {false, true, "open " .. PROJECTS .. ",warning", PROJECTS}}) do
    present, refused, calls = {[PROJECTS] = case[1]}, case[4], {}
    OpenProjectsDirectory(ROOT, case[2])
    assert(table.concat(calls, ",") == case[3], table.concat(calls, ","))
end

-- TaiJiDataClient\\config.ini: that one file, when it is there; a failure is logged.
local CONFIG = ROOT .. "\\TaiJiDataClient\\config.ini"
for _, case in ipairs({{true, "open file " .. CONFIG}, {false, ""}, {true, "open file " .. CONFIG .. ",warning", CONFIG}}) do
    present, refused, calls = {[CONFIG] = case[1]}, case[3], {}
    AllowDataClientWrites(ROOT)
    assert(table.concat(calls, ",") == case[2], table.concat(calls, ","))
end

-- TaiJiOPCSim: opened to Users on every run when present, created only when asked; when creating
-- (pre-extraction), nested links are rejected too. Failure is logged and returned to caller.
local OPCSIM = ROOT .. "\\TaiJiOPCSim"
for _, case in ipairs({
    {true,  true,  true,  "restore " .. OPCSIM .. ",open " .. OPCSIM .. " strict"},
    {true,  false, true,  "restore " .. OPCSIM .. ",open " .. OPCSIM},
    {false, true,  true,  "open " .. OPCSIM .. " strict"},
    {false, false, true,  ""},
    {true,  true,  false, "restore " .. OPCSIM .. ",open " .. OPCSIM .. " strict,warning", OPCSIM},
    {false, true,  false, "open " .. OPCSIM .. " strict,warning", OPCSIM},
}) do
    present, refused, calls = {[OPCSIM] = case[1]}, case[5], {}
    local ok, problem, code = OpenOpcSimDirectory(ROOT, case[2])
    assert(ok == case[3] and table.concat(calls, ",") == case[4], tostring(ok) .. ": " .. table.concat(calls, ","))
    if not case[3] then assert(problem == OPCSIM and code == 4390) end
end
print("Install permissions passed")
