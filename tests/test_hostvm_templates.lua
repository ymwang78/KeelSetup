-- Run from the repository root: lua tests/test_hostvm_templates.lua
-- Verifies KeelHost\keelhost.d\ fragment initialization, atomic legacy HostVM\hostvm.d\ /
-- HostVM\keelhost.d\ migration with .keelhost-migration.pending retry safety, relative vmtype="py"
-- script migration (with pyhostvm import warnings and traversal rejection), stray KeelHost\hostvm.d\
-- backup move, and atomic rollback on copy errors.
local fs, fileText, names, pyVmPaths, copied, moved, logs, failCopy, failDelete, failMove, partial, copyError, listError, markerFailure
local ROOT = "C:\\Test path\\中文"
local directory = ROOT .. "\\KeelHost\\keelhost.d"
local pending = directory .. "\\.keelhost-fragments.pending"
local legacyPending = directory .. "\\.hostvm-fragments.pending"
local migrationPending = directory .. "\\.keelhost-migration.pending"
local legacyHostvmD = ROOT .. "\\HostVM\\hostvm.d"
local legacyKeelhostD = ROOT .. "\\HostVM\\keelhost.d"
local strayHostvmD = ROOT .. "\\KeelHost\\hostvm.d"
local backupHostvmD = ROOT .. "\\KeelHost\\legacy-backup-hostvm.d"

installx = {
    FilePathExists = function(path) return fs[path] ~= nil end,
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
    fs, fileText, pyVmPaths, copied, moved, logs = {}, {}, {}, {}, {}, {}
    names = {site = {}, ["100-ident.xml.template"] = {"ident"}, ["120-hostpy.xml.template"] = {"hostpy"}}
    for _, name in ipairs({"100-ident.xml.template", "120-hostpy.xml.template"}) do
        fs[directory .. "\\" .. name] = "file"
    end
    failCopy, failDelete, failMove, partial, copyError, listError, markerFailure = nil, nil, nil, nil, nil, nil, nil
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

print("KeelHost template installer: " .. count .. " cases passed")
