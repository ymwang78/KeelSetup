-- Run from the repository root: lua tests/test_hostvm_templates.lua
-- Verifies KeelHost\keelhost.d\ fragment initialization, atomic legacy HostVM\hostvm.d\ /
-- HostVM\keelhost.d\ migration with .keelhost-migration.pending retry safety, relative vmtype="py"
-- script migration (with pyhostvm import warnings and traversal rejection), stray KeelHost\hostvm.d\
-- backup move, and atomic rollback on copy errors.
local fs, fileText, names, pyVmPaths, copied, moved, logs, registry
local failCopy, failDelete, failMove, failRead, failListDir, partial, copyError, listError, markerFailure
local ROOT = "C:\\Test path\\中文"
local directory = ROOT .. "\\KeelHost\\keelhost.d"
local pending = directory .. "\\.keelhost-fragments.pending"
local legacyPending = directory .. "\\.hostvm-fragments.pending"
local migrationPending = directory .. "\\.keelhost-migration.pending"
local legacyHostvmD = ROOT .. "\\HostVM\\hostvm.d"
local legacyKeelhostD = ROOT .. "\\HostVM\\keelhost.d"
local strayHostvmD = ROOT .. "\\KeelHost\\hostvm.d"
local backupHostvmD = ROOT .. "\\KeelHost\\legacy-backup-hostvm.d"
HRootKey = {HKEY_LOCAL_MACHINE = 2}

