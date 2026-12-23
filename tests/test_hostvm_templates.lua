-- Run from the repository root: lua tests/test_hostvm_templates.lua
-- Verifies TaijiHost6\keelhost.d\ fragment initialization, atomic legacy HostVM\hostvm.d\ /
-- HostVM\keelhost.d\ migration with .keelhost-migration.pending retry safety, relative vmtype="py"
-- script migration (with pyhostvm import warnings and traversal rejection), stray TaijiHost6\hostvm.d\
-- backup move, and atomic rollback on copy errors.
local fs, fileText, names, pyVmPaths, copied, moved, logs, registry
local failCopy, failDelete, failMove, failRead, failListDir, partial, copyError, listError, markerFailure
-- failReadCode: the error FileReadText gives for failRead (default 5, access denied); failProbe: a
-- path FilePathProbe cannot query (error 5); regFail: {["<key path>|<name>"] = error} for values
-- RegQueryValue cannot read; hostVersion: what `TaijiHost.exe version` gives ({exit, output,
-- truncated, readError, timedOut}, or {err = code} when it cannot run); procModulePath: this
-- installer's own KEELHOST_MODULE_PATH.
local failReadCode, failProbe, regFail, hostVersion, procModulePath, hideExists, captures
local ROOT = "C:\\Test path\\中文"
local directory = ROOT .. "\\TaijiHost6\\keelhost.d"
local pending = directory .. "\\.keelhost-fragments.pending"
local legacyPending = directory .. "\\.hostvm-fragments.pending"
local migrationPending = directory .. "\\.keelhost-migration.pending"
local legacyHostvmD = ROOT .. "\\HostVM\\hostvm.d"
local legacyKeelhostD = ROOT .. "\\HostVM\\keelhost.d"
local strayHostvmD = ROOT .. "\\TaijiHost6\\hostvm.d"
local backupHostvmD = ROOT .. "\\TaijiHost6\\legacy-backup-hostvm.d"
HRootKey = {HKEY_LOCAL_MACHINE = 2}
-- This machine's own environment must not leak into the scan.
local realGetenv = os.getenv
os.getenv = function(k)
    if k == "KEELHOST_MODULE_PATH" then return procModulePath end
    return realGetenv(k)
end

