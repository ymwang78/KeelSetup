-- Run from the repository root: lua tests/test_hostvm_templates.lua
-- Verifies KeelHost\keelhost.d\ fragment initialization, legacy HostVM\hostvm.d\ / HostVM\keelhost.d\
-- migration without overwriting existing site fragments, stray KeelHost\hostvm.d\ cleanup, and
-- atomic rollback on copy errors.
local fs, names, copied, failCopy, failDelete, partial, copyError, listError, markerFailure
local ROOT = "C:\\Test path\\中文"
local directory = ROOT .. "\\KeelHost\\keelhost.d"
local pending = directory .. "\\.keelhost-fragments.pending"
local legacyPending = directory .. "\\.hostvm-fragments.pending"
local legacyHostvmD = ROOT .. "\\HostVM\\hostvm.d"
local legacyKeelhostD = ROOT .. "\\HostVM\\keelhost.d"
local strayHostvmD = ROOT .. "\\KeelHost\\hostvm.d"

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
    FilePathCreateDirectory = function(path)
        if fs[path] or markerFailure then return false end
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
        table.insert(copied, source .. " -> " .. destination)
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
    LogPrint = function() end,
}
ErrorHint = function() end
assert(loadfile("projects/TaijiMPC6/Install/Install.lua"))()
ResetInstallPath(ROOT)
local function reset()
    fs, copied = {}, {}
    names = {site = {}, ["100-ident.xml.template"] = {"ident"}, ["120-hostpy.xml.template"] = {"hostpy"}}
    for _, name in ipairs({"100-ident.xml.template", "120-hostpy.xml.template"}) do
        fs[directory .. "\\" .. name] = "file"
    end
    failCopy, failDelete, partial, copyError, listError, markerFailure = nil, nil, nil, nil, nil, nil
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

-- Legacy HostVM\hostvm.d\ migration on first upgrade: migrates *.xml (not *.template) and skips templates.
reset()
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\100-ident.xml"] = "file"
fs[legacyHostvmD .. "\\200-site.xml"] = "file"
fs[legacyHostvmD .. "\\100-ident.xml.template"] = "file"
check(true, 2)
assert(fs[directory .. "\\100-ident.xml"] == "file" and fs[directory .. "\\200-site.xml"] == "file")
assert(not fs[directory .. "\\120-hostpy.xml"], "templates skipped once legacy fragments migrated")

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

-- Second upgrade idempotency: when KeelHost\keelhost.d\ already has .xml, legacy HostVM\hostvm.d\
-- is NOT re-migrated (even for filenames the user removed from KeelHost\keelhost.d\).
reset()
fs[directory .. "\\200-site.xml"] = "file"
fs[legacyHostvmD] = "dir"
fs[legacyHostvmD .. "\\100-old.xml"] = "file"
check(true, 0)
assert(not fs[directory .. "\\100-old.xml"])

-- Stray KeelHost\hostvm.d\ is migrated (without overwriting existing files) and deleted so KeelHost.exe starts.
reset()
fs[directory .. "\\100-ident.xml"] = "file"
fs[strayHostvmD] = "dir"
fs[strayHostvmD .. "\\100-ident.xml"] = "file"
fs[strayHostvmD .. "\\200-stray.xml"] = "file"
check(true, 1)
assert(fs[directory .. "\\200-stray.xml"] == "file" and not fs[strayHostvmD])

-- Failure deleting stray KeelHost\hostvm.d\ fails setup rather than leaving KeelHost unable to start.
reset()
fs[strayHostvmD] = "dir"
failDelete = strayHostvmD
check(false, 0)

print("KeelHost template installer: " .. count .. " cases passed")