installx = {
    FilePathExists = function(path) return fs[path] ~= nil end,
    RegGetValue = function(root, path, name)
        local values = registry and registry[tostring(path):lower()]
        if values == nil then return nil end
        if name == "" then return true end
        return values[tostring(name):lower()]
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
            assert(path == ROOT .. "\\KeelHost\\keelhost.xml", "unexpected main config path: " .. tostring(path))
            return names.site
        end
        return names[path:sub(#directory + 2)]
    end,
    HostVMPyVmPaths = function(path)
        return pyVmPaths[path] or {}
    end,
    FileReadText = function(path)
        if failRead and path:lower():find(failRead:lower(), 1, true) then
            return nil, 5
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
-- HostVM\ to KeelHost\ (preserving scripts already shipped in KeelHost\, skipping forbidden legacy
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
fs[ROOT .. "\\KeelHost\\start_hostpy.py"] = "file"  -- already shipped in KeelHost\
pyVmPaths[directory .. "\\200-custom.xml"] = {
    "start_custom.py",
    "scripts/worker.py",
    "start_hostpy.py",
    "../escape.py",
    "C:\\Abs\\tool.py",
}
-- 1 fragment + start_custom.py + scripts\worker.py + scripts\worker_util.py + py_file_monitor.py + mcp_launcher.py + helper.ptl = 7
check(true, 7)
assert(fs[ROOT .. "\\KeelHost\\start_custom.py"] == "file")
assert(fs[ROOT .. "\\KeelHost\\py_file_monitor.py"] == "file", "R2-03: sibling py_file_monitor.py migrated")
assert(fs[ROOT .. "\\KeelHost\\mcp_launcher.py"] == "file", "R2-03: sibling mcp_launcher.py migrated")
assert(fs[ROOT .. "\\KeelHost\\helper.ptl"] == "file", "R2-03: sibling .ptl migrated")
assert(fs[ROOT .. "\\KeelHost\\scripts\\worker.py"] == "file")
assert(fs[ROOT .. "\\KeelHost\\scripts\\worker_util.py"] == "file", "R2-03: subdir companion script migrated")
assert(not fs[ROOT .. "\\KeelHost\\pyhostvm_shim.py"], "R2-03: forbidden legacy script name skipped")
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

-- Completed migration idempotency: once .keelhost-migration.pending is gone and KeelHost\keelhost.d\
-- already has .xml, legacy HostVM\hostvm.d\ is NOT re-migrated (user deletions are respected).
reset()
fs[directory .. "\\200-site.xml"] = "file"
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\100-old.xml"] = "file"
check(true, 0)
assert(not fs[directory .. "\\100-old.xml"])

-- Stray KeelHost\hostvm.d\ is migrated (without overwriting existing files) and moved to a safe
-- backup name (R1-07) so KeelHost.exe starts without discarding non-migrated site files.
reset()
fs[directory .. "\\100-ident.xml"] = "file"
fs[strayHostvmD] = "dir"
fs[strayHostvmD .. "\\100-ident.xml"] = "file"
fs[strayHostvmD .. "\\200-stray.xml"] = "file"
fs[strayHostvmD .. "\\notes.txt"] = "file"
check(true, 1)
assert(fs[directory .. "\\200-stray.xml"] == "file" and not fs[strayHostvmD])
assert(fs[backupHostvmD] == "dir" and fs[backupHostvmD .. "\\notes.txt"] == "file", "stray hostvm.d backed up safely")

-- Failure moving stray KeelHost\hostvm.d\ fails setup rather than leaving KeelHost unable to start.
reset()
fs[strayHostvmD] = "dir"
failMove = strayHostvmD
check(false, 0)

----------------------------------------------------------------------------------------------------
-- Missing-module fragment guard: scans KeelHost\modules\*\module.xml (+ built-in lua), disables
-- migrated fragments whose vmtype is absent from installed modules as `<name>.disabled`, emits
-- concise localized migration notices, and preserves custom modules on re-install.
----------------------------------------------------------------------------------------------------
local modulesDir = ROOT .. "\\KeelHost\\modules"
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
       "vmtype matching is case-sensitive like KeelHost ModuleRegistry")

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
fs[ROOT .. "\\KeelHost\\keelhost.xml"] = "file"
fileText[ROOT .. "\\KeelHost\\keelhost.xml"] =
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

-- 5. Stray KeelHost\hostvm.d\ missing-module fragment is disabled as .disabled instead of active.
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
registry["system\\currentcontrolset\\services\\hostvm"] = {
    imagepath = '"' .. ROOT .. '\\KeelHost\\KeelHost.exe" --module-dir "' .. svcModDir .. '" daemon HostVM',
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
registry["system\\currentcontrolset\\services\\hostvm"] = {}  -- key exists, ImagePath unreadable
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
registry["system\\currentcontrolset\\services\\hostvm"] = {
    imagepath = '"' .. ROOT .. '\\KeelHost\\KeelHost.exe" --module-dir=Z:\\OfflineModules daemon HostVM',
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
-- KeelHost\modules\SoftSensor\module.xml exists on disk; built-in lua can also be disabled.
reset()
_migrationNotices = {}
installDefaultModules()
fs[modulesDir .. "\\SoftSensor"] = "dir"
fs[modulesDir .. "\\SoftSensor\\module.xml"] = "file"
fileText[modulesDir .. "\\SoftSensor\\module.xml"] =
    '<module name="SoftSensor" version="1.0"><library windows="kh_ss.dll"/><vmtype name="SoftSensor"/></module>'
fs[ROOT .. "\\KeelHost\\keelhost.xml"] = "file"
fileText[ROOT .. "\\KeelHost\\keelhost.xml"] =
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
-- module in KeelHost\modules\ExtMod\; vmtypes unique to the shadowed default module MUST NOT leak!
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
fs[ROOT .. "\\KeelHost\\keelhost.xml"] = "file"
fileText[ROOT .. "\\KeelHost\\keelhost.xml"] =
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
registry["system\\currentcontrolset\\services\\hostvm"] = {
    imagepath = '"' .. ROOT .. '\\KeelHost\\KeelHost.exe" --module-dir D:\\ModDir1 --module-dir=D:\\ModDir2 daemon HostVM',
}
local vtSet, scanOk, scanStatus = CollectInstalledHostVmTypes(ROOT .. "\\KeelHost")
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
local _, p4aOk, p4aStatus, p4aErrs = CollectInstalledHostVmTypes(ROOT .. "\\KeelHost")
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
fs[ROOT .. "\\KeelHost\\keelhost.xml"] = "file"
fileText[ROOT .. "\\KeelHost\\keelhost.xml"] =
    '<hostvm_server><hostvm_info module_dir="' .. customDir .. '"/></hostvm_server>'
failListDir = customDir
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\200-custom.xml"] = "file"
fs[directory .. "\\200-custom.xml"] = "file"
fileText[directory .. "\\200-custom.xml"] =
    '<hostvm_fragment><subvm_info vmtype="CustomOnly" vmname="c1"/></hostvm_fragment>'
local _, p4bOk, p4bStatus, p4bErrs = CollectInstalledHostVmTypes(ROOT .. "\\KeelHost")
assert(p4bOk == false and p4bStatus == "partial_failure" and #p4bErrs == 1
       and p4bErrs[1]:find(customDir, 1, true),
       "P2 #4b: directory enumeration failure reports partial_failure with path")
check(true, 0)
assert(fs[directory .. "\\200-custom.xml"] == "file" and not fs[directory .. "\\200-custom.xml.disabled"],
       "P2 #4b: directory enumeration failure preserves existing active fragment")
assert(logged(customDir), "P2 #4b: logs failed module directory path")

-- P2 #5: Stray KeelHost\hostvm.d\ ONLY (no existing active XML in keelhost.d\, no legacy HostVM\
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

print("KeelHost template installer: " .. count .. " cases passed")