installx = {
    FilePathExists = function(path)
        if hideExists and path:find(hideExists, 1, true) then return false end
        return fs[path] ~= nil
    end,
    FilePathProbe = function(path)
        if failProbe and path:lower():find(failProbe:lower(), 1, true) then return nil, 5 end
        if path == ROOT .. "\\TaijiHost6\\TaijiHost.exe" and hostVersion then return "file" end
        local kind = fs[path]
        if kind == "dir" or kind == "file" then return kind end
        return false, 2
    end,
    RegGetValue = function(root, path, name)
        local values = registry and registry[tostring(path):lower()]
        if values == nil then return nil end
        if name == "" then return true end
        local v = values[tostring(name):lower()]
        if type(v) == "table" then return nil end
        return v
    end,
    -- Values are strings (REG_SZ) or numbers (REG_DWORD), or {value = ..., kind = ...} for other types.
    RegQueryValue = function(root, path, name)
        local failCode = regFail and regFail[(tostring(path) .. "|" .. tostring(name)):lower()]
        if failCode then return nil, failCode, "value" end
        local values = registry and registry[tostring(path):lower()]
        if values == nil then return nil, 2, "key" end
        local v = values[tostring(name):lower()]
        if v == nil then return nil, 2, "value" end
        if type(v) == "table" then return v.value, v.kind end
        if type(v) == "number" then return v, "dword" end
        return v, "sz"
    end,
    ProcessCaptureOutput = function(cmd, waitSec)
        table.insert(captures, cmd)
        assert(cmd == '"' .. ROOT .. '\\TaijiHost6\\TaijiHost.exe" version', "unexpected command: " .. cmd)
        if hostVersion.err then return nil, hostVersion.err end
        return hostVersion.exit, hostVersion.output, hostVersion.truncated == true, hostVersion.readError or 0,
               hostVersion.timedOut == true
    end,
    FilePathListFiles = function(dir)
        if listError then return nil, 5 end
        local result = {}
        local prefix = dir .. "\\"
        for path, kind in pairs(fs) do
            if kind == "file" and path:sub(1, #prefix) == prefix then
                local leaf = path:sub(#prefix + 1)
                if not leaf:find("\\", 1, true) then
                    table.insert(result, leaf)
                end
            end
        end
        return result
    end,
    FilePathListDirs = function(dir)
        if failListDir and dir:lower():find(failListDir:lower(), 1, true) then
            return nil, 5
        end
        local result = {}
        local prefix = dir .. "\\"
        for path, kind in pairs(fs) do
            if kind == "dir" and path:sub(1, #prefix) == prefix then
                local leaf = path:sub(#prefix + 1)
                if not leaf:find("\\", 1, true) then
                    table.insert(result, leaf)
                end
            end
        end
        return result
    end,
    HostVMSubvmNames = function(path, fragment)
        if not fragment then
            assert(path == ROOT .. "\\TaijiHost6\\keelhost.xml", "unexpected main config path: " .. tostring(path))
            return names.site
        end
        return names[path:sub(#directory + 2)]
    end,
    HostVMPyVmPaths = function(path)
        return pyVmPaths[path] or {}
    end,
    FileReadText = function(path)
        if failRead and path:lower():find(failRead:lower(), 1, true) then
            return nil, failReadCode or 5
        end
        if fileText[path] ~= nil then return fileText[path], 0 end
        return nil, 2
    end,
    FilePathCreateDirectory = function(path)
        if fs[path] or markerFailure then return false end
        fs[path] = "dir"
        return true
    end,
    FilePathMkdir = function(path)
        fs[path] = "dir"
        return true
    end,
    FilePathCopy = function(source, destination, failIfExists)
        assert(failIfExists == true)
        if fs[destination] then return false, 80 end
        if destination:find(failCopy or "NEVER_MATCH", 1, true) then
            if partial then fs[destination] = "file" end
            return false, copyError or 5
        end
        fs[destination] = "file"
        if fileText[source] ~= nil then fileText[destination] = fileText[source] end
        table.insert(copied, source .. " -> " .. destination)
        return true, 0
    end,
    FilePathMove = function(source, destination)
        if failMove and source:find(failMove, 1, true) then return false, 5 end
        if fs[source] == nil then return false, 2 end
        fs[destination] = fs[source]
        fs[source] = nil
        local srcPrefix = source .. "\\"
        local dstPrefix = destination .. "\\"
        local children = {}
        for k, v in pairs(fs) do
            if k:sub(1, #srcPrefix) == srcPrefix then
                children[k] = v
            end
        end
        for k, v in pairs(children) do
            fs[dstPrefix .. k:sub(#srcPrefix + 1)] = v
            fs[k] = nil
        end
        table.insert(moved, source .. " -> " .. destination)
        return true, 0
    end,
    FilePathDelete = function(path)
        if failDelete and path:find(failDelete, 1, true) then return false end
        fs[path] = nil
        local prefix = path .. "\\"
        for k in pairs(fs) do
            if k:sub(1, #prefix) == prefix then fs[k] = nil end
        end
        return true
    end,
    LogPrint = function(...) table.insert(logs, table.concat({...})) end,
}
ErrorHint = function() end
assert(loadfile("projects/TaijiMPC6/Install/Install.lua"))()
ResetInstallPath(ROOT)
local function reset()
    fs, fileText, pyVmPaths, copied, moved, logs, registry = {}, {}, {}, {}, {}, {}, {}
    names = {site = {}, ["100-ident.xml.template"] = {"ident"}, ["120-hostpy.xml.template"] = {"hostpy"}}
    for _, name in ipairs({"100-ident.xml.template", "120-hostpy.xml.template"}) do
        fs[directory .. "\\" .. name] = "file"
    end
    failCopy, failDelete, failMove, failRead, failListDir, partial, copyError, listError, markerFailure =
        nil, nil, nil, nil, nil, nil, nil, nil, nil
    failReadCode, failProbe, regFail, procModulePath, hideExists, captures = nil, nil, nil, nil, nil, {}
    hostVersion = {exit = 0, output = "3.26.12.2\r\n"}
end
local function logged(text)
    for _, line in ipairs(logs) do
        if line:find(text, 1, true) then return true end
    end
    return false
end
local count = 0
local function check(expected, copies)
    assert(InstallHostFragments() == expected, "case " .. count)
    assert(#copied == copies, "copy count " .. count .. " (got " .. #copied .. ", want " .. copies .. ")")
    count = count + 1
end
reset(); check(true, 2); assert(not fs[pending])
for _, xml in ipairs({"site.XML", "200-other.xml", "100-ident.xml"}) do
    reset(); fs[directory .. "\\" .. xml] = "file"; check(true, 0)
end
reset(); names.site = {"hostpy"}; check(true, 1); assert(not fs[directory .. "\\120-hostpy.xml"])
reset(); names.site = {"hostpy", "ident"}; check(true, 0)
reset(); names["120-hostpy.xml.template"] = {"hostpy", "other"}; names.site = {"hostpy"}; check(false, 0)
reset(); names.site = nil; check(false, 0)
reset(); names["100-ident.xml.template"] = nil; check(false, 0)
reset(); names["120-hostpy.xml.template"] = {"ident"}; check(false, 0)
reset(); fs = {}; check(false, 0)
reset(); listError = true; check(false, 0)
reset(); markerFailure = true; check(false, 0)
reset(); failCopy = "120-hostpy.xml"; partial = true; check(false, 1)
assert(not fs[pending] and not fs[directory .. "\\100-ident.xml"] and not fs[directory .. "\\120-hostpy.xml"])
failCopy = nil; copied = {}; check(true, 2)
reset(); failCopy = "120-hostpy.xml"; partial = true; failDelete = "100-ident.xml"; check(false, 1)
assert(fs[pending]); copied = {}; check(false, 0)
reset(); failCopy = "120-hostpy.xml"; partial = true; failDelete = "120-hostpy.xml"; check(false, 1)
assert(fs[pending]); copied = {}; check(false, 0)
reset(); failDelete = ".keelhost-fragments.pending"; check(false, 2)
copied = {}; check(false, 0)
reset(); fs[pending] = "dir"; check(false, 0)
reset(); fs[legacyPending] = "dir"; check(false, 0)
for _, code in ipairs({80, 183}) do
    reset(); failCopy = "120-hostpy.xml"; partial = true; copyError = code; check(false, 1)
    assert(fs[directory .. "\\120-hostpy.xml"] and fs[pending])
    copied = {}; check(false, 0)
end

-- Legacy HostVM\hostvm.d\ migration on first upgrade: migrates *.xml (not *.template), removes
-- .keelhost-migration.pending on success, and skips templates.
reset()
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\100-ident.xml"] = "file"
fs[legacyHostvmD .. "\\200-site.xml"] = "file"
fs[legacyHostvmD .. "\\100-ident.xml.template"] = "file"
check(true, 2)
assert(fs[directory .. "\\100-ident.xml"] == "file" and fs[directory .. "\\200-site.xml"] == "file")
assert(not fs[migrationPending], "migration pending marker removed after success")
assert(not fs[directory .. "\\120-hostpy.xml"], "templates skipped once legacy fragments migrated")

-- R1-04: Atomic migration retry with .keelhost-migration.pending. When the 2nd fragment fails to
-- copy, migration aborts and keeps .keelhost-migration.pending; retrying resumes and copies the
-- missing 2nd fragment even though the 1st .xml is already present in keelhost.d\.
reset()
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\100-ident.xml"] = "file"
fs[legacyHostvmD .. "\\200-site.xml"] = "file"
failCopy = "200-site.xml"
partial = true
check(false, 1)
assert(fs[directory .. "\\100-ident.xml"] == "file" and not fs[directory .. "\\200-site.xml"])
assert(fs[migrationPending] == "dir", "migration pending marker preserved on mid-migration failure")
-- Retry succeeds and completes the remaining fragment, then clears the marker.
failCopy = nil
copied = {}
check(true, 1)
assert(fs[directory .. "\\100-ident.xml"] == "file" and fs[directory .. "\\200-site.xml"] == "file")
assert(not fs[migrationPending], "migration pending marker cleared on retry completion")

-- R1-03 + R2-03: Migrated fragment referencing relative vmtype="py" scripts copies missing entry
-- scripts AND sibling helper modules (*.py / *.ptl, e.g. py_file_monitor.py, mcp_launcher.py) from
-- HostVM\ to TaijiHost6\ (preserving scripts already shipped in TaijiHost6\, skipping forbidden legacy
-- names and traversal paths, and recording a visible migration notice for pyhostvm imports).
reset()
_migrationNotices = {}
fs[ROOT .. "\\HostVM"] = "dir"
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\200-custom.xml"] = "file"
fs[ROOT .. "\\HostVM\\start_custom.py"] = "file"
fileText[ROOT .. "\\HostVM\\start_custom.py"] = "import pyhostvm\nimport py_file_monitor\nimport mcp_launcher\n"
fs[ROOT .. "\\HostVM\\py_file_monitor.py"] = "file"
fileText[ROOT .. "\\HostVM\\py_file_monitor.py"] = "def start_monitoring(): pass\n"
fs[ROOT .. "\\HostVM\\mcp_launcher.py"] = "file"
fileText[ROOT .. "\\HostVM\\mcp_launcher.py"] = "def launch(): pass\n"
fs[ROOT .. "\\HostVM\\helper.ptl"] = "file"
fs[ROOT .. "\\HostVM\\pyhostvm_shim.py"] = "file"   -- forbidden legacy name, must NOT copy
fs[ROOT .. "\\HostVM\\scripts"] = "dir"
fs[ROOT .. "\\HostVM\\scripts\\worker.py"] = "file"
fileText[ROOT .. "\\HostVM\\scripts\\worker.py"] = "import pykeelhost\n"
fs[ROOT .. "\\HostVM\\scripts\\worker_util.py"] = "file"
fs[ROOT .. "\\HostVM\\start_hostpy.py"] = "file"
fs[ROOT .. "\\TaijiHost6\\start_hostpy.py"] = "file"  -- already shipped in TaijiHost6\
pyVmPaths[directory .. "\\200-custom.xml"] = {
    "start_custom.py",
    "scripts/worker.py",
    "start_hostpy.py",
    "../escape.py",
    "C:\\Abs\\tool.py",
}
-- 1 fragment + start_custom.py + scripts\worker.py + scripts\worker_util.py + py_file_monitor.py + mcp_launcher.py + helper.ptl = 7
check(true, 7)
assert(fs[ROOT .. "\\TaijiHost6\\start_custom.py"] == "file")
assert(fs[ROOT .. "\\TaijiHost6\\py_file_monitor.py"] == "file", "R2-03: sibling py_file_monitor.py migrated")
assert(fs[ROOT .. "\\TaijiHost6\\mcp_launcher.py"] == "file", "R2-03: sibling mcp_launcher.py migrated")
assert(fs[ROOT .. "\\TaijiHost6\\helper.ptl"] == "file", "R2-03: sibling .ptl migrated")
assert(fs[ROOT .. "\\TaijiHost6\\scripts\\worker.py"] == "file")
assert(fs[ROOT .. "\\TaijiHost6\\scripts\\worker_util.py"] == "file", "R2-03: subdir companion script migrated")
assert(not fs[ROOT .. "\\TaijiHost6\\pyhostvm_shim.py"], "R2-03: forbidden legacy script name skipped")
assert(not fs[ROOT .. "\\escape.py"], "relative traversal vmpath must not be copied")
assert(logged("still imports 'pyhostvm'"), "warning logged for custom script importing pyhostvm")
assert(#_migrationNotices >= 1 and _migrationNotices[1]:find("start_custom.py", 1, true),
       "R2-03: visible migration notice recorded for pyhostvm import")

-- Priority: HostVM\keelhost.d\ wins over HostVM\hostvm.d\ on same filename.
reset()
fs[legacyKeelhostD] = "dir"
fs[legacyKeelhostD .. "\\100-ident.xml"] = "file"
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\100-ident.xml"] = "file"
fs[legacyHostvmD .. "\\200-extra.xml"] = "file"
check(true, 2)
assert(copied[1] == legacyKeelhostD .. "\\100-ident.xml -> " .. directory .. "\\100-ident.xml")
assert(copied[2] == legacyHostvmD .. "\\200-extra.xml -> " .. directory .. "\\200-extra.xml")

-- Completed migration idempotency: once .keelhost-migration.pending is gone and TaijiHost6\keelhost.d\
-- already has .xml, legacy HostVM\hostvm.d\ is NOT re-migrated (user deletions are respected).
reset()
fs[directory .. "\\200-site.xml"] = "file"
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\100-old.xml"] = "file"
check(true, 0)
assert(not fs[directory .. "\\100-old.xml"])

-- Stray TaijiHost6\hostvm.d\ is migrated (without overwriting existing files) and moved to a safe
-- backup name (R1-07) so TaijiHost.exe starts without discarding non-migrated site files.
reset()
fs[directory .. "\\100-ident.xml"] = "file"
fs[strayHostvmD] = "dir"
fs[strayHostvmD .. "\\100-ident.xml"] = "file"
fs[strayHostvmD .. "\\200-stray.xml"] = "file"
fs[strayHostvmD .. "\\notes.txt"] = "file"
check(true, 1)
assert(fs[directory .. "\\200-stray.xml"] == "file" and not fs[strayHostvmD])
assert(fs[backupHostvmD] == "dir" and fs[backupHostvmD .. "\\notes.txt"] == "file", "stray hostvm.d backed up safely")

-- Failure moving stray TaijiHost6\hostvm.d\ fails setup rather than leaving TaijiHost6 unable to start.
reset()
fs[strayHostvmD] = "dir"
failMove = strayHostvmD
check(false, 0)

----------------------------------------------------------------------------------------------------
-- Missing-module fragment guard: scans TaijiHost6\modules\*\module.xml (+ built-in lua), disables
-- migrated fragments whose vmtype is absent from installed modules as `<name>.disabled`, emits
-- concise localized migration notices, and preserves custom modules on re-install.
----------------------------------------------------------------------------------------------------
local modulesDir = ROOT .. "\\TaijiHost6\\modules"
local function installDefaultModules()
    fs[modulesDir] = "dir"
    for _, mod in ipairs({
        {"ident", '<module name="ident" version="0.1"><library windows="kh_ident.dll"/><vmtype name="ident"/><requires name="py"/></module>'},
        {"KeelTask", '<module name="KeelTask" version="0.1"><library windows="kh_keeltask.dll"/><vmtype name="KeelTask"/></module>'},
        {"py", '<module name="py" version="3.26.12.2"><library windows="kh_py.dll"/><vmtype name="py"/></module>'},
        {"TaijiMPC", '<module name="TaijiMPC" version="0.1"><library windows="kh_taijimpc.dll"/><vmtype name="TaijiMPC"/><requires name="py"/></module>'},
    }) do
        fs[modulesDir .. "\\" .. mod[1]] = "dir"
        fs[modulesDir .. "\\" .. mod[1] .. "\\module.xml"] = "file"
        fileText[modulesDir .. "\\" .. mod[1] .. "\\module.xml"] = mod[2]
    end
end

-- 1. First-time legacy migration: valid ident/py/TaijiMPC/KeelTask/lua fragments migrate active;
--    missing-module fragments (SoftSensor, FrontSensor, KeelBase, KeelSim, rto) become .disabled
--    and record one concise Chinese migration notice.
reset()
_migrationNotices = {}
installDefaultModules()
fs[legacyHostvmD] = "dir"
local validFragments = {
    ["100-tjsysid.xml"] = '<hostvm_fragment><subvm_info vmtype="ident" vmname="ident" vmpath="_ident"/></hostvm_fragment>',
    ["110-tjmpc5.xml"]  = '<hostvm_fragment><subvm_info vmtype="py" vmname="main" vmpath="start_tjmpc5.py"/></hostvm_fragment>',
    ["130-mpc.xml"]     = '<hostvm_fragment><subvm_info vmtype="TaijiMPC" vmname="mpc1" vmpath=""/></hostvm_fragment>',
    ["140-task.xml"]    = '<hostvm_fragment><subvm_info vmtype="KeelTask" vmname="task1" vmpath=""/></hostvm_fragment>',
    ["150-lua.xml"]     = '<hostvm_fragment><subvm_info vmtype="lua" vmname="lua1" vmpath="app.lua"/></hostvm_fragment>',
}
local missingFragments = {
    ["200-frontsensor.xml"] = '<hostvm_fragment><subvm_info vmtype="SoftSensor" vmname="frontsensor" vmport="22610"/></hostvm_fragment>',
    ["210-keelbase.xml"]    = '<hostvm_fragment><subvm_info vmtype="KeelBase" vmname="kbase01"/></hostvm_fragment>',
    ["220-rto.xml"]         = '<hostvm_fragment><subvm_info vmtype="rto" vmname="rto01"/></hostvm_fragment>',
}
for k, v in pairs(validFragments) do
    fs[legacyHostvmD .. "\\" .. k] = "file"
    fileText[legacyHostvmD .. "\\" .. k] = v
end
for k, v in pairs(missingFragments) do
    fs[legacyHostvmD .. "\\" .. k] = "file"
    fileText[legacyHostvmD .. "\\" .. k] = v
end
check(true, 8)  -- 5 active .xml + 3 .disabled backups
for k in pairs(validFragments) do
    assert(fs[directory .. "\\" .. k] == "file", "valid fragment migrated active: " .. k)
    assert(not fs[directory .. "\\" .. k .. ".disabled"], "valid fragment not disabled: " .. k)
end
for k in pairs(missingFragments) do
    assert(not fs[directory .. "\\" .. k], "missing-module fragment must not be active .xml: " .. k)
    assert(fs[directory .. "\\" .. k .. ".disabled"] == "file", "missing-module fragment backed up as .disabled: " .. k)
end
assert(#_migrationNotices == 1, "single aggregated notice for disabled fragments")
assert(_migrationNotices[1]:find("200-frontsensor.xml", 1, true)
       and _migrationNotices[1]:find("210-keelbase.xml", 1, true)
       and _migrationNotices[1]:find("220-rto.xml", 1, true),
       "notice lists all disabled fragments: " .. tostring(_migrationNotices[1]))
assert(logged("missing module for vmtype: SoftSensor"), "install log names missing vmtype")

-- 2. Comments, single-quoted attributes, multi-subvm mixed XML, and case-sensitivity boundaries.
reset()
_migrationNotices = {}
installDefaultModules()
fs[legacyHostvmD] = "dir"
-- Commented-out SoftSensor + active single-quoted ident -> allowed!
fs[legacyHostvmD .. "\\201-commented.xml"] = "file"
fileText[legacyHostvmD .. "\\201-commented.xml"] =
    "\239\187\191<hostvm_fragment><!-- <subvm_info vmtype='SoftSensor' vmname='old'/> --><subvm_info vmtype='ident' vmname='id1'/></hostvm_fragment>"
-- Multi-subvm mixed fragment (valid ident + missing SoftSensor) -> disabled!
fs[legacyHostvmD .. "\\202-mixed.xml"] = "file"
fileText[legacyHostvmD .. "\\202-mixed.xml"] =
    '<hostvm_fragment><subvm_info vmtype="ident" vmname="id2"/><subvm_info vmtype="SoftSensor" vmname="fs2"/></hostvm_fragment>'
-- Case-sensitivity boundary: "taijimpc" does NOT match installed "TaijiMPC" -> disabled!
fs[legacyHostvmD .. "\\203-wrongcase.xml"] = "file"
fileText[legacyHostvmD .. "\\203-wrongcase.xml"] =
    '<hostvm_fragment><subvm_info vmtype="taijimpc" vmname="mpc_badcase"/></hostvm_fragment>'
check(true, 3)
assert(fs[directory .. "\\201-commented.xml"] == "file", "commented-out missing vmtype ignored and single quotes parsed")
assert(not fs[directory .. "\\202-mixed.xml"] and fs[directory .. "\\202-mixed.xml.disabled"] == "file",
       "mixed fragment with one missing vmtype disabled")
assert(not fs[directory .. "\\203-wrongcase.xml"] and fs[directory .. "\\203-wrongcase.xml.disabled"] == "file",
       "vmtype matching is case-sensitive like TaijiHost6 ModuleRegistry")

-- 3. Already-upgraded machine re-install: leftover migrated fragment disabled in-place, while
--    manually installed extension module (in modules\) and manually created custom fragment
--    (absent from legacy HostVM\) are both preserved untouched.
reset()
_migrationNotices = {}
installDefaultModules()
fs[modulesDir .. "\\CustomMod"] = "dir"
fs[modulesDir .. "\\CustomMod\\module.xml"] = "file"
fileText[modulesDir .. "\\CustomMod\\module.xml"] =
    '<module name="CustomMod" version="1.0"><library windows="kh_custom.dll"/><vmtype name="CustomMod"/></module>'
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\200-frontsensor.xml"] = "file"
fs[directory .. "\\100-tjsysid.xml"] = "file"
fileText[directory .. "\\100-tjsysid.xml"] = '<hostvm_fragment><subvm_info vmtype="ident" vmname="ident"/></hostvm_fragment>'
fs[directory .. "\\200-frontsensor.xml"] = "file"
fileText[directory .. "\\200-frontsensor.xml"] = '<hostvm_fragment><subvm_info vmtype="SoftSensor" vmname="frontsensor"/></hostvm_fragment>'
fs[directory .. "\\210-custom-mod.xml"] = "file"
fileText[directory .. "\\210-custom-mod.xml"] = '<hostvm_fragment><subvm_info vmtype="CustomMod" vmname="c1"/></hostvm_fragment>'
fs[directory .. "\\220-manual-extpath.xml"] = "file"
fileText[directory .. "\\220-manual-extpath.xml"] = '<hostvm_fragment><subvm_info vmtype="ExternalPathMod" vmname="e1"/></hostvm_fragment>'
check(true, 0)
assert(fs[directory .. "\\100-tjsysid.xml"] == "file", "valid active fragment kept")
assert(not fs[directory .. "\\200-frontsensor.xml"] and fs[directory .. "\\200-frontsensor.xml.disabled"] == "file",
       "leftover migrated missing-module fragment disabled in-place")
assert(fs[directory .. "\\210-custom-mod.xml"] == "file", "custom module in modules\\ kept active")
assert(fs[directory .. "\\220-manual-extpath.xml"] == "file", "manual fragment absent from legacy HostVM\\ left untouched")
assert(#_migrationNotices == 1 and _migrationNotices[1]:find("200-frontsensor.xml", 1, true),
       "notice reports disabled leftover migrated fragment")

-- 4. External module pinned via <module_info path="..."> in keelhost.xml is recognized as installed.
reset()
_migrationNotices = {}
installDefaultModules()
fs[ROOT .. "\\TaijiHost6\\keelhost.xml"] = "file"
fileText[ROOT .. "\\TaijiHost6\\keelhost.xml"] =
    '<hostvm_server><module_info name="SiteMod" path="../SiteMod"/></hostvm_server>'
fs[ROOT .. "\\SiteMod\\module.xml"] = "file"
fileText[ROOT .. "\\SiteMod\\module.xml"] =
    '<module name="SiteMod" version="1.0"><library windows="kh_site.dll"/><vmtype name="SiteMod"/></module>'
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\200-sitemod.xml"] = "file"
fileText[legacyHostvmD .. "\\200-sitemod.xml"] =
    '<hostvm_fragment><subvm_info vmtype="SiteMod" vmname="site1"/></hostvm_fragment>'
check(true, 1)
assert(fs[directory .. "\\200-sitemod.xml"] == "file" and #_migrationNotices == 0,
       "pinned module_info vmtype recognized and migrated active")

-- 5. Stray TaijiHost6\hostvm.d\ missing-module fragment is disabled as .disabled instead of active.
reset()
_migrationNotices = {}
installDefaultModules()
fs[directory .. "\\100-ident.xml"] = "file"
fileText[directory .. "\\100-ident.xml"] = '<hostvm_fragment><subvm_info vmtype="ident" vmname="ident"/></hostvm_fragment>'
fs[strayHostvmD] = "dir"
fs[strayHostvmD .. "\\200-frontsensor.xml"] = "file"
fileText[strayHostvmD .. "\\200-frontsensor.xml"] = '<hostvm_fragment><subvm_info vmtype="FrontSensor" vmname="frontsensor"/></hostvm_fragment>'
check(true, 1)
assert(not fs[directory .. "\\200-frontsensor.xml"] and fs[directory .. "\\200-frontsensor.xml.disabled"] == "file",
       "stray hostvm.d missing-module fragment backed up as .disabled")

-- 6. Atomic retry when backing up a disabled fragment fails mid-migration.
reset()
_migrationNotices = {}
installDefaultModules()
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\200-frontsensor.xml"] = "file"
fileText[legacyHostvmD .. "\\200-frontsensor.xml"] = '<hostvm_fragment><subvm_info vmtype="SoftSensor" vmname="frontsensor"/></hostvm_fragment>'
failCopy = "200-frontsensor.xml.disabled"
partial = true
check(false, 0)
assert(fs[migrationPending] == "dir", "migration pending marker retained on disabled backup copy error")
failCopy = nil
copied = {}
check(true, 1)
assert(not fs[migrationPending] and fs[directory .. "\\200-frontsensor.xml.disabled"] == "file",
       "retry completes disabled fragment backup and clears pending marker")

----------------------------------------------------------------------------------------------------
-- PR #35 Round 1 review fixes (P1 #1, P1 #2, P2 #3, P2 #4, P2 #5)
----------------------------------------------------------------------------------------------------

-- P1 #1a: Re-install where vmtype "SiteMod" is provided ONLY via service ImagePath `--module-dir`
-- (and legacy HostVM\hostvm.d\ also has a same-named 200-sitemod.xml) MUST preserve active XML!
reset()
_migrationNotices = {}
installDefaultModules()
local svcModDir = "D:\\Site Extensions\\Mods"
fs[svcModDir] = "dir"
fs[svcModDir .. "\\SiteMod"] = "dir"
fs[svcModDir .. "\\SiteMod\\module.xml"] = "file"
fileText[svcModDir .. "\\SiteMod\\module.xml"] =
    '<module name="SiteMod" version="1.0"><library windows="kh_site.dll"/><vmtype name="SiteMod"/></module>'
registry["system\\currentcontrolset\\services\\taijihost6"] = {
    imagepath = '"' .. ROOT .. '\\TaijiHost6\\TaijiHost.exe" --module-dir "' .. svcModDir .. '" daemon TaijiHost6',
}
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\200-sitemod.xml"] = "file"
fs[directory .. "\\200-sitemod.xml"] = "file"
fileText[directory .. "\\200-sitemod.xml"] =
    '<hostvm_fragment><subvm_info vmtype="SiteMod" vmname="site1"/></hostvm_fragment>'
check(true, 0)
assert(fs[directory .. "\\200-sitemod.xml"] == "file" and not fs[directory .. "\\200-sitemod.xml.disabled"],
       "P1 #1: re-install keeps active fragment whose vmtype comes only from service --module-dir")
assert(#_migrationNotices == 0, "P1 #1: no disabled notice when service --module-dir provides vmtype")

-- P1 #1b: Same-name re-install where vmtype is provided ONLY via system KEELHOST_MODULE_PATH
-- (registry) OR process KEELHOST_MODULE_PATH (os.getenv), plus `--module-dir=<dir>` syntax.
reset()
_migrationNotices = {}
installDefaultModules()
local envModDir = "D:\\EnvMods"
fs[envModDir] = "dir"
fs[envModDir .. "\\EnvMod"] = "dir"
fs[envModDir .. "\\EnvMod\\module.xml"] = "file"
fileText[envModDir .. "\\EnvMod\\module.xml"] =
    '<module name="EnvMod" version="1.0"><library windows="kh_env.dll"/><vmtype name="EnvMod"/></module>'
registry["system\\currentcontrolset\\control\\session manager\\environment"] = {
    keelhost_module_path = envModDir,
}
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\200-envmod.xml"] = "file"
fs[directory .. "\\200-envmod.xml"] = "file"
fileText[directory .. "\\200-envmod.xml"] =
    '<hostvm_fragment><subvm_info vmtype="EnvMod" vmname="e1"/></hostvm_fragment>'
check(true, 0)
assert(fs[directory .. "\\200-envmod.xml"] == "file" and not fs[directory .. "\\200-envmod.xml.disabled"],
       "P1 #1: system registry KEELHOST_MODULE_PATH vmtype preserved on same-name re-install")

do
    local origGetenv = os.getenv
    os.getenv = function(k)
        if k == "KEELHOST_MODULE_PATH" then return "D:\\ProcEnvMods" end
        return origGetenv(k)
    end
    reset()
    _migrationNotices = {}
    installDefaultModules()
    fs["D:\\ProcEnvMods"] = "dir"
    fs["D:\\ProcEnvMods\\ProcMod"] = "dir"
    fs["D:\\ProcEnvMods\\ProcMod\\module.xml"] = "file"
    fileText["D:\\ProcEnvMods\\ProcMod\\module.xml"] =
        '<module name="ProcMod" version="1.0"><library windows="kh_proc.dll"/><vmtype name="ProcMod"/></module>'
    fs[legacyHostvmD] = "dir"
    fs[legacyHostvmD .. "\\200-procmod.xml"] = "file"
    fs[directory .. "\\200-procmod.xml"] = "file"
    fileText[directory .. "\\200-procmod.xml"] =
        '<hostvm_fragment><subvm_info vmtype="ProcMod" vmname="p1"/></hostvm_fragment>'
    check(true, 0)
    os.getenv = origGetenv
    assert(fs[directory .. "\\200-procmod.xml"] == "file" and not fs[directory .. "\\200-procmod.xml.disabled"],
           "P1 #1: process env KEELHOST_MODULE_PATH vmtype preserved on same-name re-install")
end

-- P1 #1c: Fail-safe when service exists but ImagePath is unreadable, OR when --module-dir points
-- to an inaccessible directory: existing keelhost.d fragments MUST be conservatively preserved!
reset()
_migrationNotices = {}
installDefaultModules()
registry["system\\currentcontrolset\\services\\taijihost6"] = {}  -- key exists, ImagePath unreadable
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\200-sitemod.xml"] = "file"
fs[directory .. "\\200-sitemod.xml"] = "file"
fileText[directory .. "\\200-sitemod.xml"] =
    '<hostvm_fragment><subvm_info vmtype="SiteMod" vmname="site1"/></hostvm_fragment>'
check(true, 0)
assert(fs[directory .. "\\200-sitemod.xml"] == "file" and not fs[directory .. "\\200-sitemod.xml.disabled"],
       "P1 #1: unreadable service ImagePath fails safe and preserves existing fragment")
assert(logged("ImagePath"), "P1 #1: unreadable service ImagePath logged as warning")

reset()
_migrationNotices = {}
installDefaultModules()
registry["system\\currentcontrolset\\services\\taijihost6"] = {
    imagepath = '"' .. ROOT .. '\\TaijiHost6\\TaijiHost.exe" --module-dir=Z:\\OfflineModules daemon TaijiHost6',
}
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\200-sitemod.xml"] = "file"
fs[directory .. "\\200-sitemod.xml"] = "file"
fileText[directory .. "\\200-sitemod.xml"] =
    '<hostvm_fragment><subvm_info vmtype="SiteMod" vmname="site1"/></hostvm_fragment>'
check(true, 0)
assert(fs[directory .. "\\200-sitemod.xml"] == "file" and not fs[directory .. "\\200-sitemod.xml.disabled"],
       "P1 #1: inaccessible --module-dir directory fails safe and preserves existing fragment")
assert(logged("Z:\\OfflineModules"), "P1 #1: inaccessible --module-dir path logged as warning")

-- P1 #2a: Explicit <module_info name="SoftSensor" enable="0"/> disables default module even when
-- TaijiHost6\modules\SoftSensor\module.xml exists on disk; built-in lua can also be disabled.
reset()
_migrationNotices = {}
installDefaultModules()
fs[modulesDir .. "\\SoftSensor"] = "dir"
fs[modulesDir .. "\\SoftSensor\\module.xml"] = "file"
fileText[modulesDir .. "\\SoftSensor\\module.xml"] =
    '<module name="SoftSensor" version="1.0"><library windows="kh_ss.dll"/><vmtype name="SoftSensor"/></module>'
fs[ROOT .. "\\TaijiHost6\\keelhost.xml"] = "file"
fileText[ROOT .. "\\TaijiHost6\\keelhost.xml"] =
    '<hostvm_server><module_info name="SoftSensor" enable="0"/><module_info name="lua" enable="0"/></hostvm_server>'
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\200-frontsensor.xml"] = "file"
fileText[legacyHostvmD .. "\\200-frontsensor.xml"] =
    '<hostvm_fragment><subvm_info vmtype="SoftSensor" vmname="fs1"/></hostvm_fragment>'
fs[legacyHostvmD .. "\\201-lua.xml"] = "file"
fileText[legacyHostvmD .. "\\201-lua.xml"] =
    '<hostvm_fragment><subvm_info vmtype="lua" vmname="l1"/></hostvm_fragment>'
fs[legacyHostvmD .. "\\100-ident.xml"] = "file"
fileText[legacyHostvmD .. "\\100-ident.xml"] =
    '<hostvm_fragment><subvm_info vmtype="ident" vmname="id1"/></hostvm_fragment>'
check(true, 3)
assert(not fs[directory .. "\\200-frontsensor.xml"] and fs[directory .. "\\200-frontsensor.xml.disabled"] == "file",
       "P1 #2: explicitly disabled default module vmtype is excluded and fragment disabled")
assert(not fs[directory .. "\\201-lua.xml"] and fs[directory .. "\\201-lua.xml.disabled"] == "file",
       "P1 #2: explicitly disabled built-in lua is excluded and fragment disabled")
assert(fs[directory .. "\\100-ident.xml"] == "file", "P1 #2: non-disabled ident module stays active")

-- P1 #2b: Pinned <module_info name="ExtMod" path="../PinnedExtMod"/> overrides same-named default
-- module in TaijiHost6\modules\ExtMod\; vmtypes unique to the shadowed default module MUST NOT leak!
reset()
_migrationNotices = {}
installDefaultModules()
fs[modulesDir .. "\\ExtMod"] = "dir"
fs[modulesDir .. "\\ExtMod\\module.xml"] = "file"
fileText[modulesDir .. "\\ExtMod\\module.xml"] =
    '<module name="ExtMod" version="1.0"><library windows="kh_ext.dll"/><vmtype name="ExtNew"/><vmtype name="ExtLegacy"/></module>'
fs[ROOT .. "\\PinnedExtMod"] = "dir"
fs[ROOT .. "\\PinnedExtMod\\module.xml"] = "file"
fileText[ROOT .. "\\PinnedExtMod\\module.xml"] =
    '<module name="ExtMod" version="2.0"><library windows="kh_ext2.dll"/><vmtype name="ExtNew"/></module>'
fs[ROOT .. "\\TaijiHost6\\keelhost.xml"] = "file"
fileText[ROOT .. "\\TaijiHost6\\keelhost.xml"] =
    '<hostvm_server><module_info name="ExtMod" path="../PinnedExtMod"/></hostvm_server>'
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\210-extnew.xml"] = "file"
fileText[legacyHostvmD .. "\\210-extnew.xml"] =
    '<hostvm_fragment><subvm_info vmtype="ExtNew" vmname="n1"/></hostvm_fragment>'
fs[legacyHostvmD .. "\\211-extlegacy.xml"] = "file"
fileText[legacyHostvmD .. "\\211-extlegacy.xml"] =
    '<hostvm_fragment><subvm_info vmtype="ExtLegacy" vmname="o1"/></hostvm_fragment>'
check(true, 2)
assert(fs[directory .. "\\210-extnew.xml"] == "file",
       "P1 #2: pinned module vmtype ExtNew remains active")
assert(not fs[directory .. "\\211-extlegacy.xml"] and fs[directory .. "\\211-extlegacy.xml.disabled"] == "file",
       "P1 #2: old vmtype ExtLegacy unique to shadowed default module is NOT retained")

-- P1 #2c: Higher-priority --module-dir (prepend order: second --module-dir beats first, both beat
-- default modules\) shadows same-named module without leaking shadowed vmtypes.
reset()
_migrationNotices = {}
installDefaultModules()
fs[modulesDir .. "\\ExtMod"] = "dir"
fs[modulesDir .. "\\ExtMod\\module.xml"] = "file"
fileText[modulesDir .. "\\ExtMod\\module.xml"] =
    '<module name="ExtMod" version="1.0"><library windows="kh_ext.dll"/><vmtype name="ExtV1"/></module>'
fs["D:\\ModDir1"] = "dir"
fs["D:\\ModDir1\\ExtMod"] = "dir"
fs["D:\\ModDir1\\ExtMod\\module.xml"] = "file"
fileText["D:\\ModDir1\\ExtMod\\module.xml"] =
    '<module name="ExtMod" version="2.0"><library windows="kh_ext2.dll"/><vmtype name="ExtV2"/></module>'
fs["D:\\ModDir2"] = "dir"
fs["D:\\ModDir2\\ExtMod"] = "dir"
fs["D:\\ModDir2\\ExtMod\\module.xml"] = "file"
fileText["D:\\ModDir2\\ExtMod\\module.xml"] =
    '<module name="ExtMod" version="3.0"><library windows="kh_ext3.dll"/><vmtype name="ExtV3"/></module>'
registry["system\\currentcontrolset\\services\\taijihost6"] = {
    imagepath = '"' .. ROOT .. '\\TaijiHost6\\TaijiHost.exe" --module-dir D:\\ModDir1 --module-dir=D:\\ModDir2 daemon TaijiHost6',
}
local vtSet, scanOk, scanStatus = CollectInstalledHostVmTypes(ROOT .. "\\TaijiHost6")
assert(scanOk == true and scanStatus == "complete", "P1 #2c: prepend-order scan complete")
assert(vtSet["ExtV3"] == true and not vtSet["ExtV2"] and not vtSet["ExtV1"],
       "P1 #2c: last --module-dir prepended first wins over earlier --module-dir and default modules\\")

-- P2 #3: Rigorous lexical XML parser tests: '>' inside quoted attribute, single-quoted attribute
-- containing vmtype="...", entities, multi-line tags, CDATA, comments, multi-vmtype manifests,
-- attribute name boundaries, and empty/missing vmtype attributes.
do
    -- Exact reviewer counterexample 1: '>' inside vmname must NOT truncate tag before vmtype!
    local vts1 = ExtractFragmentVmTypes('<hostvm_fragment><subvm_info vmname="a>b" vmtype="SoftSensor"/></hostvm_fragment>')
    assert(#vts1 == 1 and vts1[1] == "SoftSensor", "P2 #3: attribute containing '>' parsed accurately")

    -- Exact reviewer counterexample 2: single-quoted vmpath containing vmtype="SoftSensor" must NOT fool parser!
    local vts2 = ExtractFragmentVmTypes([[<hostvm_fragment><subvm_info vmpath='vmtype="SoftSensor"' vmtype='lua'/></hostvm_fragment>]])
    assert(#vts2 == 1 and vts2[1] == "lua", "P2 #3: single-quoted attribute containing vmtype=\"...\" ignored")

    -- Double-quoted attribute containing single-quoted vmtype='...'
    local vts3 = ExtractFragmentVmTypes([[<hostvm_fragment><subvm_info vmpath="vmtype='SoftSensor'" vmtype="ident"/></hostvm_fragment>]])
    assert(#vts3 == 1 and vts3[1] == "ident", "P2 #3: double-quoted attribute containing vmtype='...' ignored")

    -- XML entities (named, decimal, hex, and non-double-unescaping &amp;gt;)
    local vts4 = ExtractFragmentVmTypes(
        '<hostvm_fragment>'
        .. '<subvm_info vmname="a&gt;b" vmtype="Soft&amp;Sensor"/>'
        .. '<subvm_info vmname="n2" vmtype="&#83;oft&#x32;"/>'
        .. '<subvm_info vmname="n3" vmtype="Keep&amp;gt;Lit"/>'
        .. '</hostvm_fragment>')
    assert(#vts4 == 3 and vts4[1] == "Soft&Sensor" and vts4[2] == "Soft2" and vts4[3] == "Keep&gt;Lit",
           "P2 #3: XML entity decoding (named/dec/hex/single-pass): " .. table.concat(vts4, ","))

    -- Multi-line tag, whitespace around '=', comments, CDATA, attribute name boundaries, empty/missing vmtype
    local vts5 = ExtractFragmentVmTypes(
        '\239\187\191<?xml version="1.0" encoding="utf-8"?>\n'
        .. '<hostvm_fragment>\n'
        .. '  <!-- <subvm_info vmtype="CommentedBad"/> -->\n'
        .. '  <![CDATA[<subvm_info vmtype="CdataBad"/>]]>\n'
        .. '  <subvm_info\n'
        .. '      my_vmtype="WrongPrefix"\n'
        .. '      vmname = "line1 > line2"\n'
        .. '      vmtype = "MultiLineType"\n'
        .. '  />\n'
        .. '  <subvm_info vmname="empty_vt" vmtype=""/>\n'
        .. '  <subvm_info vmname="missing_vt"/>\n'
        .. '</hostvm_fragment>\n')
    assert(#vts5 == 1 and vts5[1] == "MultiLineType",
           "P2 #3: multi-line, CDATA, comments, attr boundary, empty/missing vmtype")

    -- Multi-vmtype manifest with entities, single quotes, '>' in attr, CDATA, and multi-line tags
    local manifest, merr = ParseModuleManifest(
        '<module\n  name="MultiMod"\n  desc="a>b"\n  version=\'1.0\'>\n'
        .. '  <!-- <vmtype name="IgnoredComment"/> -->\n'
        .. '  <![CDATA[<vmtype name="IgnoredCdata"/>]]>\n'
        .. '  <library windows="kh_multi.dll"/>\n'
        .. '  <vmtype desc=\'name="Fake"\' name=\'TypeA\'/>\n'
        .. '  <vmtype name="Type&amp;B"/>\n'
        .. '  <vmtype name=""/>\n'
        .. '  <vmtype/>\n'
        .. '</module>')
    assert(manifest ~= nil and merr == nil and manifest.name == "MultiMod", "P2 #3: multi-vmtype manifest parsed")
    assert(#manifest.vmtypes == 2 and manifest.vmtypes[1] == "TypeA" and manifest.vmtypes[2] == "Type&B",
           "P2 #3: multi-vmtype manifest extracted exact active types")

    -- End-to-end fragment guard with both exact reviewer counterexamples
    reset()
    _migrationNotices = {}
    installDefaultModules()
    fs[legacyHostvmD] = "dir"
    fs[legacyHostvmD .. "\\200-gt-attr.xml"] = "file"
    fileText[legacyHostvmD .. "\\200-gt-attr.xml"] =
        '<hostvm_fragment><subvm_info vmname="a>b" vmtype="SoftSensor"/></hostvm_fragment>'
    fs[legacyHostvmD .. "\\201-quoted-trap.xml"] = "file"
    fileText[legacyHostvmD .. "\\201-quoted-trap.xml"] =
        [[<hostvm_fragment><subvm_info vmpath='vmtype="SoftSensor"' vmtype='lua'/></hostvm_fragment>]]
    check(true, 2)
    assert(not fs[directory .. "\\200-gt-attr.xml"] and fs[directory .. "\\200-gt-attr.xml.disabled"] == "file",
           "P2 #3 e2e: vmname='a>b' with missing SoftSensor properly disabled")
    assert(fs[directory .. "\\201-quoted-trap.xml"] == "file" and not fs[directory .. "\\201-quoted-trap.xml.disabled"],
           "P2 #3 e2e: vmpath='vmtype=\"SoftSensor\"' with vmtype='lua' kept active")
end

-- P2 #4a: Partial manifest read failure (ident readable, SoftSensor\module.xml unreadable) MUST
-- be treated as partial_failure (NOT missing module) and conservatively preserve fragments!
reset()
_migrationNotices = {}
installDefaultModules()
fs[modulesDir .. "\\SoftSensor"] = "dir"
fs[modulesDir .. "\\SoftSensor\\module.xml"] = "file"
fileText[modulesDir .. "\\SoftSensor\\module.xml"] =
    '<module name="SoftSensor"><library windows="kh_ss.dll"/><vmtype name="SoftSensor"/></module>'
failRead = "SoftSensor\\module.xml"
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\200-frontsensor.xml"] = "file"
fs[directory .. "\\200-frontsensor.xml"] = "file"
fileText[directory .. "\\200-frontsensor.xml"] =
    '<hostvm_fragment><subvm_info vmtype="SoftSensor" vmname="fs1"/></hostvm_fragment>'
local _, p4aOk, p4aStatus, p4aErrs = CollectInstalledHostVmTypes(ROOT .. "\\TaijiHost6")
assert(p4aOk == false and p4aStatus == "partial_failure" and #p4aErrs == 1
       and p4aErrs[1]:find("SoftSensor\\module.xml", 1, true),
       "P2 #4a: partial manifest read failure reports partial_failure with path")
check(true, 0)
assert(fs[directory .. "\\200-frontsensor.xml"] == "file" and not fs[directory .. "\\200-frontsensor.xml.disabled"],
       "P2 #4a: partial manifest read failure preserves existing active fragment")
assert(logged("SoftSensor\\module.xml"), "P2 #4a: logs unreadable manifest path")

-- P2 #4b: Custom module_dir enumeration failure while default modules\ succeeds MUST be treated
-- as partial_failure and conservatively preserve fragments!
reset()
_migrationNotices = {}
installDefaultModules()
local customDir = "D:\\CustomMods"
fs[customDir] = "dir"
fs[ROOT .. "\\TaijiHost6\\keelhost.xml"] = "file"
fileText[ROOT .. "\\TaijiHost6\\keelhost.xml"] =
    '<hostvm_server><hostvm_info module_dir="' .. customDir .. '"/></hostvm_server>'
failListDir = customDir
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\200-custom.xml"] = "file"
fs[directory .. "\\200-custom.xml"] = "file"
fileText[directory .. "\\200-custom.xml"] =
    '<hostvm_fragment><subvm_info vmtype="CustomOnly" vmname="c1"/></hostvm_fragment>'
local _, p4bOk, p4bStatus, p4bErrs = CollectInstalledHostVmTypes(ROOT .. "\\TaijiHost6")
assert(p4bOk == false and p4bStatus == "partial_failure" and #p4bErrs == 1
       and p4bErrs[1]:find(customDir, 1, true),
       "P2 #4b: directory enumeration failure reports partial_failure with path")
check(true, 0)
assert(fs[directory .. "\\200-custom.xml"] == "file" and not fs[directory .. "\\200-custom.xml.disabled"],
       "P2 #4b: directory enumeration failure preserves existing active fragment")
assert(logged(customDir), "P2 #4b: logs failed module directory path")

-- P2 #5: Stray TaijiHost6\hostvm.d\ ONLY (no existing active XML in keelhost.d\, no legacy HostVM\
-- sources, no pending marker) containing a missing-module fragment falls through to template init
-- AND MUST still emit the disabled-fragment notice on both #selected > 0 and #selected == 0 exits!
reset()
_migrationNotices = {}
installDefaultModules()
fs[strayHostvmD] = "dir"
fs[strayHostvmD .. "\\200-frontsensor.xml"] = "file"
fileText[strayHostvmD .. "\\200-frontsensor.xml"] =
    '<hostvm_fragment><subvm_info vmtype="FrontSensor" vmname="frontsensor"/></hostvm_fragment>'
check(true, 3)  -- 1 .disabled from stray + 2 template copies (100-ident.xml, 120-hostpy.xml)
assert(not fs[directory .. "\\200-frontsensor.xml"] and fs[directory .. "\\200-frontsensor.xml.disabled"] == "file",
       "P2 #5a: stray-only missing-module fragment backed up as .disabled")
assert(fs[directory .. "\\100-ident.xml"] == "file" and fs[directory .. "\\120-hostpy.xml"] == "file",
       "P2 #5a: default templates still initialized cleanly")
assert(#_migrationNotices == 1 and _migrationNotices[1]:find("200-frontsensor.xml", 1, true),
       "P2 #5a: notice emitted on template-copy exit path: " .. tostring(_migrationNotices[1]))

reset()
_migrationNotices = {}
installDefaultModules()
names.site = {"ident", "hostpy"}  -- #selected == 0 exit path!
fs[strayHostvmD] = "dir"
fs[strayHostvmD .. "\\200-frontsensor.xml"] = "file"
fileText[strayHostvmD .. "\\200-frontsensor.xml"] =
    '<hostvm_fragment><subvm_info vmtype="FrontSensor" vmname="frontsensor"/></hostvm_fragment>'
check(true, 1)  -- 1 .disabled from stray, 0 templates selected
assert(#_migrationNotices == 1 and _migrationNotices[1]:find("200-frontsensor.xml", 1, true),
       "P2 #5b: notice emitted on #selected == 0 exit path: " .. tostring(_migrationNotices[1]))

----------------------------------------------------------------------------------------------------
-- PR #35 Round 2 review fixes (P1 #1, P1 #2, P2 #3, P2 #4, P2 #5, P2 #6)
----------------------------------------------------------------------------------------------------
local hostvmSvcKey = "system\\currentcontrolset\\services\\taijihost6"
local sysEnvKey = "system\\currentcontrolset\\control\\session manager\\environment"
local keelhostExePath = ROOT .. "\\TaijiHost6\\TaijiHost.exe"
local siteConfigPath = ROOT .. "\\TaijiHost6\\keelhost.xml"
local function addModule(dir, folder, xml)
    fs[dir] = "dir"
    fs[dir .. "\\" .. folder] = "dir"
    fs[dir .. "\\" .. folder .. "\\module.xml"] = "file"
    fileText[dir .. "\\" .. folder .. "\\module.xml"] = xml
end
local function moduleXml(name, vmtypes, extra)
    local parts = {'<module name="' .. name .. '" version="1.0"' .. (extra or "") .. '><library windows="kh_' .. name:lower() .. '.dll"/>'}
    for _, vt in ipairs(vmtypes) do table.insert(parts, '<vmtype name="' .. vt .. '"/>') end
    table.insert(parts, "</module>")
    return table.concat(parts)
end
-- An active keelhost.d fragment; `legacy` also lists it in HostVM\hostvm.d\ (migrated earlier).
local function activeFragment(name, vmtype, legacy)
    fs[directory .. "\\" .. name] = "file"
    fileText[directory .. "\\" .. name] =
        '<hostvm_fragment><subvm_info vmtype="' .. vmtype .. '" vmname="v_' .. name .. '"/></hostvm_fragment>'
    if legacy then
        fs[legacyHostvmD] = "dir"
        fs[legacyHostvmD .. "\\" .. name] = "file"
    end
end
local function isActive(name)
    return fs[directory .. "\\" .. name] == "file" and not fs[directory .. "\\" .. name .. ".disabled"]
end
local function isDisabled(name)
    return not fs[directory .. "\\" .. name] and fs[directory .. "\\" .. name .. ".disabled"] == "file"
end
local function scan()
    return CollectInstalledHostVmTypes(ROOT .. "\\TaijiHost6")
end
local function anyError(errs, text)
    for _, e in ipairs(errs) do
        if e:find(text, 1, true) then return true end
    end
    return false
end
local function serviceImage(exe, moduleArgsText)
    return '"' .. exe .. '"' .. (moduleArgsText and (" " .. moduleArgsText) or "") .. " daemon TaijiHost6"
end

-- R2 P1 #1a (reviewer's case): nothing sets KEELHOST_MODULE_PATH for the service (no system value,
-- no service Environment, no --module-dir). TaijiHost6\modules\Ext provides Old. This installer runs
-- with KEELHOST_MODULE_PATH=D:\New, where a module of the same name Ext provides only Site. The
-- service still loads the default Ext: the Old fragment stays active and the difference is logged.
reset()
_migrationNotices = {}
installDefaultModules()
addModule(modulesDir, "Ext", moduleXml("Ext", {"Old"}))
addModule("D:\\New", "Ext", moduleXml("Ext", {"Site"}))
procModulePath = "D:\\New"
activeFragment("200-old.xml", "Old", true)
activeFragment("210-site.xml", "Site", true)
activeFragment("220-gone.xml", "Gone", true)
do
    local vt, ok, status, errs, details = scan()
    assert(ok == true and status == "complete", "R2 P1 #1a: scan complete: " .. tostring(status) .. " " .. table.concat(errs, "; "))
    assert(vt.Old and vt.Site and not vt.Gone, "R2 P1 #1a: vmtypes either environment provides count, no other")
    assert(details.envMismatch and details.envMismatch.process == "D:\\New" and details.envMismatch.service == "",
           "R2 P1 #1a: environment difference reported")
end
check(true, 0)
assert(isActive("200-old.xml"), "R2 P1 #1a: fragment the service's default Ext serves stays active")
assert(isActive("210-site.xml"), "R2 P1 #1a: fragment served under this installer's environment is kept too")
assert(isDisabled("220-gone.xml"), "R2 P1 #1a: a vmtype neither environment provides is still disabled")
assert(logged("WARNING: this installer's KEELHOST_MODULE_PATH (\"D:\\New\") differs"), "R2 P1 #1a: warning logged")
assert(logged("vmtype Site is provided only through this installer's KEELHOST_MODULE_PATH"),
       "R2 P1 #1a: vmtype only the installer's environment provides is named")

-- R2 P1 #1b: the service's own Environment (REG_MULTI_SZ) wins over the system value, whatever case
-- the name has; this installer's environment agreeing with the service, nothing else is evaluated.
reset()
_migrationNotices = {}
installDefaultModules()
addModule("D:\\SysMods", "SysMod", moduleXml("SysMod", {"SysOnly"}))
addModule("D:\\SvcMods", "SvcMod", moduleXml("SvcMod", {"SvcOnly"}))
registry[sysEnvKey] = {keelhost_module_path = "D:\\SysMods"}
registry[hostvmSvcKey] = {
    imagepath = serviceImage(ROOT .. "\\HostVM\\HostVM.exe"),
    environment = {kind = "multi_sz", value = {"OTHER=1", "Keelhost_Module_Path=D:\\SvcMods"}},
}
procModulePath = "d:\\svcmods"
activeFragment("200-sys.xml", "SysOnly", true)
activeFragment("210-svc.xml", "SvcOnly", true)
do
    local vt, ok, status, errs, details = scan()
    assert(ok and status == "complete" and vt.SvcOnly and not vt.SysOnly and details.envMismatch == nil,
           "R2 P1 #1b: service Environment replaces the system value: " .. table.concat(errs, "; "))
end
check(true, 0)
assert(isDisabled("200-sys.xml") and isActive("210-svc.xml"), "R2 P1 #1b: fragments follow the service's environment")

-- R2 P1 #1c: a global <env_var name="KEELHOST_MODULE_PATH"> of keelhost.xml replaces the service's
-- value and its --module-dir (onDaemonStart applies it before loading modules); this installer's
-- environment no longer matters then.
reset()
_migrationNotices = {}
installDefaultModules()
addModule("D:\\ArgMods", "ArgMod", moduleXml("ArgMod", {"ArgOnly"}))
addModule("D:\\SiteEnv", "SiteEnvMod", moduleXml("SiteEnvMod", {"SiteEnvOnly"}))
addModule("D:\\Other", "OtherMod", moduleXml("OtherMod", {"OtherOnly"}))
registry[hostvmSvcKey] = {imagepath = serviceImage(keelhostExePath, "--module-dir D:\\ArgMods")}
fs[siteConfigPath] = "file"
fileText[siteConfigPath] = '<hostvm_server><env_var name="keelhost_module_path" value="D:\\SiteEnv"/></hostvm_server>'
procModulePath = "D:\\Other"
do
    local vt, ok, status, errs, details = scan()
    assert(ok and status == "complete" and vt.SiteEnvOnly and not vt.ArgOnly and not vt.OtherOnly
           and details.envMismatch == nil, "R2 P1 #1c: keelhost.xml <env_var> decides: " .. table.concat(errs, "; "))
end

-- R2 P1 #1d: what the service gets that this installer cannot settle makes the scan incomplete and
-- keeps every fragment: a registry value it cannot read (not "not found"), %VAR% the service
-- control manager would expand in its own environment, an unexpected type, a duplicate, blanks.
for _, case in ipairs({
    {"service Environment REG_SZ", function()
        registry[hostvmSvcKey] = {imagepath = serviceImage(keelhostExePath),
                                  environment = {kind = "sz", value = "KEELHOST_MODULE_PATH=D:\\X"}}
    end, "not REG_MULTI_SZ"},
    {"service Environment sets it twice", function()
        registry[hostvmSvcKey] = {imagepath = serviceImage(keelhostExePath),
                                  environment = {kind = "multi_sz", value = {"KEELHOST_MODULE_PATH=D:\\X", "keelhost_module_path=D:\\Y"}}}
    end, "2 times"},
    {"service Environment unreadable", function()
        registry[hostvmSvcKey] = {imagepath = serviceImage(keelhostExePath)}
        regFail = {[hostvmSvcKey .. "|environment"] = 5}
    end, "cannot read the Environment"},
    {"service ImagePath unreadable", function()
        registry[hostvmSvcKey] = {imagepath = serviceImage(keelhostExePath)}
        regFail = {[hostvmSvcKey .. "|imagepath"] = 5}
    end, "error 5 reading the value"},
    {"system value REG_EXPAND_SZ with %VAR%", function()
        registry[sysEnvKey] = {keelhost_module_path = {kind = "expand_sz", value = "%SITE%\\Mods"}}
    end, "REG_EXPAND_SZ with %VAR%"},
    {"system value unreadable", function()
        registry[sysEnvKey] = {}
        regFail = {[sysEnvKey .. "|keelhost_module_path"] = 5}
    end, "cannot read the system KEELHOST_MODULE_PATH"},
    {"system value REG_DWORD", function()
        registry[sysEnvKey] = {keelhost_module_path = 7}
    end, "is dword, not a string"},
    {"--module-dir with %VAR%", function()
        registry[hostvmSvcKey] = {imagepath = serviceImage(keelhostExePath, '--module-dir "%SITE%\\Mods"')}
    end, "holds %VAR%"},
    {"entry with a leading blank", function()
        registry[sysEnvKey] = {keelhost_module_path = "D:\\Mods; D:\\More"}
        procModulePath = "D:\\Mods; D:\\More"
    end, "leading or trailing blanks"},
}) do
    reset()
    _migrationNotices = {}
    installDefaultModules()
    activeFragment("220-gone.xml", "Gone", true)
    case[2]()
    local _, ok, status, errs = scan()
    assert(ok == false and status == "partial_failure" and anyError(errs, case[3]),
           "R2 P1 #1d: " .. case[1] .. ": " .. tostring(status) .. " " .. table.concat(errs, "; "))
    check(true, 0)
    assert(isActive("220-gone.xml"), "R2 P1 #1d: " .. case[1] .. " keeps fragments")
end

-- R2 P1 #2: module_registry.cpp ParseHostVersion, exactly.
assert(ParseHostVersion("3.26.12.2") == 0x031A0C02 and ParseHostVersion("2.26.45.0") == 0x021A2D00,
       "R2 P1 #2: version packed a byte a field")
assert(ParseHostVersion("1.2.3.4.") == 0x01020304, "R2 P1 #2: a trailing '.' ends the last field (std::getline)")
for _, bad in ipairs({"", "3.26.12", "3.26.12.2.1", "3.26.12.2..", "256.0.0.0", "0001.2.3.4", "3..12.2",
                      ".3.26.12", "3.26.12.x", "3.26.12.+2", " 3.26.12.2", "3.26.12.2 "}) do
    assert(ParseHostVersion(bad) == nil, "R2 P1 #2: not a host version: '" .. bad .. "'")
end

-- R2 P1 #2a (reviewer's case): a higher-priority module needing a newer host (min_host="99.1.1.1",
-- through --module-dir) is left out without taking its name: the compatible TaijiHost6\modules\Ext
-- still provides Ext. A vmtype only the incompatible one has is not provided (TaijiHost6 leaves it out).
reset()
_migrationNotices = {}
installDefaultModules()
addModule(modulesDir, "Ext", moduleXml("Ext", {"Ext"}))
addModule("D:\\SiteMods", "Ext", moduleXml("Ext", {"Ext", "ExtNext"}, ' min_host="99.1.1.1"'))
registry[hostvmSvcKey] = {imagepath = serviceImage(keelhostExePath, "--module-dir D:\\SiteMods")}
activeFragment("200-ext.xml", "Ext", true)
activeFragment("210-extnext.xml", "ExtNext", true)
do
    local vt, ok, status, errs, details = scan()
    assert(ok and status == "complete" and vt.Ext and not vt.ExtNext, "R2 P1 #2a: " .. table.concat(errs, "; "))
    assert(details.hostVersion == "3.26.12.2" and #details.incompatible == 1
           and details.incompatible[1]:find("min_host 99.1.1.1, KeelHost 3.26.12.2", 1, true),
           "R2 P1 #2a: incompatible candidate reported")
    assert(captures[1] == '"' .. keelhostExePath .. '" version', "R2 P1 #2a: host version asked from the installed TaijiHost.exe")
end
check(true, 0)
assert(isActive("200-ext.xml"), "R2 P1 #2a: compatible default Ext keeps the Ext fragment active")
assert(isDisabled("210-extnext.xml"), "R2 P1 #2a: vmtype only the incompatible module provides is missing")
assert(logged("needs a newer host"), "R2 P1 #2a: incompatible module logged")

-- R2 P1 #2b: same layout, min_host equal to the host version: the --module-dir copy wins.
reset()
installDefaultModules()
addModule(modulesDir, "Ext", moduleXml("Ext", {"Ext"}))
addModule("D:\\SiteMods", "Ext", moduleXml("Ext", {"Ext", "ExtNext"}, ' min_host="3.26.12.2"'))
registry[hostvmSvcKey] = {imagepath = serviceImage(keelhostExePath, "--module-dir D:\\SiteMods")}
do
    local vt, ok = scan()
    assert(ok and vt.Ext and vt.ExtNext, "R2 P1 #2b: min_host == host version is compatible")
end

-- R2 P1 #2c: a pinned <module_info path> whose module needs a newer host blocks the module name
-- (blockIdentity): the default copy does not take over, and a fragment using the blocked vmtype is
-- left as it is (a site configuration error, logged) rather than disabled.
reset()
_migrationNotices = {}
installDefaultModules()
addModule(modulesDir, "Ext", moduleXml("Ext", {"Ext"}))
fs["D:\\PinExt"] = "dir"
fs["D:\\PinExt\\module.xml"] = "file"
fileText["D:\\PinExt\\module.xml"] = moduleXml("Ext", {"Ext"}, ' min_host="99.1.1.1"')
fs[siteConfigPath] = "file"
fileText[siteConfigPath] = '<hostvm_server><module_info name="Ext" path="D:\\PinExt"/></hostvm_server>'
activeFragment("200-ext.xml", "Ext", true)
activeFragment("220-gone.xml", "Gone", true)
do
    local vt, ok, status, errs, details = scan()
    assert(ok and not vt.Ext and details.blocked.Ext and details.blocked.Ext:find("needs a newer host", 1, true),
           "R2 P1 #2c: pinned incompatible module blocks its vmtypes: " .. table.concat(errs, "; "))
end
check(true, 0)
assert(isActive("200-ext.xml"), "R2 P1 #2c: fragment of a blocked vmtype left untouched")
assert(isDisabled("220-gone.xml"), "R2 P1 #2c: really missing vmtype still disabled")
assert(logged("which KeelHost blocks"), "R2 P1 #2c: blocked vmtype logged")

-- R2 P1 #2d: a host version this installer cannot determine, or a manifest version attribute
-- TaijiHost6 would refuse, makes the scan incomplete: fragments are kept.
for _, case in ipairs({
    {"TaijiHost.exe cannot run", function() hostVersion = {err = 2} end, "cannot run"},
    {"no TaijiHost.exe", function() hostVersion = nil end, "cannot find"},
    {"exit code 1", function() hostVersion = {exit = 1, output = "3.26.12.2"} end, "exited 1"},
    {"not a version", function() hostVersion = {exit = 0, output = "TaijiHost6 3.26\r\n"} end, "not a version"},
    -- R3 P2 #4: output that may be incomplete is no version, even when what was read looks like one.
    {"output truncated", function() hostVersion = {exit = 0, output = "3.26.12.2", truncated = true} end,
     "truncated true"},
    {"pipe read failed", function() hostVersion = {exit = 0, output = "3.26.12.2", readError = 5} end,
     "read error 5"},
    {"pipe held open past the deadline", function() hostVersion = {exit = 0, output = "3.26.12.2", timedOut = true} end,
     "timed out true"},
    {"min_host malformed", function() addModule(modulesDir, "Ext", moduleXml("Ext", {"Ext"}, ' min_host="3.26"')) end,
     'min_host "3.26" is not a version'},
    {"library not a plain file name", function()
        addModule(modulesDir, "Ext", '<module name="Ext"><library windows="..\\kh_ext.dll"/><vmtype name="Ext"/></module>')
    end, "not a plain file name"},
    {"worker launcher outside the module", function()
        addModule(modulesDir, "Ext", '<module name="Ext"><library windows="kh_ext.dll"/><worker_launcher windows="..\\w.exe"/><vmtype name="Ext"/></module>')
    end, "relative .exe path"},
    {"enable not a number", function()
        fs[siteConfigPath] = "file"
        fileText[siteConfigPath] = '<hostvm_server><module_info name="Ext" enable="no"/></hostvm_server>'
    end, 'enable="no"'},
}) do
    reset()
    _migrationNotices = {}
    installDefaultModules()
    activeFragment("220-gone.xml", "Gone", true)
    case[2]()
    local _, ok, status, errs = scan()
    assert(ok == false and status == "partial_failure" and anyError(errs, case[3]),
           "R2 P1 #2d: " .. case[1] .. ": " .. tostring(status) .. " " .. table.concat(errs, "; "))
    check(true, 0)
    assert(isActive("220-gone.xml"), "R2 P1 #2d: " .. case[1] .. " keeps fragments")
end
do
    local m = ParseModuleManifest('<module name="W"><library windows="kh_w.dll"/><worker_launcher windows="bin\\Worker.EXE"/><vmtype name="W"/></module>')
    assert(m and m.workerLauncher == "bin\\Worker.EXE" and m.minHost == 0, "R2 P1 #2: valid worker launcher accepted")
    for _, bad in ipairs({"w.exe ", "bin\\con.exe", "bin\\\\w.exe", ".exe", "w.dll", "a:b.exe", "bin\\w?.exe", "COM1 .x\\w.exe"}) do
        local m2 = ParseModuleManifest('<module name="W"><library windows="kh_w.dll"/><worker_launcher windows="' .. bad .. '"/></module>')
        assert(m2 == nil, "R2 P1 #2: worker launcher refused like TaijiHost6: " .. bad)
    end
    assert(ParseModuleManifest('<module name="W"><library windows="kh_w.dll"/><worker_launcher windows="a.exe"/><worker_launcher windows="b.exe"/></module>') == nil,
           "R2 P1 #2: duplicate worker launcher refused")
    local last = ParseModuleManifest('<module name="W"><library windows="a.dll"/><library windows="b.dll"/></module>')
    assert(last and last.library == "b.dll", "R2 P1 #2: last <library> wins")
end

-- R2 P2 #3: "not there" (ERROR_FILE_NOT_FOUND / ERROR_PATH_NOT_FOUND) told apart from "cannot read"
-- for module.xml, keelhost.xml, the default modules directory and extension directories.
for _, case in ipairs({
    {"module.xml access denied", function() failRead = "ident\\module.xml" end, "ident\\module.xml (error 5)"},
    {"keelhost.xml access denied", function()
        fs[siteConfigPath] = "file"
        fileText[siteConfigPath] = "<hostvm_server/>"
        failRead = "TaijiHost6\\keelhost.xml"
    end, "keelhost.xml (error 5)"},
    {"default modules directory access denied", function() failProbe = modulesDir end, "cannot query module search directory"},
    {"extension directory access denied", function()
        addModule("D:\\ExtMods", "SiteMod", moduleXml("SiteMod", {"SiteMod"}))
        registry[hostvmSvcKey] = {imagepath = serviceImage(keelhostExePath, "--module-dir D:\\ExtMods")}
        failProbe = "D:\\ExtMods"
    end, "D:\\ExtMods (error 5)"},
    {"extension directory missing", function()
        registry[hostvmSvcKey] = {imagepath = serviceImage(keelhostExePath, '--module-dir "D:\\Gone Mods"')}
    end, "inaccessible module search directory: D:\\Gone Mods"},
}) do
    reset()
    _migrationNotices = {}
    installDefaultModules()
    activeFragment("220-gone.xml", "Gone", true)
    case[2]()
    local _, ok, status, errs = scan()
    assert(ok == false and status == "partial_failure" and anyError(errs, case[3]),
           "R2 P2 #3: " .. case[1] .. ": " .. tostring(status) .. " " .. table.concat(errs, "; "))
    check(true, 0)
    assert(isActive("220-gone.xml"), "R2 P2 #3: " .. case[1] .. " keeps fragments")
end
for _, code in ipairs({2, 3}) do
    -- module.xml really not there: that subdirectory holds no module (TaijiHost6 skips it too).
    reset()
    installDefaultModules()
    fs[modulesDir .. "\\Empty"] = "dir"
    failRead = "Empty\\module.xml"
    failReadCode = code
    local vt, ok, status = scan()
    assert(ok and status == "complete" and vt.ident, "R2 P2 #3: module.xml error " .. code .. " means not there")
end
do
    -- keelhost.xml not there: no overrides; a FilePathExists that says no is not trusted for a
    -- manifest (read directly).
    reset()
    installDefaultModules()
    hideExists = "\\module.xml"
    local vt, ok, status = scan()
    assert(ok and status == "complete" and vt.ident and vt.py, "R2 P2 #3: manifests read directly, not after FilePathExists")
    -- default modules directory not there: nothing to scan, nothing is guessed.
    reset()
    local vt2, ok2, status2 = scan()
    assert(not ok2 and status2 == "unavailable" and vt2.lua, "R2 P2 #3: missing default modules directory is unavailable")
    -- the bridge without FilePathProbe: unavailable, fragments kept
    reset()
    installDefaultModules()
    local probe = installx.FilePathProbe
    installx.FilePathProbe = nil
    local _, ok3, status3 = scan()
    installx.FilePathProbe = probe
    assert(not ok3 and status3 == "unavailable", "R2 P2 #3: no FilePathProbe means unavailable")
    local capture = installx.ProcessCaptureOutput
    installx.ProcessCaptureOutput = nil
    local _, ok4, status4 = scan()
    installx.ProcessCaptureOutput = capture
    assert(not ok4 and status4 == "unavailable", "R2 P2 #3: no ProcessCaptureOutput means unavailable")
    -- the same problem met by both evaluations (service and installer environment) is reported once
    reset()
    installDefaultModules()
    addModule("D:\\New", "Ext", moduleXml("Ext", {"Site"}))
    procModulePath = "D:\\New"
    failRead = "ident\\module.xml"
    local _, ok5, status5, errs5 = scan()
    assert(not ok5 and status5 == "partial_failure" and #errs5 == 1, "R2 P2 #3: one error, once: " .. table.concat(errs5, "; "))
end

-- R2 P2 #4 (reviewer's case): resuming an interrupted migration, an active copy that already exists
-- is judged by what it says now. The legacy source references Gone, the site has since rewritten
-- the active copy to the built-in lua: it stays active. An active copy that cannot be read is left
-- as it is; one that now names a missing vmtype is disabled even though its source was valid.
reset()
_migrationNotices = {}
installDefaultModules()
fs[legacyHostvmD] = "dir"
fs[migrationPending] = "dir"
fs[legacyHostvmD .. "\\200-retry.xml"] = "file"
fileText[legacyHostvmD .. "\\200-retry.xml"] = '<hostvm_fragment><subvm_info vmtype="Gone" vmname="r1"/></hostvm_fragment>'
fs[directory .. "\\200-retry.xml"] = "file"
fileText[directory .. "\\200-retry.xml"] = '<hostvm_fragment><subvm_info vmtype="lua" vmname="r1" vmpath="app.lua"/></hostvm_fragment>'
fs[legacyHostvmD .. "\\210-broken.xml"] = "file"
fileText[legacyHostvmD .. "\\210-broken.xml"] = '<hostvm_fragment><subvm_info vmtype="Gone" vmname="b1"/></hostvm_fragment>'
fs[directory .. "\\210-broken.xml"] = "file"
fileText[directory .. "\\210-broken.xml"] = '<hostvm_fragment><subvm_info vmtype="Gone" vmname="b1"'
fs[legacyHostvmD .. "\\220-changed.xml"] = "file"
fileText[legacyHostvmD .. "\\220-changed.xml"] = '<hostvm_fragment><subvm_info vmtype="lua" vmname="c1"/></hostvm_fragment>'
activeFragment("220-changed.xml", "Gone")
fs[legacyHostvmD .. "\\230-new.xml"] = "file"
fileText[legacyHostvmD .. "\\230-new.xml"] = '<hostvm_fragment><subvm_info vmtype="Gone" vmname="n1"/></hostvm_fragment>'
check(true, 1)  -- only 230-new.xml.disabled is copied
assert(isActive("200-retry.xml"), "R2 P2 #4: active copy rewritten to lua kept on retry")
assert(fileText[directory .. "\\200-retry.xml"]:find('vmtype="lua"', 1, true), "R2 P2 #4: the site's edit is untouched")
assert(isActive("210-broken.xml"), "R2 P2 #4: active copy that cannot be parsed kept on retry")
assert(isDisabled("220-changed.xml"), "R2 P2 #4: active copy now naming a missing vmtype disabled")
assert(isDisabled("230-new.xml"), "R2 P2 #4: not yet migrated source judged by itself")
assert(not fs[migrationPending], "R2 P2 #4: retry completes the migration")
assert(#_migrationNotices == 1 and not _migrationNotices[1]:find("200-retry.xml", 1, true)
       and _migrationNotices[1]:find("220-changed.xml", 1, true), "R2 P2 #4: notice lists only disabled fragments")

-- R2 P2 #5: --module-dir arguments are quoted so CommandLineToArgvW gives each back unchanged
-- (blanks, a trailing backslash, quotes: no extra argument can be injected).
do
    -- An independent CommandLineToArgvW decoder (the post-2008 CRT rules).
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
    local tricky = {"D:\\Site Mods", "D:\\Site Mods\\", "D:\\Mods", "D:\\Mods\\\\", 'D:\\a"b c',
                    'D:\\x" daemon Evil --module-dir "C:\\y', "D:\\tab\there"}
    local cmd = HostServiceCommandLine("C:\\Taiji Control\\TaijiHost6\\TaijiHost.exe", "HostVM", tricky)
    local args = argv(cmd)
    assert(args[1] == "C:\\Taiji Control\\TaijiHost6\\TaijiHost.exe" and #args == 1 + 2 * #tricky + 2
           and args[#args - 1] == "daemon" and args[#args] == "HostVM", "R2 P2 #5: one argument per value: " .. cmd)
    for k, dir in ipairs(tricky) do
        assert(args[2 * k] == "--module-dir" and args[2 * k + 1] == dir, "R2 P2 #5: round trip of " .. dir)
    end
    local parsed = ExtractServiceModuleArgs(cmd)
    assert(#parsed == #tricky, "R2 P2 #5: scan reads back every value")
    for k, dir in ipairs(tricky) do assert(parsed[k] == dir, "R2 P2 #5: scan reads back " .. dir) end
    -- sc.exe's own argument: the whole binPath quoted once more round-trips too.
    local scArgs = argv("sc.exe config HostVM binPath= " .. QuoteWindowsArgument(cmd))
    assert(#scArgs == 5 and scArgs[5] == cmd, "R2 P2 #5: binPath is one sc.exe argument")
    assert(QuoteWindowsArgument('"C:\\K\\TaijiHost.exe" daemon TaijiHost6') == '"\\"C:\\K\\TaijiHost.exe\\" daemon TaijiHost6"',
           "R2 P2 #5: binPath without --module-dir quoted as before")
end

-- R3 P1 #1: the --module-dir arguments as the old ImagePath writes them are carried over unchanged
-- (%SITE% included, which the service control manager expands when it starts the service), and the
-- command line is checked before anything is written.
do
    local image = '"C:\\H\\HostVM.exe" --module-dir "%SITE%\\Mods" --module-dir=D:\\More --module-dir "" daemon TaijiHost6'
    local dirs, err, fragments = ExtractServiceModuleArgs(image)
    assert(dirs and #dirs == 2 and dirs[1] == "%SITE%\\Mods" and dirs[2] == "D:\\More", "R3 P1 #1: values: " .. tostring(err))
    assert(#fragments == 2 and fragments[1] == '--module-dir "%SITE%\\Mods"' and fragments[2] == "--module-dir=D:\\More",
           "R3 P1 #1: fragments as written")
    local exe = "C:\\Test path\\K\\TaijiHost.exe"
    local cmd = HostServiceCommandLine(exe, "TaijiHost6", dirs, fragments)
    assert(cmd == '"' .. exe .. '" --module-dir "%SITE%\\Mods" --module-dir=D:\\More daemon TaijiHost6', "R3 P1 #1: " .. cmd)
    assert(CheckHostBinPath(cmd, exe, "TaijiHost6", dirs) == true, "R3 P1 #1: carried-over command line accepted")
    assert(CheckHostBinPath('"' .. exe .. '" daemon TaijiHost6', exe, "TaijiHost6", {}) == true, "R3 P1 #1: no --module-dir accepted")
    local function refused(binPath, reason, binExe, wantDirs)
        local ok, why = CheckHostBinPath(binPath, binExe or exe, "TaijiHost6", wantDirs or dirs)
        assert(ok == false and tostring(why):find(reason, 1, true), "R3 P1 #1: refused (" .. reason .. "): " .. tostring(why))
    end
    refused('"' .. exe .. '" --module-dir "%SITE%\\Mo\1ds" --module-dir=D:\\More daemon TaijiHost6', "control character")
    refused('"' .. exe .. '" --module-dir "%SITE%\\Mods" --module-dir=D:\\More\n daemon TaijiHost6', "control character")
    refused('"' .. exe .. '" --module-dir "%SITE%\\Mods\255" --module-dir=D:\\More daemon TaijiHost6', "invalid UTF-8")
    refused('"C:\\%P%\\TaijiHost.exe" --module-dir "%SITE%\\Mods" --module-dir=D:\\More daemon TaijiHost6', "would expand",
            "C:\\%P%\\TaijiHost.exe")
    refused('"' .. exe .. '" --module-dir "%SITE%\\Mods" --module-dir=D:\\More --verbose daemon TaijiHost6', "unexpected argument")
    refused('"' .. exe .. '" --module-dir %SITE%\\Mods D:\\More daemon TaijiHost6', "unexpected argument")
    refused('"' .. exe .. '" --module-dir "%SITE%\\Mods daemon TaijiHost6', "unterminated quote")
    refused('"' .. exe .. '" --module-dir "%SITE%\\Mods" daemon TaijiHost6', "does not read back")
    refused('"' .. exe .. '" --module-dir "%SITE%\\Mods" --module-dir=D:\\More daemon HostVM', "daemon TaijiHost6")
    refused('"' .. exe .. '" --module-dir "%SITE%\\Mods" --module-dir=D:\\More', "daemon TaijiHost6")
end

-- R2 P2 #6 (reviewer's case): a DTD is not evaluated. TaijiHost6's Expat expands the internal entity
-- (&kind; is "lua"); this installer cannot tell, so the fragment is left as it is, never disabled.
do
    local doctypeFragment = '<?xml version="1.0" encoding="utf-8"?>\n'
        .. '<!DOCTYPE hostvm_fragment [<!ENTITY kind "lua">]>\n'
        .. '<hostvm_fragment><subvm_info vmtype="&kind;" vmname="d1"/></hostvm_fragment>'
    local vts, err = ExtractFragmentVmTypes(doctypeFragment)
    assert(vts == nil and err:find("^indeterminate: ") and err:find("<!DOCTYPE>", 1, true), "R2 P2 #6: DOCTYPE indeterminate")
    local vts2, err2 = ExtractFragmentVmTypes('<hostvm_fragment><subvm_info vmtype="&kind;"/></hostvm_fragment>')
    assert(vts2 == nil and err2:find("^indeterminate: ") and err2:find("&kind;", 1, true), "R2 P2 #6: undeclared entity indeterminate")
    local vts3, err3 = ExtractFragmentVmTypes('<hostvm_fragment>&ext;<subvm_info vmtype="lua"/></hostvm_fragment>')
    assert(vts3 == nil and err3:find("^indeterminate: "), "R2 P2 #6: entity in character data indeterminate")
    local m, merr = ParseModuleManifest('<!DOCTYPE module [<!ENTITY t "Ext">]><module name="Ext"><library windows="kh.dll"/><vmtype name="&t;"/></module>')
    assert(m == nil and merr:find("^indeterminate: "), "R2 P2 #6: module.xml DOCTYPE indeterminate")

    -- first-time migration: the fragment is migrated active, as it was in HostVM\.
    reset()
    _migrationNotices = {}
    installDefaultModules()
    fs[legacyHostvmD] = "dir"
    fs[legacyHostvmD .. "\\200-doctype.xml"] = "file"
    fileText[legacyHostvmD .. "\\200-doctype.xml"] = doctypeFragment
    fs[legacyHostvmD .. "\\210-entity.xml"] = "file"
    fileText[legacyHostvmD .. "\\210-entity.xml"] = '<hostvm_fragment><subvm_info vmtype="&kind;" vmname="e1"/></hostvm_fragment>'
    check(true, 2)
    assert(isActive("200-doctype.xml") and isActive("210-entity.xml") and #_migrationNotices == 0,
           "R2 P2 #6: fragments with a DTD or an entity are never disabled")
    assert(logged("cannot parse fragment") and logged("leaving fragment untouched"), "R2 P2 #6: logged")

    -- re-install: an active fragment with a DTD is left untouched.
    reset()
    _migrationNotices = {}
    installDefaultModules()
    activeFragment("200-doctype.xml", "Gone", true)
    fileText[directory .. "\\200-doctype.xml"] = doctypeFragment
    check(true, 0)
    assert(isActive("200-doctype.xml"), "R2 P2 #6: re-install keeps DTD fragment")

    -- module.xml with an internal entity: the scan cannot settle that module, so nothing is disabled.
    reset()
    _migrationNotices = {}
    installDefaultModules()
    addModule(modulesDir, "Ext", '<!DOCTYPE module [<!ENTITY t "Ext">]><module name="Ext"><library windows="kh.dll"/><vmtype name="&t;"/></module>')
    activeFragment("200-ext.xml", "Ext", true)
    local _, ok, status, errs = scan()
    assert(not ok and status == "partial_failure" and anyError(errs, "Ext\\module.xml") and anyError(errs, "indeterminate"),
           "R2 P2 #6: module.xml with an entity makes the scan incomplete: " .. table.concat(errs, "; "))
    check(true, 0)
    assert(isActive("200-ext.xml"), "R2 P2 #6: fragment of that module kept")
end

-- R2 P2 #6: the parser is as strict as Expat wherever that changes what an element says.
do
    local function rejects(xml, indeterminate, what)
        local el, err = ParseXmlElements(xml)
        assert(el == nil, "R2 P2 #6: refuses " .. what)
        assert((err:find("^indeterminate: ") ~= nil) == indeterminate, "R2 P2 #6: " .. what .. ": " .. err)
    end
    rejects('<a>&#x110000;</a>', false, "a character reference beyond U+10FFFF")
    rejects('<a v="&#X41;"/>', false, "&#X (uppercase x)")
    rejects('<a v="&#0;"/>', false, "&#0;")
    rejects('<a v="&;"/>', false, "an empty reference")
    rejects('<a v="a & b"/>', false, "a bare '&'")
    rejects('<a><!-- a -- b --></a>', false, "'--' in a comment")
    rejects('x<a/>', false, "text before the root")
    rejects('<a/><b/>', false, "two roots")
    rejects('<a/> <?xml version="1.0"?>', false, "a misplaced XML declaration")
    rejects('<a v="\255"/>', false, "a byte that is not UTF-8")
    rejects('<a v="\237\160\128"/>', false, "an encoded surrogate")
    rejects('<a v="\1"/>', false, "a control character")
    rejects('<a>]]></a>', false, "']]>' in character data")
    rejects('<![CDATA[x]]><a/>', false, "CDATA outside the root")
    rejects('<a v="1"v2="2"/>', false, "attributes without blank between")
    rejects('<?xml version="1.0" encoding="GBK"?><a/>', true, "a declared encoding other than UTF-8")
    rejects('<!ENTITY x "y"><a/>', false, "a markup declaration outside a DTD")
    local el = ParseXmlElements('<a v="x\r\ny\tz" w="x&#10;y" u="&#0065;&#x42;&amp;lt;"/>')
    assert(el and el[1].attrs.v == "x y z" and el[1].attrs.w == "x\ny" and el[1].attrs.u == "AB&lt;",
           "R2 P2 #6: attribute-value normalization and references as Expat applies them")
    assert(ParseXmlElements('<a>\228\184\173\230\150\135 &#x4E2D;</a>'), "R2 P2 #6: UTF-8 text and references accepted")
end

-- R3 P2 #2: the XML declaration is read as strictly as TaijiHost6's Expat reads it.
do
    local doc = '<a x="1"/>'
    for _, decl in ipairs({
        '<?xml version="1.0"?>', "<?xml version='1.1'?>", '<?xml version = "1.0" ?>',
        '<?xml version="1.0" encoding="UTF-8"?>', "<?xml version='1.0' encoding='us-ascii' standalone='no' ?>",
        '<?xml version="1.0"\r\n\tstandalone="yes"?>', '\239\187\191<?xml version="1.0" encoding="utf-8"?>',
    }) do
        local elements, err = ParseXmlElements(decl .. "\n" .. doc)
        assert(elements and elements[1].attrs.x == "1", "R3 P2 #2: declaration accepted: " .. decl .. " (" .. tostring(err) .. ")")
    end
    for _, case in ipairs({
        {"<?xml?>", "without version"},
        {"<?xml ?>", "does not start with version"},
        {'<?xml encoding="UTF-8"?>', "does not start with version"},
        {'<?xml version="2.0"?>', 'version "2.0" is not 1.x'},
        {'<?xml version="1."?>', "is not 1.x"},
        {'<?xml version="1.0\'?>', "does not start with version"},
        {'<?xml version=1.0?>', "does not start with version"},
        {'<?xml version="1.0"encoding="UTF-8"?>', "unexpected"},
        {'<?xml version="1.0" standalone="yes" encoding="UTF-8"?>', "unexpected"},
        {'<?xml version="1.0" foo="bar"?>', "unexpected"},
        {'<?xml version="1.0" encoding="8bit"?>', "is not an encoding name"},
        {'<?xml version="1.0" encoding=""?>', "is not an encoding name"},
        {'<?xml version="1.0" standalone="maybe"?>', "is not yes or no"},
        {'<?xml version="1.0" standalone="yes" x?>', "unexpected"},
        {'<?xml version="1.0"?' .. '?>', "unexpected"},
        {' <?xml version="1.0"?>', "not at the start"},
        {'<!-- c --><?xml version="1.0"?>', "not at the start"},
        {'<?XML version="1.0"?>', "not at the start"},
        {'<?xml-stylesheet"x"?>', "not followed by a blank"},
    }) do
        local elements, err = ParseXmlElements(case[1] .. doc)
        assert(elements == nil and tostring(err):find(case[2], 1, true) and not tostring(err):find("^indeterminate: "),
               "R3 P2 #2: declaration refused: " .. case[1] .. " -> " .. tostring(err))
    end
    local nested, nestedErr = ParseXmlElements('<?xml version="1.0"?><a><?xml version="1.0"?></a>')
    assert(nested == nil and nestedErr:find("not at the start", 1, true), "R3 P2 #2: a second declaration refused")
    local other, otherErr = ParseXmlElements('<?xml version="1.0" encoding="ISO-8859-1"?>' .. doc)
    assert(other == nil and otherErr:find("^indeterminate: ") and otherErr:find("ISO-8859-1", 1, true),
           "R3 P2 #2: another encoding is not evaluated: " .. tostring(otherErr))
    assert(ParseXmlElements('<?xml version="1.0"?><?pi data?>' .. doc), "R3 P2 #2: other processing instructions still accepted")
end

-- R3 P2 #2 (reviewer's case): in the directory the service's --module-dir puts first, a module.xml
-- of Ext that starts with "<?xml?>" and is otherwise valid (providing Site); TaijiHost6's Expat
-- refuses it at line 1 column 5, before it has read the module name, so the default Ext (Old)
-- registers. The scan is incomplete: the Old fragment stays active, and nothing is disabled.
reset()
_migrationNotices = {}
installDefaultModules()
addModule(modulesDir, "Ext", moduleXml("Ext", {"Old"}))
addModule("D:\\Prio", "Ext", "<?xml?>" .. moduleXml("Ext", {"Site"}))
registry[hostvmSvcKey] = {imagepath = serviceImage(ROOT .. "\\HostVM\\HostVM.exe", "--module-dir D:\\Prio")}
activeFragment("200-old.xml", "Old", true)
activeFragment("220-gone.xml", "Gone", true)
do
    local vt, ok, status, errs = scan()
    assert(ok == false and status == "partial_failure" and anyError(errs, "XML declaration without version")
           and not vt.Site, "R3 P2 #2: module.xml with <?xml?> makes the scan incomplete: " .. table.concat(errs, "; "))
end
check(true, 0)
assert(isActive("200-old.xml") and isActive("220-gone.xml"), "R3 P2 #2: no fragment disabled after a refused module.xml")

-- The same declaration in a fragment: the fragment cannot be read as TaijiHost6 reads it, so it is
-- left as it is, even though the vmtype it names is missing.
reset()
_migrationNotices = {}
installDefaultModules()
activeFragment("230-decl.xml", "Gone", true)
fileText[directory .. "\\230-decl.xml"] = "<?xml?>" .. fileText[directory .. "\\230-decl.xml"]
activeFragment("240-gone.xml", "Gone", true)
do
    local _, ok, status, errs = scan()
    assert(ok == true and status == "complete", "R3 P2 #2: scan itself complete: " .. table.concat(errs, "; "))
end
check(true, 0)
assert(isActive("230-decl.xml"), "R3 P2 #2: fragment starting with <?xml?> kept")
assert(isDisabled("240-gone.xml"), "R3 P2 #2: well-formed fragment of the missing vmtype still disabled")

-- R3 P2 #3: subdirectories in the order TaijiHost6 sorts them on Windows (UTF-16 code units).
local U10000, UE000 = "\240\144\128\128", "\238\128\128"
assert(Utf16Less(U10000, UE000) and not Utf16Less(UE000, U10000), "R3 P2 #3: U+10000 (D800) before U+E000")
assert(UE000 < U10000, "R3 P2 #3: (the UTF-8 bytes sort the other way)")
assert(Utf16Less("B", "a") and Utf16Less("a", "ab") and not Utf16Less("ab", "a") and not Utf16Less("x", "x"),
       "R3 P2 #3: code unit order, shorter first, case matters")
assert(Utf16Less("\228\184\173", U10000) and Utf16Less("Z", "\228\184\173"), "R3 P2 #3: U+4E2D between ASCII and U+10000")
do
    local names = {UE000, "b", U10000, "A", "\239\188\161"}  -- U+FF21 sorts after U+10000 too
    table.sort(names, Utf16Less)
    assert(table.concat(names, "|") == table.concat({"A", "b", U10000, UE000, "\239\188\161"}, "|"),
           "R3 P2 #3: sorted as UTF-16")
end

-- R3 P2 #3 (reviewer's case): in one search directory, a subdirectory named U+10000 holds Ext
-- providing Old and one named U+E000 holds Ext providing Site. TaijiHost6 reaches U+10000 first:
-- Ext provides Old, the other Ext is skipped. The Old fragment stays active, the Site one is
-- disabled.
reset()
_migrationNotices = {}
installDefaultModules()
addModule(modulesDir, UE000, moduleXml("Ext", {"Site"}))
addModule(modulesDir, U10000, moduleXml("Ext", {"Old"}))
activeFragment("200-old.xml", "Old", true)
activeFragment("210-site.xml", "Site", true)
do
    local vt, ok, status, errs = scan()
    assert(ok == true and status == "complete" and vt.Old and not vt.Site,
           "R3 P2 #3: the U+10000 Ext wins: " .. tostring(status) .. " " .. table.concat(errs, "; "))
end
check(true, 0)
assert(isActive("200-old.xml") and isDisabled("210-site.xml"), "R3 P2 #3: fragments follow the Ext TaijiHost6 loads")

print("TaijiHost6 template installer: " .. count .. " cases passed")
