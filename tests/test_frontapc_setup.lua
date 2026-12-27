-- Run from the repository root: lua tests/test_frontapc_setup.lua
-- FrontAPCSetup: default selection, the install path and service name, the check that the KeelHost
-- service belongs to this install path, the FrontSensor instance fragment, the OEM names (FrontAPC's
-- own registry vendor key, publisher, service display name and description, Start menu folder), the
-- shortcuts, and the uninstaller. The stubs follow tests/test_keelbase_setup.lua.
local ROOT = "C:\\TaijiControl"
local INSTALL = "C:\\FrontAPC"
local DESKTOP = "C:\\Users\\Public\\Desktop"
local START_MENU = "C:\\ProgramData\\Microsoft\\Windows\\Start Menu"
local MENU_DIR = START_MENU .. "\\Programs\\FrontAPC"
local SYSTEM = "C:\\Windows\\System32"
local DECK_SHORTCUT = DESKTOP .. "\\FrontAPC.lnk"
local MODELER_SHORTCUT = DESKTOP .. "\\FrontSensor Modeler.lnk"
local MENU_DECK = MENU_DIR .. "\\FrontAPC.lnk"
local MENU_MODELER = MENU_DIR .. "\\FrontSensor Modeler.lnk"
local MENU_UNINSTALL = MENU_DIR .. "\\Uninstall FrontAPC.lnk"
local HOST = INSTALL .. "\\Host"
local MB = 1024 * 1024
local SIZES = {[150] = 20, [151] = 6, [160] = 8, [161] = 8, [162] = 29, [163] = 19, [164] = 6}
local MARKERS = {
    ["Common.Runtime"] = "Uninstall\\UnInstall.exe",
    ["Common.OpcCore"] = "Redist\\opc\\GBDA_Install_Prereq_x64.msi",
    ["FrontAPC.Server"] = "Host\\modules\\FrontSensor\\kh_frontsensor.dll",
    ["FrontAPC.Python"] = "Host\\modules\\WinPy313\\python\\Lib\\encodings\\__init__.py",
    ["FrontAPC.KeelDeck"] = "Deck\\FrontAPC.exe",
    ["FrontAPC.Modeler"] = "Modeler\\FrontSensor.exe",
    ["FrontAPC.Tools"] = "Tools\\frontsensorctrl.exe",
}
local ITEM_OF_RES = {[150] = "Common.Runtime", [151] = "Common.OpcCore",
    [160] = "FrontAPC.Server", [161] = "FrontAPC.Python", [162] = "FrontAPC.KeelDeck",
    [163] = "FrontAPC.Modeler", [164] = "FrontAPC.Tools"}
local ALL = {"Common.Runtime", "Common.OpcCore", "FrontAPC.Server", "FrontAPC.Python",
    "FrontAPC.KeelDeck", "FrontAPC.Modeler", "FrontAPC.Tools"}
local PRODUCT_KEY = "software\\frontapc"
local COMPONENTS_KEY = PRODUCT_KEY .. "\\components"
local SHARED_KEY = "software\\taijicontrol"   -- another vendor's root: never written or removed
local VC_KEY = "software\\microsoft\\visualstudio\\14.0\\vc\\runtimes\\x64"
local UNINSTALL_KEY = "software\\microsoft\\windows\\currentversion\\uninstall\\frontapc"
local ENV_KEY = "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment"

local files, registry, args, commands, ui, unzipped, failed, errors, serviceStates, subvms, freeBytes, missing
local failServiceConfig
local contents         -- lowercased path -> text written with FileWriteText
local regWriteFails    -- "path|name" or "path|name=value" (lowercased) RegSetValue refuses
local regReadDenied    -- "path|name" (lowercased) RegQueryValue cannot read (access denied)
local regDeleteFails   -- "path\\key" (lowercased) RegDeleteKey refuses
local markerWriteFails
local serviceList      -- nil: the scan lists the services; "fails": cannot run; "error": exits 1 with a
                       -- message; "garbage", "count", "noend", "afterend", "truncated", "timedout", "exit":
                       -- output that does not parse, has the wrong count, no end record, a record after it,
                       -- is cut off, timed out, or comes with exit code 1
local shortNames       -- lowercased existing directory -> its 8.3 short name (default: its name uppercased)
local environment      -- lowercased variable -> value, for %VARIABLE% in service settings
local logs             -- what the scripts logged
local lockedKeys       -- lowercased "<service>[\\<subkey>]" the scan cannot open -> "denied", "error", "gone"
local serviceCase      -- lowercased service name -> its name
local stuckServices    -- service name -> true: "service stop" / "service remove" have no effect
local deleteFails      -- lowercased paths FilePathDelete cannot remove
local probeErrors      -- lowercased path -> Win32 error code FilePathProbe returns (nil, code)
local probeAfterDelete -- lowercased path -> Win32 error code FilePathProbe returns after FilePathDelete
local dirs             -- lowercased path -> true: explicit empty directory for FilePathProbe
local vcRedistFails, opcFails
local opcInstalled     -- {x64 = bool, x86 = bool}
local unsafePaths    -- lowercased paths installx.FilePathSecure refuses
local stopErrors     -- executable path -> Win32 error
local hostSeedAttributes
local fsArchive      -- fs01's archive_uri as frontsensorctrl reports it; nil: the instance does not answer
local fsSetFails     -- frontsensorctrl project str archive-uri exits 1
local fsTruncate     -- "list": project download output cut off in the sensor list; "head": before archiveUri
local copyFails      -- destination (lowercased) -> true: FilePathCopy, or FileWriteText of <destination>.new, fails there
local readFails      -- path (lowercased) -> true: FileReadText cannot read it (access denied)
local VMTYPES = {fs01 = "FrontSensor", kbase01 = "KeelBase"}  -- vmtype of a subvm listed by name only
local startedState   -- the state a service is in after "service start": a string, or one per second
local sleptMs, startedAtMs = 0, 0

local function lower(path) return path:lower() end

local function addFile(path) files[lower(path)] = path end

local function dirOf(path) return path:match("^(.*)\\[^\\]+$") end

local function exists(path)
    local key = lower(path)
    if files[key] then return true end
    for file in pairs(files) do
        if file:sub(1, #key + 1) == key .. "\\" then return true end
    end
    return false
end

local function setReg(path, name, value)
    registry[lower(path)] = registry[lower(path)] or {}
    registry[lower(path)][name:lower()] = value
end

local function getReg(path, name)
    local values = registry[lower(path)]
    if values == nil then return nil end
    if name == "" then return true end
    return values[name:lower()]
end

local function service(name, state, exe)
    serviceCase[name:lower()] = name
    setReg("SYSTEM\\CurrentControlSet\\Services\\" .. name, "ImagePath", "\"" .. exe .. "\" daemon " .. name)
    serviceStates[name] = state
end

-- -EncodedCommand's base64 of UTF-16LE back to UTF-8 (the scan's text).
local function decodeCommand(encoded)
    local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    assert(#encoded % 4 == 0 and encoded:match("^[%w+/]*=?=?$"), "not base64")
    local bytes = {}
    for i = 1, #encoded, 4 do
        local v, pad = 0, 0
        for k = 0, 3 do
            local ch = encoded:sub(i + k, i + k)
            if ch == "=" then pad = pad + 1 v = v << 6 else v = (v << 6) | (alphabet:find(ch, 1, true) - 1) end
        end
        table.insert(bytes, string.char((v >> 16) & 0xFF))
        if pad < 2 then table.insert(bytes, string.char((v >> 8) & 0xFF)) end
        if pad < 1 then table.insert(bytes, string.char(v & 0xFF)) end
    end
    local data, out, i = table.concat(bytes), {}, 1
    assert(#data % 2 == 0, "odd UTF-16")
    while i <= #data do
        local u = data:byte(i) | (data:byte(i + 1) << 8)
        i = i + 2
        if u >= 0xD800 and u <= 0xDBFF then
            local lo = data:byte(i) | (data:byte(i + 1) << 8)
            i = i + 2
            assert(lo >= 0xDC00 and lo <= 0xDFFF, "bad surrogate")
            u = 0x10000 + ((u - 0xD800) << 10) + (lo - 0xDC00)
        end
        table.insert(out, utf8.char(u))
    end
    return table.concat(out)
end

HRootKey = {HKEY_CLASSES_ROOT = 0, HKEY_LOCAL_MACHINE = 2}
CSIDL = {COMMON_DESKTOPDIRECTORY = 25, COMMON_STARTMENU = 22}
RunBatchFile = function(path) table.insert(commands, "bat " .. path) return true end
ErrorHint = function(message) table.insert(errors, message) end
installx = {
    PackageInfo = function(res)
        if missing[res] or SIZES[res] == nil then return nil end
        return {size = SIZES[res] * MB, entries = 10}
    end,
    FilePathExists = exists,
    FilePathProbe = function(path)
        local key = lower(path)
        if probeErrors[key] ~= nil then return nil, probeErrors[key] end
        if files[key] then return "file" end
        if dirs[key] then return "dir" end
        for file in pairs(files) do
            if file:sub(1, #key + 1) == key .. "\\" then return "dir" end
        end
        return false, 2
    end,
    RegGetValue = function(root, path, name) return getReg(path, name) end,
    -- HKCR as the OPC core components register it: the proxy/stub interfaces and their DLLs, and
    -- OpcEnum (32-bit view), present per half once its package ran.
    RegGetDefaultValue = function(root, path)
        local view = path:match("^WOW6432Node\\") and "x86" or "x64"
        if not opcInstalled[view] then return nil end
        if path:match("\\ProxyStubClsid32$") then return "{PS}" end
        if path:match("InprocServer32$") then return SYSTEM .. "\\opcproxy.dll" end
        if path:match("LocalServer32$") then return SYSTEM .. "\\OpcEnum.exe" end
    end,
    RegSetValue = function(root, path, name, value)
        assert(type(value) == "string", "only strings are written: " .. name)
        table.insert(commands, "reg " .. path .. "|" .. name .. "=" .. value)
        if regWriteFails[lower(path .. "|" .. name)] or regWriteFails[lower(path .. "|" .. name .. "=" .. value)] then
            return false
        end
        setReg(path, name, value)
        return true
    end,
    RegQueryValue = function(root, path, name)
        if regReadDenied[lower(path .. "|*")] then return nil, 5, "key" end   -- the key cannot be opened
        if regReadDenied[lower(path .. "|" .. name)] then return nil, 5, "value" end
        local values = registry[lower(path)]
        if values == nil then return nil, 2, "key" end
        local value = values[name:lower()]
        if value == nil then return nil, 2, "value" end
        return value, type(value) == "number" and "dword" or "sz"
    end,
    -- System32 Windows PowerShell -EncodedCommand <the service scan>: the scan's records for the
    -- install path in the script, from the services in registry (a stand-in for its PowerShell).
    ProcessCaptureOutput = function(command)
        table.insert(commands, "capture " .. command)
        local ctl = '"' .. INSTALL .. '\\Tools\\frontsensorctrl.exe" fs01 '
        if command:sub(1, #ctl) == ctl then
            local rest = command:sub(#ctl + 1)
            assert(rest:find("--host 127.0.0.1:" .. (hostSeedAttributes.vmport or "?"), 1, true), "frontsensorctrl --host: " .. rest)
            if rest:match("^project download %-%-json ") then
                if fsArchive == nil then return 3, "error: connect failed\n", false, 0, false end
                local json = '{"errcode":0,"errdesc":"","data":{"project":"fs01","datasourceUri":"opc.da://x","archiveUri":"'
                             .. fsArchive .. '","archiveInputs":0,"sensors":[{"idx":0,"name":"s0"}]}}\n'
                -- A big project: ProcessCaptureOutput keeps the first 64 KiB.
                if fsTruncate == "list" then return 0, json:sub(1, json:find('"name"', 1, true)), true, 0, false end
                if fsTruncate == "head" then return 0, json:sub(1, json:find("opc.da", 1, true)), true, 0, false end
                return 0, json, false, 0, false
            end
            local uri = rest:match('^project str archive%-uri "([^"]*)" ')
            assert(uri, "unexpected frontsensorctrl " .. rest)
            if fsSetFails or fsArchive == nil then return 1, "error: setProjectString failed\n", false, 0, false end
            fsArchive = uri
            return 0, "setProjectString ok\n", false, 0, false
        end
        local prefix = '"' .. SYSTEM .. '\\WindowsPowerShell\\v1.0\\powershell.exe" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand '
        assert(command:sub(1, #prefix) == prefix, "unexpected capture " .. command)
        local script = decodeCommand(command:sub(#prefix + 1))
        local removed = false
        for _, c in ipairs(commands) do if c:find("service remove", 1, true) then removed = true end end
        local serviceInstalled = false
        for _, c in ipairs(commands) do if c:find("service install", 1, true) then serviceInstalled = true end end
        local scans = 0
        for _, c in ipairs(commands) do if c:find("powershell.exe", 1, true) then scans = scans + 1 end end
        if serviceList == "fails" or (serviceList == "failafterremove" and removed) or (serviceList == "failrescan" and scans > 1)
           or (serviceList == "failafterinstall" and serviceInstalled) then return nil, 5 end
        if serviceList == "error" then return 1, "Exception calling \"OpenSubKey\": Requested registry access is not allowed.\r\n", false, 0, false end
        local literal = assert(script:match("\n%$dir = '(.-)'\n"), "no $dir in the scan")
        assert(not literal:gsub("''", ""):find("'"), "a quote ends $dir early: " .. literal)
        local dir = literal:gsub("''", "'")
        local lines, keys, segs = {}, {}, {}
        local esc = function(s) return (s:gsub("[%%\t\r\n]", function(c) return string.format("%%%02X", c:byte()) end)) end
        for part in dir:sub(4):gmatch("[^\\]+") do table.insert(segs, part) end
        local p = dir:sub(1, 3)
        for i, seg in ipairs(segs) do
            p = (p:sub(-1) == "\\" and p or p .. "\\") .. seg
            local short = exists(p) and (shortNames[lower(p)] or seg:upper()) or nil
            if short then table.insert(lines, "A\t" .. i .. "\t" .. esc(short)) end
            if i == math.max(1, #segs - 1) then
                table.insert(keys, seg:lower())
                if short then table.insert(keys, short:lower()) end
            end
        end
        local names, seen, values, unknown, locked = {}, {}, 0, 0, 0
        for key in pairs(registry) do
            local name = key:match("^system\\currentcontrolset\\services\\([^\\]+)")
            if name and not seen[name] then seen[name] = true table.insert(names, name) end
        end
        local lockedList = {}
        for key, why in pairs(lockedKeys) do
            table.insert(lockedList, key)
            local name = key:match("^[^\\]+")
            if not seen[name] then seen[name] = true table.insert(names, name) end
        end
        table.sort(names)
        table.sort(lockedList)
        local function isLocked(name, rel)
            local path = rel == "" and name or name .. "\\" .. rel
            for _, key in ipairs(lockedList) do
                if path == key or path:sub(1, #key + 1) == key .. "\\" then return true end
            end
            return false
        end
        for _, key in ipairs(lockedList) do
            local name, rel = key:match("^([^\\]+)\\?(.*)$")
            table.insert(lines, "D\t" .. esc(serviceCase[name] or name) .. "\t" .. esc(rel) .. "\t" .. lockedKeys[key])
            locked = locked + 1
        end
        for _, name in ipairs(names) do
            local shown = serviceCase[name] or name
            local held = {}
            for key, entries in pairs(registry) do
                local own = "system\\currentcontrolset\\services\\" .. name
                local rel = key == own and "" or (key:sub(1, #own + 1) == own .. "\\" and key:sub(#own + 2)) or nil
                if rel and not isLocked(name, rel) then
                    for valueName, value in pairs(entries) do
                        for _, text in ipairs(type(value) == "table" and value or {value}) do
                            if type(text) == "string" then table.insert(held, {rel == "" and valueName or rel .. "\\" .. valueName, text}) end
                        end
                    end
                end
            end
            table.sort(held, function(a, b) return a[1] .. a[2] < b[1] .. b[2] end)
            for _, entry in ipairs(held) do
                local x = entry[2]:gsub("%%([^%%]+)%%", function(var) return environment[var:lower()] end)
                local lx = x:lower()
                if x:find("%%[^%%%s]+%%[\\/]") then
                    table.insert(lines, "U\t" .. esc(shown) .. "\t" .. esc(entry[1]) .. "\t" .. esc(x)) unknown = unknown + 1
                else
                    for _, k in ipairs(keys) do
                        if lx:find(k, 1, true) then
                            table.insert(lines, "V\t" .. esc(shown) .. "\t" .. esc(entry[1]) .. "\t" .. esc(x)) values = values + 1
                            break
                        end
                    end
                end
            end
        end
        if serviceList == "referafterremove" and removed then
            table.insert(lines, "V\tLate\tImagePath\t" .. esc(dir .. "\\KeelHost.exe")) values = values + 1
        end
        local ownKey = registry["system\\currentcontrolset\\services\\frontapc"]
        local ownRecord = "I\t0\t\t"
        if ownKey then
            local image = ownKey.imagepath
            image = image and image:gsub("%%([^%%]+)%%", function(var) return environment[var:lower()] end) or ""
            ownRecord = "I\t1\t" .. (ownKey.imagepath and "ExpandString" or "none") .. "\t" .. esc(image)
        end
        local ownLock = lockedKeys["frontapc"]
        if ownLock == "denied" or ownLock == "error" then ownRecord = "I\tD\t" .. ownLock .. "\t" end
        if serviceList ~= "noown" then table.insert(lines, ownRecord) end
        if serviceList == "twoown" then table.insert(lines, ownRecord) end
        local total = #names + 200   -- the system's own services
        if serviceList == "garbage" then table.insert(lines, 1, "WARNING: something else") end
        if serviceList == "count" then values = values + 1 end
        if serviceList == "lockedcount" then locked = locked + 1 end
        if serviceList ~= "noend" then table.insert(lines, "E\t" .. total .. "\t" .. values .. "\t" .. unknown .. "\t" .. locked) end
        if serviceList == "afterend" then table.insert(lines, "A\t1\tLATE") end
        local output = table.concat(lines, "\n") .. "\n"
        if serviceList == "truncated" then return 0, output, true, 0, false end   -- complete-looking, but flagged
        if serviceList == "timedout" then return 0, output, false, 0, true end
        if serviceList == "exit" then return 1, output, false, 0, false end
        return 0, output, false, 0, false
    end,
    -- A file without text of its own (a template, say) reads as "file:<its lowercased path>", which
    -- FileWriteText turns back into that file's subvms.
    FileReadText = function(path)
        if not files[lower(path)] then return nil, 2 end
        if readFails[lower(path)] then return nil, 5 end
        if contents[lower(path)] == nil then
            table.insert(commands, "read " .. path)
            return "file:" .. lower(path)
        end
        return contents[lower(path)]
    end,
    FileWriteText = function(path, text)
        table.insert(commands, "write " .. path)
        if markerWriteFails then return false, 5 end
        local final = lower(path):gsub("%.new$", "")
        if copyFails[final] then return false, 5 end
        addFile(path)
        contents[lower(path)] = text
        local origin = text:match("^file:(.*)$")
        subvms[lower(path)] = origin and subvms[origin] or nil
        if origin == nil and text:find("<subvm_info", 1, true) then
            -- A fragment's own text: the {vmname, vmtype} it declares outside its comments.
            local declared = {}
            for element in text:gsub("<!%-%-.-%-%->", ""):gmatch("<subvm_info[^>]*>") do
                table.insert(declared, {element:match('vmname="([^"]*)"'), element:match('vmtype="([^"]*)"') or ""})
            end
            subvms[lower(path)] = declared
        end
        return true, 0
    end,
    RegDeleteValue = function(root, path, name)
        table.insert(commands, "regdel " .. path .. "|" .. name)
        if registry[lower(path)] then registry[lower(path)][name:lower()] = nil end
        return true
    end,
    RegDeleteKey = function(root, path, key)
        table.insert(commands, "regdelkey " .. path .. "\\" .. key)
        if regDeleteFails[lower(path .. "\\" .. key)] then return false end
        local prefix = lower(path .. "\\" .. key)
        for existing in pairs(registry) do
            if existing == prefix or existing:sub(1, #prefix + 1) == prefix .. "\\" then registry[existing] = nil end
        end
        return true
    end,
    LogPrint = function(message) table.insert(logs, message) end,
    SysACP = function() return 936 end,
    SysGetArg = function(name) return args[name] end,
    SysPathAdd = function(path)
        table.insert(commands, "path " .. path)
        local value = getReg(ENV_KEY, "Path") or ""
        setReg(ENV_KEY, "Path", value .. ";" .. path)
        return true
    end,
    SetupFailed = function(reason) failed = reason return true end,
    ServiceState = function(name)
        local state = serviceStates[name]
        if type(state) == "table" then
            return state[math.min(#state, (sleptMs - startedAtMs) // 1000 + 1)]
        end
        return state
    end,
    Sleep = function(ms) sleptMs = sleptMs + ms end,
    RunAsAdmin = function() return true end,
    DiskFreeSpace = function() return freeBytes end,
    DuiVisible = function(name, visible)
        if visible == nil then return ui.visible[name] == true end
        ui.visible[name] = visible
        return true
    end,
    DuiText = function(name, text) ui.text[name] = text return true end,
    DuiOptionSelect = function(name, selected, notify)
        if selected == nil then return ui.selected[name] == true end
        assert(notify == false, "Install.lua must not re-enter OnSelChanged: " .. name)
        ui.selected[name] = selected
        return true
    end,
    DuiEnable = function(name, enabled) ui.enabled[name] = enabled return true end,
    DuiAttribute = function() return true end,
    DuiTextColor = function() return true end,
    DuiTabSelect = function(name, index)
        if index == nil then return ui.tab end
        ui.tab = index
        return true
    end,
    DuiSetBkImage = function() return true end,
    DuiWindowPos = function() return true end,
    DuiProgress = function(name, percent) ui.percent = percent return true end,
    DuiMessage = function() return true end,
    ProcessExecute = function(command)
        table.insert(commands, "exec " .. command)
        local verb, name = command:match("\" service (%a+) ([%w%._%-]+)$")
        if verb == "start" then serviceStates[name], startedAtMs = startedState, sleptMs end
        if verb == "stop" and not stuckServices[name] then serviceStates[name] = "stopped" end
        if verb == "remove" and not stuckServices[name] then
            serviceStates[name] = nil
            registry[lower("SYSTEM\\CurrentControlSet\\Services\\" .. name)] = nil
        end
        if command:find("vc_redist.x64.exe", 1, true) and not vcRedistFails then
            setReg(VC_KEY, "Installed", 1)
            setReg(VC_KEY, "Major", 14) setReg(VC_KEY, "Minor", 52) setReg(VC_KEY, "Bld", 37029)
        end
        local half = command:match("GBDA_Install_Prereq_(x%d%d)%.msi")
        if half and not opcFails then
            opcInstalled[half] = true
            addFile(SYSTEM .. "\\opcproxy.dll")
            addFile("C:\\Windows\\SysWOW64\\opcproxy.dll")
            addFile("C:\\Windows\\SysWOW64\\OpcEnum.exe")
        end
        if not failServiceConfig then
            local exe, svc = command:match('^"([^"]+)"%s+service%s+install%s+([%w%._%-]+)$')
            if exe and svc then
                setReg("SYSTEM\\CurrentControlSet\\Services\\" .. svc, "ImagePath", '"' .. exe .. '" daemon ' .. svc)
            else
                local scSvc, scBin = command:match('^sc%.exe%s+config%s+([%w%._%-]+)%s+binPath=%s+"(.+)"$')
                if scSvc and scBin then
                    scBin = scBin:gsub('\\"', '"')
                    setReg("SYSTEM\\CurrentControlSet\\Services\\" .. scSvc, "ImagePath", scBin)
                end
            end
        end
        return 0
    end,
    ProcessStopAtPath = function(path)
        table.insert(commands, "stop " .. path)
        local code = stopErrors[path]
        return code == nil, code or 0
    end,
    FilePathMkdir = function(path)
        -- Only the Start menu folder: the install path is created by FilePathSecure.
        assert(path == MENU_DIR, "unexpected mkdir " .. path)
        table.insert(commands, "mkdir " .. path)
        return true
    end,
    FilePathSecure = function(path, usersCanRead, private)
        table.insert(commands, "secure " .. path .. " users=" .. tostring(usersCanRead)
                     .. (private and " private=" .. table.concat(private, ",") or ""))
        if unsafePaths[lower(path)] then return false, path .. "\\junction", 4395 end
        return true
    end,
    FilePathChoose = function() return nil end,
    FilePathUnzip = function(resourceIDs, directory)
        table.insert(commands, "unzip " .. directory)
        unzipped = resourceIDs
        return true
    end,
    FilePathCopy = function(source, destination, failIfExists)
        if not files[lower(source)] then return false, 2 end
        if failIfExists and files[lower(destination)] then return false, 80 end
        table.insert(commands, "copy " .. source .. " -> " .. destination)
        if copyFails[lower(destination)] then return false, 5 end
        addFile(destination)
        subvms[lower(destination)] = subvms[lower(source)]
        contents[lower(destination)] = contents[lower(source)]
        return true, 0
    end,
    FilePathMove = function(source, destination)
        if not exists(source) then return false, 2 end
        if exists(destination) then return false, 183 end
        table.insert(commands, "move " .. source .. " -> " .. destination)
        local srcKey = lower(source)
        local moved = {}
        for k, orig in pairs(files) do
            if k == srcKey then
                moved[k] = destination
            elseif k:sub(1, #srcKey + 1) == srcKey .. "\\" then
                moved[k] = destination .. orig:sub(#source + 1)
            end
        end
        for k, newPath in pairs(moved) do
            files[k] = nil
            addFile(newPath)
            contents[lower(newPath)], contents[k] = contents[k], nil
            subvms[lower(newPath)], subvms[k] = subvms[k], nil
        end
        return true, 0
    end,
    HostVMInfoAttribute = function(path, name)
        assert(path == HOST .. "\\keelhost.default.xml" or path == HOST .. "\\keelhost.xml", path)
        return hostSeedAttributes[name]
    end,
    FilePathDelete = function(path)
        table.insert(commands, "delete " .. path)
        local key = lower(path)
        if probeAfterDelete[key] ~= nil then
            probeErrors[key] = probeAfterDelete[key]
        end
        if deleteFails[key] then return false end
        for file in pairs(files) do
            if file == key or file:sub(1, #key + 1) == key .. "\\" then files[file] = nil end
        end
        dirs[key] = nil
        return true
    end,
    FilePathListFiles = function(directory)
        local list = {}
        for _, path in pairs(files) do
            if lower(dirOf(path) or "") == lower(directory) then table.insert(list, path:match("[^\\]+$")) end
        end
        return list
    end,
    FilePathGetSpecialLocation = function(csidl)
        if csidl == CSIDL.COMMON_DESKTOPDIRECTORY then return DESKTOP end
        if csidl == CSIDL.COMMON_STARTMENU then return START_MENU end
        if csidl == 0x0025 then return SYSTEM end
        error("unexpected CSIDL " .. tostring(csidl))
    end,
    FilePathListDirs = function(directory)
        local list, seen = {}, {}
        local prefix = lower(directory) .. "\\"
        for key, path in pairs(files) do
            if key:sub(1, #prefix) == prefix then
                local rest = path:sub(#prefix + 1)
                local first = rest:match("^([^\\]+)\\")
                if first and not seen[first:lower()] then
                    seen[first:lower()] = true
                    table.insert(list, first)
                end
            end
        end
        return list
    end,
    FilePathCreateShortCut = function(path, target, workdir, description)
        assert(target:sub(1, #INSTALL + 1) == INSTALL .. "\\" and dirOf(target) == workdir,
               "shortcut points at this installation: " .. target)
        table.insert(commands, "shortcut " .. path .. " -> " .. target .. " (" .. description .. ")")
        addFile(path)
        return true
    end,
    HostVMSubvmNames = function(path)
        local names = subvms[lower(path)]
        if names == false then return nil end
        return names or {}
    end,
    -- subvms[path] lists names (vmtype from VMTYPES) or {vmname, vmtype} pairs.
    HostVMSubvmTypes = function(path)
        local entries = subvms[lower(path)]
        if entries == false then return nil end
        local list = {}
        for _, entry in ipairs(entries or {}) do
            if type(entry) == "table" then
                table.insert(list, {entry[1], entry[2]})
            else
                table.insert(list, {entry, VMTYPES[entry] or ""})
            end
        end
        return list
    end,
}

-- options.installed: items whose marker exists under INSTALL; options.recorded: items this setup
-- recorded for options.recordedPath (default INSTALL); options.services: name -> {state, exe};
-- options.sharedRoot: Software\TaijiControl\InstallPath (default ROOT, false for none).
local function reset(options)
    options = options or {}
    files, registry, args, commands, contents = {}, {}, options.args or {}, {}, {}
    regWriteFails, regReadDenied, regDeleteFails = {}, {}, {}
    for _, key in ipairs(options.regWriteFails or {}) do regWriteFails[lower(key)] = true end
    for _, key in ipairs(options.regReadDenied or {}) do regReadDenied[lower(key)] = true end
    for _, key in ipairs(options.regDeleteFails or {}) do regDeleteFails[lower(key)] = true end
    markerWriteFails = options.markerWriteFails == true
    serviceList, serviceCase = options.serviceList, {}
    shortNames, lockedKeys, logs = {}, {}, {}
    for key, why in pairs(options.lockedKeys or {}) do lockedKeys[lower(key)] = why end
    for path, short in pairs(options.shortNames or {}) do shortNames[lower(path)] = short end
    environment = {systemdrive = "C:", systemroot = "C:\\Windows", programfiles = "C:\\Program Files"}
    hostSeedAttributes = options.hostSeedAttributes or {projects_dir = "../Data", vmport = "7840"}
    fsArchive = options.fsArchive == nil and "" or options.fsArchive or nil
    if options.fsArchive == false then fsArchive = nil end
    fsSetFails = options.fsSetFails == true
    fsTruncate = options.fsTruncate
    copyFails, readFails = {}, {}
    for _, path in ipairs(options.copyFails or {}) do copyFails[lower(path)] = true end
    for _, path in ipairs(options.readFails or {}) do readFails[lower(path)] = true end
    unzipped, failed, errors, serviceStates, subvms, missing = nil, nil, {}, {}, {}, {}
    failServiceConfig = options.failServiceConfig == true
    unsafePaths, startedState = {}, options.startedState or "running"
    stopErrors = options.stopErrors or {}
    stuckServices = options.stuckServices or {}
    deleteFails = {}
    for _, path in ipairs(options.deleteFails or {}) do deleteFails[lower(path)] = true end
    probeErrors, probeAfterDelete, dirs = {}, {}, {}
    for path, code in pairs(options.probeErrors or {}) do probeErrors[lower(path)] = code end
    for path, code in pairs(options.probeAfterDelete or {}) do probeAfterDelete[lower(path)] = code end
    for _, path in ipairs(options.dirs or {}) do dirs[lower(path)] = true end
    vcRedistFails, opcFails = options.vcRedistFails == true, options.opcFails == true
    opcInstalled = {}
    for _, path in ipairs(options.unsafe or {}) do unsafePaths[lower(path)] = true end
    ui = {visible = {}, text = {}, selected = {}, enabled = {}, tab = 0}
    freeBytes = 100 * 1024 * MB
    for _, key in ipairs(options.installed or {}) do addFile(INSTALL .. "\\" .. MARKERS[key]) end
    for path, text in pairs(options.files or {}) do
        addFile(path)
        if type(text) == "string" then contents[lower(path)] = text end
    end
    for _, res in ipairs(options.missing or {}) do missing[res] = true end
    if options.sharedRoot ~= false then setReg(SHARED_KEY, "InstallPath", options.sharedRoot or ROOT) end
    -- A recorded installation has its install id, the matching marker (options.marker = false:
    -- none) and the service name FrontAPC (options.serviceName = false: none).
    if options.recorded then
        local recordedPath = options.recordedPath or INSTALL
        setReg(PRODUCT_KEY, "InstallPath", recordedPath)
        setReg(PRODUCT_KEY, "InstallId", "test-id")
        for _, key in ipairs(options.recorded) do setReg(COMPONENTS_KEY, key, "3.0.0.0") end
        if options.marker ~= false then
            addFile(recordedPath .. "\\FrontAPC.install")
            contents[lower(recordedPath .. "\\FrontAPC.install")] = "FrontAPC test-id\n"
        end
        if options.serviceName == nil then setReg(PRODUCT_KEY, "ServiceName", "FrontAPC") end
    end
    if options.existingShortcut then
        addFile(DECK_SHORTCUT)
        if options.existingShortcut == "owned" then
            setReg(PRODUCT_KEY, "DesktopShortcut", DECK_SHORTCUT)
        end
    end
    if options.serviceName then setReg(PRODUCT_KEY, "ServiceName", options.serviceName) end
    if options.pathValue then setReg(ENV_KEY, "Path", options.pathValue) end
    for name, spec in pairs(options.services or {}) do service(name, spec[1], spec[2]) end
    if options.vcRuntime then
        setReg(VC_KEY, "Installed", 1)
        local major, minor, build = options.vcRuntime:match("(%d+)%.(%d+)%.(%d+)")
        setReg(VC_KEY, "Major", tonumber(major))
        setReg(VC_KEY, "Minor", tonumber(minor))
        setReg(VC_KEY, "Bld", tonumber(build))
    end
end

local function install(options)
    reset(options)
    if options and options.deckFingerprints then
        -- As build_FrontAPCSetup.py writes them in (the source tree has them empty).
        local f = assert(io.open("projects/FrontAPCSetup/Install/Install.lua", "rb"))
        local text = f:read("a")
        f:close()
        local n1, n2
        text, n1 = text:gsub('\nlocal DECK_BRANDING_FINGERPRINT = ""', '\nlocal DECK_BRANDING_FINGERPRINT = "' .. options.deckFingerprints[1] .. '"')
        text, n2 = text:gsub('\nlocal DECK_CORE_FINGERPRINT = ""', '\nlocal DECK_CORE_FINGERPRINT = "' .. options.deckFingerprints[2] .. '"')
        assert(n1 == 1 and n2 == 1, "Install.lua's Deck digests")
        assert(load(text, "@Install.lua"))()
    else
        assert(loadfile("projects/FrontAPCSetup/Install/Install.lua"))()
    end
    OnInitialize()
end

local count = 0
local function check(condition, label)
    count = count + 1
    assert(condition, "case " .. count .. ": " .. label)
end

-- message is the short "cannot tell which services" one, and the log names cause.
local function uncertainLogged(message, cause)
    message = tostring(message)
    if not (message:find("无法确定哪个 Windows 服务", 1, true) or message:find("Cannot tell which Windows services", 1, true))
       or #message > 200 then
        return false
    end
    for _, line in ipairs(logs) do
        if line:find("Service scan failed: ", 1, true) and line:find(cause, 1, true) then return true end
    end
    return false
end

local function selection()
    local list = {}
    for _, key in ipairs(ALL) do
        if ComponentSelected(key) then table.insert(list, key) end
    end
    return table.concat(list, ",")
end

-- Index of the first command containing text, or nil.
local function commandAt(text)
    for i, command in ipairs(commands) do
        if command:find(text, 1, true) then return i end
    end
end

local SERVICE_COMMAND = "KeelHost.exe\" service"

-- Extracts what StartSetup chose and runs PostSetup as the framework does after extraction: the
-- archives' files appear under INSTALL.
local function runSetup()
    commands = {}
    StartSetup()
    if unzipped == nil then return false end
    for _, res in ipairs(unzipped) do
        addFile(INSTALL .. "\\" .. MARKERS[ITEM_OF_RES[res]])
        if res == 162 then
            addFile(INSTALL .. "\\Deck\\FrontAPC.exe")
            addFile(INSTALL .. "\\Deck\\branding.ini")
            addFile(INSTALL .. "\\Deck\\keeldeck_core.dll")
        end
        if res == 163 then addFile(INSTALL .. "\\Modeler\\FrontSensor.exe") end
        if res == 160 then
            addFile(HOST .. "\\KeelHost.exe")
            addFile(HOST .. "\\kbase_client.dll")
            addFile(HOST .. "\\keelhost.default.xml")
            addFile(HOST .. "\\keelhost.d\\020-frontsensor.xml.template")
            subvms[lower(HOST .. "\\keelhost.d\\020-frontsensor.xml.template")] = {"fs01"}
        end
    end
    return PostSetup()
end


----------------------------------------------------------------------------------------------------
-- Selection, path and service name

install()
check(selection() == table.concat(ALL, ","), "first install selects all components: " .. selection())
check(ui.text["pathedit"] == INSTALL, "default install path C:\\FrontAPC: " .. tostring(ui.text["pathedit"]))
check(ui.enabled["item_Common_Runtime"] == false and ui.selected["item_Common_Runtime"] == true, "runtime locked")
OnSelChanged("item_FrontAPC_Server", false)
check(not ComponentSelected("FrontAPC.Python"), "turning off the server deselects its Python runtime")
OnSelChanged("item_FrontAPC_Python", true)
check(ComponentSelected("FrontAPC.Server"), "selecting Python adds the server")

-- The other vendor's root (Software\TaijiControl\InstallPath) does not move FrontAPC's default.
install({sharedRoot = "D:\\TaijiControl"})
check(ui.text["pathedit"] == INSTALL, "shared root of another vendor ignored")
install({recorded = {"Common.Runtime"}, recordedPath = "E:\\FrontAPC root"})
check(ui.text["pathedit"] == "E:\\FrontAPC root", "recorded FrontAPC path wins over the default")
install({args = {components = "FrontAPC.Modeler", s = true}})
check(selection() == "Common.Runtime,FrontAPC.Modeler", "modeler alone: " .. selection())
check(runSetup() == true and commandAt(SERVICE_COMMAND) == nil, "modeler-only installation does not touch the service")

-- A service of that name that runs another installation's KeelHost is refused, not taken over.
install({args = {s = true}, services = {FrontAPC = {"running", "D:\\Other\\Host\\KeelHost.exe"}}})
check(runSetup() == false and unzipped == nil and failed ~= nil, "foreign FrontAPC service refused")

----------------------------------------------------------------------------------------------------
-- Full install: service, fragment, OEM names, shortcuts, registry

install({args = {s = true}})
check(runSetup() == true, "full silent install: " .. tostring(failed) .. " " .. table.concat(errors, ";"))
check(exists(HOST .. "\\keelhost.xml") and exists(HOST .. "\\keelhost.d\\020-frontsensor.xml"),
      "keelhost.xml seeded and the fs01 fragment created")
local installAt, startAt = commandAt("service install FrontAPC"), commandAt("service start FrontAPC")
local displayAt = commandAt('"' .. SYSTEM .. '\\sc.exe" config "FrontAPC" DisplayName= "FrontAPC Server"')
local describeAt = commandAt('"' .. SYSTEM .. '\\sc.exe" description "FrontAPC" "FrontAPC soft-sensor online server')
check(installAt and displayAt and describeAt and startAt and installAt < displayAt and describeAt < startAt,
      "service installed, given FrontAPC's display name and description (System32 sc.exe), then started")
check(getReg(PRODUCT_KEY, "InstallPath") == INSTALL and getReg(PRODUCT_KEY, "ServiceName") == "FrontAPC",
      "FrontAPC's own vendor key HKLM\\Software\\FrontAPC")
check(commandAt("reg Software\\TaijiControl") == nil and getReg(SHARED_KEY, "InstallPath") == ROOT,
      "nothing written under another vendor's key")
check(getReg(UNINSTALL_KEY, "Publisher") == "FrontAPC" and getReg(UNINSTALL_KEY, "DisplayName") == "FrontAPC",
      "uninstall entry: FrontAPC as publisher and name")
check(getReg(UNINSTALL_KEY, "UninstallString") == "\"" .. INSTALL .. "\\Uninstall\\UnInstall.exe\"", "uninstall entry quoted")
for _, key in ipairs(ALL) do
    check(getReg(COMPONENTS_KEY, key) ~= nil, "component recorded: " .. key)
end
check(commandAt("mkdir " .. MENU_DIR) and getReg(PRODUCT_KEY, "StartMenuDir") == MENU_DIR, "Start menu folder Programs\\FrontAPC")
for value, path in pairs({DesktopShortcut = DECK_SHORTCUT, DesktopModelerShortcut = MODELER_SHORTCUT,
                          StartMenuDeckShortcut = MENU_DECK, StartMenuModelerShortcut = MENU_MODELER,
                          StartMenuUninstallShortcut = MENU_UNINSTALL}) do
    check(exists(path) and getReg(PRODUCT_KEY, value) == path, "shortcut created and recorded: " .. value)
end
check(commandAt("shortcut " .. DECK_SHORTCUT .. " -> " .. INSTALL .. "\\Deck\\FrontAPC.exe (FrontAPC)"),
      "the KeelDeck shortcut is FrontAPC's")

-- The service name is fixed (review round 3): /service= naming another service is refused before
-- anything is changed; naming FrontAPC is accepted.
install({args = {s = true, service = "FrontAPC2"}})
check(runSetup() == false and failed:find("FrontAPC2", 1, true) and unzipped == nil and commandAt("reg ") == nil
      and commandAt("secure ") == nil, "/service=FrontAPC2 refused: " .. tostring(failed))
install({args = {s = true, service = "frontapc"}})
check(runSetup() == true and commandAt("service install FrontAPC"), "/service=FrontAPC accepted")

-- A shortcut that is not FrontAPC's is left alone and not recorded.
install({args = {components = "FrontAPC.KeelDeck", s = true}, existingShortcut = "foreign"})
check(runSetup() == true and commandAt("shortcut " .. DECK_SHORTCUT) == nil and getReg(PRODUCT_KEY, "DesktopShortcut") == nil,
      "foreign desktop shortcut kept")

-- An existing fs01 declaration elsewhere (an earlier install of this path): no second fragment.
install({args = {s = true}, recorded = {"Common.Runtime", "FrontAPC.Server"}})
addFile(HOST .. "\\keelhost.d\\030-site.xml")
subvms[lower(HOST .. "\\keelhost.d\\030-site.xml")] = {"fs01"}
check(runSetup() == true and not exists(HOST .. "\\keelhost.d\\020-frontsensor.xml"), "fs01 declared by the site: no fragment")


----------------------------------------------------------------------------------------------------
-- No built-in KeelBase, and in-place upgrade retirement from earlier KeelBase-bundled builds

local KB_FRAGMENT = HOST .. "\\keelhost.d\\030-kbase.xml"
local KB_FRAGMENT_TEMPLATE = HOST .. "\\keelhost.d\\030-kbase.xml.template"
local KB_PORTS_TEMPLATE = HOST .. "\\kbase_server.json.template"
local KB_MODULE_DLL = HOST .. "\\modules\\KeelBase\\kh_keelbase.dll"
local KB_GUARD_EXE = HOST .. "\\modules\\KeelBase\\guarded\\release\\keelbaseguard.exe"
local KB_DECK_PLUGIN = INSTALL .. "\\Deck\\plugins\\KeelBasePlugin.dll"
local KB_DECK_CLIENT = INSTALL .. "\\Deck\\kbase_client.dll"
local KB_DATA_CFG = INSTALL .. "\\Data\\kbase01\\kbase_server.json"
local KB_DATA_RAW = INSTALL .. "\\Data\\kbase01\\data\\container_0.raw"
local KB_DATA_LIC = INSTALL .. "\\Data\\kbase01\\license\\kbase.lic"
local KB_URI = "kbase://127.0.0.1:7840/kbase01"
local FS_CTL_CAPTURE = "capture \"" .. INSTALL .. "\\Tools\\frontsensorctrl.exe\""
local CLEAR_ARCHIVE = "project str archive-uri \"\" --host 127.0.0.1:7840"
local PENDING = "KeelBaseArchivePending"
local RETIRE_MARK = "KeelBaseRetireArchive"
local function DeclaresSubvmOf(path, name)
    for _, subvm in ipairs(subvms[lower(path)] or {}) do
        if subvm == name or (type(subvm) == "table" and subvm[1] == name) then return true end
    end
    return false
end

-- First install: no kbase01 fragment, no KeelBase module, no KeelBaseArchivePending, no frontsensorctrl call.
install({args = {s = true}})
check(runSetup() == true, "first install without KeelBase: " .. table.concat(errors, ";"))
check(not exists(KB_FRAGMENT) and not exists(KB_DATA_CFG) and not exists(KB_MODULE_DLL)
      and exists(HOST .. "\\kbase_client.dll"), "no built-in KeelBase; Host\\kbase_client.dll kept for external kbase://")
check(getReg(PRODUCT_KEY, PENDING) == nil and commandAt(FS_CTL_CAPTURE) == nil,
      "no KeelBaseArchivePending and fs01 archive_uri untouched on fresh install")

-- fs01 declared elsewhere with another vmtype is still a conflict for its fragment.
install({args = {s = true}, recorded = {"Common.Runtime", "FrontAPC.Server"}})
addFile(HOST .. "\\keelhost.d\\010-site.xml")
subvms[lower(HOST .. "\\keelhost.d\\010-site.xml")] = {{"fs01", "py"}}
check(runSetup() == false and errors[#errors]:find("fs01", 1, true) and not exists(HOST .. "\\keelhost.d\\020-frontsensor.xml"),
      "an fs01 of another vmtype refused: " .. tostring(errors[#errors]))

-- Upgrade from an earlier FrontAPC (with or without built-in KeelBase).
local V1 = {"Common.Runtime", "Common.OpcCore", "FrontAPC.Server", "FrontAPC.Python",
            "FrontAPC.KeelDeck", "FrontAPC.Modeler", "FrontAPC.Tools"}
local function upgradeFromV1(options)
    options = options or {}
    options.args = options.args or {s = true}
    options.installed, options.recorded, options.serviceName = V1, V1, "FrontAPC"
    options.services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}}
    install(options)
    addFile(HOST .. "\\keelhost.xml")
    addFile(HOST .. "\\keelhost.d\\020-frontsensor.xml")
    subvms[lower(HOST .. "\\keelhost.d\\020-frontsensor.xml")] = {"fs01"}
    addFile(INSTALL .. "\\Data\\fs01\\_config.zssm")
end
-- An installation from the KeelBase-bundled era (e.g. 1.26.12.37): has modules\KeelBase,
-- 030-kbase.xml, templates, KeelBasePlugin.dll, Deck\kbase_client.dll, Data\kbase01, and
-- KeelBaseArchivePending=0.
local function upgradeFromBundledKeelBase(options)
    options = options or {}
    if options.fsArchive == nil then options.fsArchive = KB_URI end
    upgradeFromV1(options)
    addFile(KB_MODULE_DLL)
    addFile(KB_GUARD_EXE)
    addFile(KB_FRAGMENT)
    subvms[lower(KB_FRAGMENT)] = {"kbase01"}
    addFile(KB_FRAGMENT_TEMPLATE)
    addFile(KB_FRAGMENT .. ".new")
    addFile(KB_PORTS_TEMPLATE)
    addFile(KB_DECK_PLUGIN)
    addFile(KB_DECK_CLIENT)
    addFile(KB_DATA_CFG)
    addFile(KB_DATA_RAW)
    addFile(KB_DATA_LIC)
    if options.legacyPending ~= false then
        setReg(PRODUCT_KEY, PENDING, "0")
    end
end

-- In-place upgrade from a KeelBase-bundled build:
--   * Host\modules\KeelBase\, 030-kbase.xml, retired templates, KeelBasePlugin.dll, Deck\kbase_client.dll removed;
--   * Data\kbase01\ (config, raw data, license) completely preserved;
--   * fs01's self-pointing built-in archive_uri cleared and both retirement/legacy marks deleted.
upgradeFromBundledKeelBase()
check(runSetup() == true, "upgrade from KeelBase-bundled build: " .. table.concat(errors, ";"))
check(not exists(KB_MODULE_DLL) and not exists(KB_GUARD_EXE) and not exists(HOST .. "\\modules\\KeelBase"),
      "retired Host\\modules\\KeelBase removed")
check(not exists(KB_FRAGMENT) and not exists(KB_FRAGMENT_TEMPLATE) and not exists(KB_FRAGMENT .. ".new")
      and not exists(KB_PORTS_TEMPLATE), "retired 030-kbase.xml and templates removed")
check(not exists(KB_DECK_PLUGIN) and not exists(KB_DECK_CLIENT),
      "retired KeelBasePlugin.dll and Deck\\kbase_client.dll removed")
check(exists(KB_DATA_CFG) and exists(KB_DATA_RAW) and exists(KB_DATA_LIC),
      "existing Data\\kbase01 files preserved on upgrade")
check(exists(HOST .. "\\kbase_client.dll"), "Host\\kbase_client.dll deployed for external kbase://")
check(commandAt(CLEAR_ARCHIVE) ~= nil and fsArchive == ""
      and getReg(PRODUCT_KEY, PENDING) == nil and getReg(PRODUCT_KEY, RETIRE_MARK) == nil,
      "retired built-in kbase01 archive_uri cleared and retirement/legacy marks deleted: " .. tostring(fsArchive))
-- Running upgrade a second time (no retired files, no marks): does not query frontsensorctrl.
commands = {}
check(runSetup() == true and commandAt(FS_CTL_CAPTURE) == nil, "subsequent upgrade does not touch fs01 archive_uri")

-- Empty 030-kbase.xml (no subvms) is safe to remove as retired built-in KeelBase.
upgradeFromBundledKeelBase()
subvms[lower(KB_FRAGMENT)] = {}
check(runSetup() == true and not exists(KB_FRAGMENT) and not exists(KB_MODULE_DLL) and fsArchive == "",
      "empty 030-kbase.xml is safely removed")

-- External archive URI configured by the site (e.g. standalone KeelBase on 7820 or remote TSDB):
-- MUST be preserved on upgrade!
for _, external in ipairs({"kbase://127.0.0.1:7820/kbase01", "kbase://10.0.0.5:7820/plant", "tsdb://hist@10.0.0.5/plant"}) do
    upgradeFromBundledKeelBase({fsArchive = external})
    check(runSetup() == true and fsArchive == external and commandAt("project str") == nil
          and getReg(PRODUCT_KEY, PENDING) == nil and getReg(PRODUCT_KEY, RETIRE_MARK) == nil,
          "external archive_uri preserved on upgrade: " .. external)
end
-- Custom control port (e.g. 7850): clears only kbase://127.0.0.1:7850/kbase01.
upgradeFromBundledKeelBase({hostSeedAttributes = {projects_dir = "../Data", vmport = "7850"},
                            fsArchive = "kbase://127.0.0.1:7850/kbase01"})
check(runSetup() == true and fsArchive == "" and getReg(PRODUCT_KEY, PENDING) == nil
      and getReg(PRODUCT_KEY, RETIRE_MARK) == nil,
      "custom control port 7850 retired archive_uri cleared")
upgradeFromBundledKeelBase({hostSeedAttributes = {projects_dir = "../Data", vmport = "7850"},
                            fsArchive = "kbase://127.0.0.1:7840/kbase01"})
check(runSetup() == true and fsArchive == "kbase://127.0.0.1:7840/kbase01",
      "archive_uri pointing to another port (7840 vs 7850) preserved")

-- P2 review fix: 030-kbase.xml containing a non-KeelBase instance or unparseable XML MUST abort
-- safely BEFORE deleting Host\modules\KeelBase, templates, 030-kbase.xml, or KeelBasePlugin.dll,
-- and before stopping services or extracting (both silent and interactive modes).
upgradeFromBundledKeelBase({legacyPending = false})
subvms[lower(KB_FRAGMENT)] = {{"kbase01", "KeelBase"}, {"fs02", "FrontSensor"}}
check(runSetup() == false and unzipped == nil and failed ~= nil
      and failed:find("030-kbase.xml", 1, true) and failed:find("040-custom.xml", 1, true)
      and exists(KB_FRAGMENT) and exists(KB_MODULE_DLL) and exists(KB_DECK_PLUGIN)
      and getReg(PRODUCT_KEY, RETIRE_MARK) == nil and commandAt("service stop") == nil,
      "mixed 030-kbase.xml aborts safely in StartSetup (silent) with module and fragment intact: " .. tostring(failed))

-- Interactive mode (no /s) on the component page also aborts safely without half-installing.
upgradeFromBundledKeelBase({args = {}, legacyPending = false})
ui.tab = 2
subvms[lower(KB_FRAGMENT)] = {{"kbase01", "KeelBase"}, {"fs02", "FrontSensor"}}
check(runSetup() == false and unzipped == nil and failed == nil
      and (ui.text["comphintlab"] or ""):find("030-kbase.xml", 1, true)
      and exists(KB_FRAGMENT) and exists(KB_MODULE_DLL) and exists(KB_DECK_PLUGIN)
      and commandAt("service stop") == nil,
      "mixed 030-kbase.xml aborts safely in interactive StartSetup without extraction")

-- Unparseable 030-kbase.xml aborts safely before extraction and keeps module and fragment intact.
upgradeFromBundledKeelBase({legacyPending = false})
subvms[lower(KB_FRAGMENT)] = false
check(runSetup() == false and unzipped == nil and failed ~= nil
      and failed:find("030-kbase.xml", 1, true) and failed:find("040-custom.xml", 1, true)
      and exists(KB_FRAGMENT) and exists(KB_MODULE_DLL) and exists(KB_DECK_PLUGIN)
      and getReg(PRODUCT_KEY, RETIRE_MARK) == nil and commandAt("service stop") == nil,
      "unparseable 030-kbase.xml aborts safely in StartSetup with module and fragment intact: " .. tostring(failed))

-- Directory named 030-kbase.xml (not a file) is also blocked safely.
upgradeFromBundledKeelBase({legacyPending = false})
files[lower(KB_FRAGMENT)] = nil
dirs[lower(KB_FRAGMENT)] = true
check(runSetup() == false and unzipped == nil and failed ~= nil and failed:find("030-kbase.xml", 1, true)
      and exists(KB_MODULE_DLL), "directory at 030-kbase.xml aborts safely before extraction")

-- Legacy hostvm.d\030-kbase.xml (before migration) that is mixed or unparseable is also caught in StartSetup.
upgradeFromBundledKeelBase({legacyPending = false})
files[lower(KB_FRAGMENT)] = nil
local LEGACY_KB_FRAGMENT = HOST .. "\\hostvm.d\\030-kbase.xml"
addFile(LEGACY_KB_FRAGMENT)
subvms[lower(LEGACY_KB_FRAGMENT)] = {{"kbase01", "KeelBase"}, {"fs02", "FrontSensor"}}
check(runSetup() == false and unzipped == nil and failed ~= nil
      and failed:find(LEGACY_KB_FRAGMENT, 1, true)
      and exists(LEGACY_KB_FRAGMENT) and exists(KB_MODULE_DLL),
      "mixed legacy hostvm.d\\030-kbase.xml aborts safely in StartSetup: " .. tostring(failed))

-- Defense-in-depth in PostSetup / RemoveRetiredKeelBaseHost: even if 030-kbase.xml becomes mixed
-- or unparseable before PostSetup runs, Host\modules\KeelBase, templates, 030-kbase.xml, and
-- KeelBasePlugin.dll are all kept intact and no retirement mark is written.
upgradeFromBundledKeelBase({legacyPending = false})
subvms[lower(KB_FRAGMENT)] = {{"kbase01", "KeelBase"}, {"fs02", "FrontSensor"}}
check(PostSetup() == false and (errors[#errors] or ""):find("030-kbase.xml", 1, true)
      and exists(KB_FRAGMENT) and exists(KB_MODULE_DLL) and exists(KB_FRAGMENT_TEMPLATE)
      and exists(KB_DECK_PLUGIN) and getReg(PRODUCT_KEY, RETIRE_MARK) == nil,
      "mixed 030-kbase.xml aborts in PostSetup before deleting any KeelBase file")
upgradeFromBundledKeelBase({legacyPending = false})
subvms[lower(KB_FRAGMENT)] = false
check(PostSetup() == false and (errors[#errors] or ""):find("030-kbase.xml", 1, true)
      and exists(KB_FRAGMENT) and exists(KB_MODULE_DLL) and exists(KB_DECK_PLUGIN)
      and getReg(PRODUCT_KEY, RETIRE_MARK) == nil,
      "unparseable 030-kbase.xml aborts in PostSetup before deleting any KeelBase file")

-- P3 review fix: without legacy KeelBaseArchivePending, if Run 1 deletes Host\modules\KeelBase &
-- 030-kbase.xml and then fails on a locked file (e.g. KeelBasePlugin.dll or kbase_server.json.template),
-- RETIRE_MARK was persisted BEFORE deleting old files, so Run 2 (after unlock) still clears fs01's
-- retired archive_uri and removes RETIRE_MARK, and Run 3 does not query frontsensorctrl.
upgradeFromBundledKeelBase({legacyPending = false, deleteFails = {KB_DECK_PLUGIN}})
check(runSetup() == false and not exists(KB_MODULE_DLL) and not exists(KB_FRAGMENT)
      and exists(KB_DECK_PLUGIN) and getReg(PRODUCT_KEY, RETIRE_MARK) == "7840"
      and commandAt("service start") == nil and fsArchive == KB_URI,
      "Run 1 without legacy mark fails on locked KeelBasePlugin.dll with KeelBaseRetireArchive persisted")
deleteFails = {}
commands = {}
check(runSetup() == true and not exists(KB_DECK_PLUGIN) and commandAt(CLEAR_ARCHIVE) ~= nil
      and fsArchive == "" and getReg(PRODUCT_KEY, RETIRE_MARK) == nil,
      "Run 2 after unlock clears retired archive_uri using persisted KeelBaseRetireArchive")
commands = {}
check(runSetup() == true and commandAt(FS_CTL_CAPTURE) == nil,
      "Run 3 after mark removal does not touch fs01 archive_uri")

-- Same retry-safety when failure happens mid-Host cleanup (locked kbase_server.json.template) with custom port 7850.
upgradeFromBundledKeelBase({legacyPending = false,
                            hostSeedAttributes = {projects_dir = "../Data", vmport = "7850"},
                            fsArchive = "kbase://127.0.0.1:7850/kbase01",
                            deleteFails = {KB_PORTS_TEMPLATE}})
check(runSetup() == false and not exists(KB_MODULE_DLL) and exists(KB_PORTS_TEMPLATE)
      and getReg(PRODUCT_KEY, RETIRE_MARK) == "7850" and fsArchive == "kbase://127.0.0.1:7850/kbase01",
      "Run 1 without legacy mark persists custom control port 7850 before deleting Host\\modules\\KeelBase")
deleteFails = {}
commands = {}
check(runSetup() == true and not exists(KB_PORTS_TEMPLATE) and not exists(KB_FRAGMENT)
      and fsArchive == "" and getReg(PRODUCT_KEY, RETIRE_MARK) == nil,
      "Run 2 after unlocking Host template clears custom-port retired archive_uri")

-- Data\kbase01 alone (without Host\modules\KeelBase, 030-kbase.xml, or registry marks) MUST NOT
-- write KeelBaseRetireArchive or clear fs01's archive_uri.
upgradeFromV1({fsArchive = KB_URI})
addFile(KB_DATA_CFG)
addFile(KB_DATA_RAW)
check(runSetup() == true and exists(KB_DATA_CFG) and exists(KB_DATA_RAW)
      and getReg(PRODUCT_KEY, RETIRE_MARK) == nil and commandAt(FS_CTL_CAPTURE) == nil
      and fsArchive == KB_URI,
      "Data\\kbase01 alone does not trigger retired archive cleanup")

-- P3 review fix: FilePathProbe errors (e.g. Win32 error 5 ACCESS_DENIED) on retired paths fail
-- explicitly with the path and Win32 error code instead of silently treating the path as absent.
upgradeFromBundledKeelBase({legacyPending = false, probeErrors = {[KB_FRAGMENT] = 5}})
check(runSetup() == false and unzipped == nil and failed ~= nil
      and failed:find(KB_FRAGMENT, 1, true) and failed:find("5", 1, true)
      and exists(KB_MODULE_DLL),
      "FilePathProbe error 5 on 030-kbase.xml fails with path and Win32 code: " .. tostring(failed))
upgradeFromBundledKeelBase({legacyPending = false, probeErrors = {[HOST .. "\\modules\\KeelBase"] = 5}})
check(runSetup() == false and (errors[#errors] or ""):find("modules\\KeelBase", 1, true)
      and (errors[#errors] or ""):find("5", 1, true)
      and exists(KB_FRAGMENT) and exists(KB_DECK_PLUGIN) and commandAt("service start") == nil,
      "FilePathProbe error 5 on Host\\modules\\KeelBase before delete fails cleanly: " .. tostring(errors[#errors]))
upgradeFromBundledKeelBase({legacyPending = false, probeAfterDelete = {[HOST .. "\\modules\\KeelBase"] = 5}})
check(runSetup() == false and (errors[#errors] or ""):find("modules\\KeelBase", 1, true)
      and (errors[#errors] or ""):find("5", 1, true) and commandAt("service start") == nil,
      "FilePathProbe error 5 on Host\\modules\\KeelBase after delete fails cleanly: " .. tostring(errors[#errors]))
upgradeFromBundledKeelBase({legacyPending = false, probeErrors = {[KB_DECK_PLUGIN] = 5}})
check(runSetup() == false and (errors[#errors] or ""):find("KeelBasePlugin.dll", 1, true)
      and (errors[#errors] or ""):find("5", 1, true) and commandAt("service start") == nil,
      "FilePathProbe error 5 on KeelBasePlugin.dll before delete fails cleanly: " .. tostring(errors[#errors]))
upgradeFromBundledKeelBase({legacyPending = false, probeAfterDelete = {[KB_DECK_PLUGIN] = 5}})
check(runSetup() == false and (errors[#errors] or ""):find("KeelBasePlugin.dll", 1, true)
      and (errors[#errors] or ""):find("5", 1, true) and commandAt("service start") == nil,
      "FilePathProbe error 5 on KeelBasePlugin.dll after delete fails cleanly: " .. tostring(errors[#errors]))
-- Missing FilePathProbe API fails explicitly without deleting anything.
upgradeFromBundledKeelBase({legacyPending = false})
local savedProbe = installx.FilePathProbe
installx.FilePathProbe = nil
local missingProbeOk = runSetup()
installx.FilePathProbe = savedProbe
check(missingProbeOk == false and unzipped == nil and failed ~= nil
      and failed:find("030-kbase.xml", 1, true) and failed:find("unavailable", 1, true)
      and exists(KB_MODULE_DLL) and exists(KB_FRAGMENT),
      "missing FilePathProbe aborts cleanly with path: " .. tostring(failed))
-- Failure to persist KeelBaseRetireArchive aborts BEFORE deleting Host\modules\KeelBase or 030-kbase.xml.
upgradeFromBundledKeelBase({legacyPending = false, regWriteFails = {PRODUCT_KEY .. "|" .. RETIRE_MARK}})
check(runSetup() == false and (errors[#errors] or ""):find(RETIRE_MARK, 1, true)
      and exists(KB_MODULE_DLL) and exists(KB_FRAGMENT) and exists(KB_DECK_PLUGIN)
      and commandAt("service start") == nil,
      "failing to persist KeelBaseRetireArchive stops before deleting any retired KeelBase file")
-- Control port changed between interrupted Run 1 (7850) and Run 2 (7860): persisted port 7850 still matches.
upgradeFromBundledKeelBase({legacyPending = false,
                            hostSeedAttributes = {projects_dir = "../Data", vmport = "7850"},
                            fsArchive = "kbase://127.0.0.1:7850/kbase01",
                            deleteFails = {KB_DECK_PLUGIN}})
check(runSetup() == false and getReg(PRODUCT_KEY, RETIRE_MARK) == "7850", "Run 1 persists retired port 7850")
deleteFails = {}
hostSeedAttributes = {projects_dir = "../Data", vmport = "7860"}
commands = {}
check(runSetup() == true and fsArchive == "" and getReg(PRODUCT_KEY, RETIRE_MARK) == nil,
      "Run 2 on new control port 7860 still clears retired 7850 archive_uri using persisted mark")

-- Archive cleanup is best-effort (never fails setup if Tools are missing or fs01 does not answer).
upgradeFromBundledKeelBase({args = {s = true, components = "FrontAPC.Server"}})
files[lower(INSTALL .. "\\Tools\\frontsensorctrl.exe")] = nil
check(runSetup() == true and commandAt(FS_CTL_CAPTURE) == nil
      and getReg(PRODUCT_KEY, PENDING) == "0" and getReg(PRODUCT_KEY, RETIRE_MARK) == "7840",
      "upgrade without Tools succeeds and leaves retirement marks for a future run with Tools")
upgradeFromBundledKeelBase({fsArchive = false})
check(runSetup() == true and commandAt("service start FrontAPC") ~= nil
      and getReg(PRODUCT_KEY, RETIRE_MARK) == "7840",
      "fs01 not answering during retired archive check: warning only, setup still succeeds and keeps mark")

-- Failure to delete a retired binary/module fails cleanly before starting the service.
upgradeFromBundledKeelBase({deleteFails = {HOST .. "\\modules\\KeelBase"}})
check(runSetup() == false and (errors[#errors] or ""):find("KeelBase", 1, true)
      and commandAt("service start") == nil, "locked retired Host\\modules\\KeelBase fails before service start")
upgradeFromBundledKeelBase({deleteFails = {KB_DECK_PLUGIN}})
check(runSetup() == false and (errors[#errors] or ""):find("KeelBasePlugin.dll", 1, true)
      and commandAt("service start") == nil, "locked retired KeelBasePlugin.dll fails before service start")

-- Deck-only upgrade from a KeelBase-bundled build still removes KeelBasePlugin.dll and Deck\kbase_client.dll
-- even if 030-kbase.xml is mixed (Host component is not selected, so Host files are untouched).
upgradeFromBundledKeelBase({args = {s = true, components = "FrontAPC.KeelDeck"}})
subvms[lower(KB_FRAGMENT)] = {{"kbase01", "KeelBase"}, {"fs02", "FrontSensor"}}
check(runSetup() == true and not exists(KB_DECK_PLUGIN) and not exists(KB_DECK_CLIENT)
      and exists(KB_FRAGMENT) and exists(KB_MODULE_DLL) and exists(KB_DATA_CFG),
      "Deck-only upgrade removes retired Deck KeelBase files without touching Host")

-- JsonTopLevelString decoder (used by retired archive check): escapes decoded, nested/unterminated ignored.
check(JsonTopLevelString('{"errcode":0,"data":{"a":"x\\",\\"archiveUri\\":\\"no","archiveUri":"k\\\\b\\u0041\\/c","sensors":[{"archiveUri":"z"}]}}', "archiveUri") == "k\\bA/c",
      "archiveUri decoded, an escaped look-alike in an earlier value skipped")
check(JsonTopLevelString('{"data":{"sensors":[{"x":1,"archiveUri":"z"}]}}', "archiveUri") == nil, "a field inside the sensor list is not taken")
check(JsonTopLevelString('{"data":{"archiveUri":"kbase://127.0', "archiveUri") == nil, "an unterminated value is not taken")
check(JsonTopLevelString('error: connect failed', "archiveUri") == nil, "not JSON")
-- Output truncated in the sensor list still reads archiveUri cleanly.
upgradeFromBundledKeelBase({fsTruncate = "list"})
check(runSetup() == true and fsArchive == "", "output cut off in the sensor list: retired archiveUri still cleared")

-- A legacy protected KeelBase worker still running from Host\ is stopped before extraction, or fails setup.
install({args = {s = true}, installed = V1, recorded = V1, serviceName = "FrontAPC",
         stopErrors = {[KB_GUARD_EXE] = 5}})
check(runSetup() == false and failed:find("keelbaseguard.exe", 1, true) and unzipped == nil, "legacy KeelBase guard worker that stays: no extraction")

----------------------------------------------------------------------------------------------------
-- fs01's fixed RPC port 7845 (FrontAPC's range 7840-7849, apart from HostVM's 225xx)

local FS_FRAGMENT = HOST .. "\\keelhost.d\\020-frontsensor.xml"
-- 020-frontsensor.xml as FrontAPCSetup up to 1.26.12.30 created it (its template, unchanged since
-- the first FrontAPC): the comment mentions vmport="0" too, which is not the element's.
local OLD_FS_FRAGMENT = table.concat({
    '<hostvm_fragment>',
    '    <!-- The FrontSensor instance of FrontAPCSetup. Install.lua copies this template to',
    '         020-frontsensor.xml on the first install; from then on 020-frontsensor.xml belongs to the',
    '         site and upgrades keep it.',
    '         vmtype="FrontSensor": the only vmtype FrontAPC\'s KeelHost provides (modules\\FrontSensor).',
    '         vmname="fs01": the instance and its project directory, <projects_dir of keelhost.xml>\\fs01.',
    '         vmpath="_config.zssm": the project file in that directory, FrontSensor\'s default name (KeelHost',
    '         requires the attribute); an empty default project is created on the first start.',
    '         vmaddr="": listen on the host interfaces so clients can reach the advertised RPC port.',
    '         vmport="0": KeelHost picks the instance port; KeelDeck and frontsensorctrl find it through',
    '         the control port 7840. A site that needs a fixed port uses 7842-7849. -->',
    '    <subvm_info vmtype="FrontSensor" vmname="fs01" vmpath="_config.zssm" vmaddr="" vmport="0" />',
    '</hostvm_fragment>', ''}, "\r\n")
local OLD_ELEMENT = '<subvm_info vmtype="FrontSensor" vmname="fs01" vmpath="_config.zssm" vmaddr="" vmport="0" />'
local NEW_ELEMENT = '<subvm_info vmtype="FrontSensor" vmname="fs01" vmpath="_config.zssm" vmaddr="" vmport="7845" />'
local function fsFragment() return contents[lower(FS_FRAGMENT)] end
local function loggedWith(text)
    for _, line in ipairs(logs) do if line:find(text, 1, true) then return true end end
    return false
end
local function writesOf(path)
    local n = 0
    for _, command in ipairs(commands) do if command == "write " .. path then n = n + 1 end end
    return n
end

-- New install (and repair of a lost fragment): the template itself declares fs01 on 7845, so the
-- created fragment carries it and nothing is rewritten.
local templateFile = assert(io.open("projects/FrontAPCSetup/dist/020-frontsensor.xml.template", "rb"))
local templateText = templateFile:read("a")
templateFile:close()
install({args = {s = true}})
local kept, keptWhy = FrontSensorPortFixed(templateText)
check(kept == nil and keptWhy == 'fs01 already has vmport="7845"' and templateText:find(NEW_ELEMENT, 1, true)
      and not templateText:find('vmport="0" />', 1, true), "the shipped template declares fs01 on 7845: " .. tostring(keptWhy))
check(io.open("projects/FrontAPCSetup/dist/030-kbase.xml.template", "rb") == nil, "030-kbase.xml.template is removed")
check(io.open("projects/FrontAPCSetup/dist/kbase_server.json.template", "rb") == nil, "kbase_server.json.template is removed")
check(runSetup() == true and exists(FS_FRAGMENT) and commandAt("move " .. FS_FRAGMENT .. ".new -> " .. FS_FRAGMENT)
      and commandAt("read " .. FS_FRAGMENT .. ".template") and writesOf(FS_FRAGMENT) == 0
      and not loggedWith("fs01 port:"), "new install: fs01's fragment from the template, not rewritten")
-- A repair after 020 was deleted: created again from the template, the same way.
upgradeFromV1()
files[lower(FS_FRAGMENT)], subvms[lower(FS_FRAGMENT)] = nil, nil
check(runSetup() == true and exists(FS_FRAGMENT) and commandAt("read " .. FS_FRAGMENT .. ".template")
      and writesOf(FS_FRAGMENT) == 0, "repair: a lost 020 comes back from the template (7845)")

-- Upgrade: the vmport="0" an earlier FrontAPCSetup wrote becomes 7845, before the service starts,
-- with a log line; nothing else in the fragment changes, its comment's vmport="0" included.
local function upgradeWithFragment(text, options)
    upgradeFromV1(options)
    contents[lower(FS_FRAGMENT)] = text
    subvms[lower(FS_FRAGMENT)] = {"fs01"}
end
upgradeWithFragment(OLD_FS_FRAGMENT)
check(runSetup() == true, "upgrade with the old fragment: " .. table.concat(errors, ";"))
local fixed = fsFragment()
local fixAt, startAt2 = commandAt("write " .. FS_FRAGMENT), commandAt("service start FrontAPC")
check(fixAt and startAt2 and fixAt < startAt2 and writesOf(FS_FRAGMENT) == 1, "the fragment rewritten once, before the service starts")
check(fixed:find("\r\n    " .. NEW_ELEMENT .. "\r\n", 1, true) and not fixed:find(OLD_ELEMENT, 1, true),
      "upgrade: fs01's vmport 0 -> 7845: " .. fixed)
check(fixed:find('vmport="0": KeelHost picks the instance port', 1, true)
      and fixed:gsub("    <!%-%- FrontAPCSetup changed vmport[^\r\n]*%-%->\r\n", "", 1):gsub(NEW_ELEMENT:gsub("%p", "%%%0"), OLD_ELEMENT, 1)
          == OLD_FS_FRAGMENT,
      "only the element's vmport changed, one comment line added before it (same indent, CRLF)")
check(loggedWith('fs01 port: changed vmport="0" (automatic) to vmport="7845" in ' .. FS_FRAGMENT), "the change is logged")
check(DeclaresSubvmOf(FS_FRAGMENT, "fs01") and FrontSensorPortFixed(fixed) == nil, "the result still declares fs01, on 7845")
-- Running setup again (the next upgrade or a repair): found on 7845, left as it is.
logs = {}
check(runSetup() == true and fsFragment() == fixed and writesOf(FS_FRAGMENT) == 0
      and loggedWith('fs01 already has vmport="7845"'), "running setup again: nothing to change, nothing written")
-- Upgrade from a KeelBase-bundled build that still had vmport="0": fs01 gets 7845 and built-in KeelBase is retired.
upgradeFromBundledKeelBase()
contents[lower(FS_FRAGMENT)] = OLD_FS_FRAGMENT
check(runSetup() == true and fsFragment():find(NEW_ELEMENT, 1, true) and not exists(KB_FRAGMENT)
      and exists(KB_DATA_CFG) and fsArchive == "",
      "upgrade from bundled KeelBase with old vmport=0: fs01 on 7845, kbase retired, data kept: " .. table.concat(errors, ";"))

-- Only the fragment FrontAPCSetup wrote is changed (review round 1, P2): the same root, fs01 as its
-- only child with the template's attributes in order and vmport="0"; comments and white space may
-- differ. Everything else is the site's (or not certain) and stays, logged with the reason.
local NOT_OURS = "it is not the fragment FrontAPCSetup wrote (only fs01, as FrontSensor, with vmport=\"0\"), so its vmport is the site's"
local function leftAlone(text, why, label, setup)
    upgradeWithFragment(text)
    if setup then setup() end
    check(runSetup() == true and fsFragment() == text and writesOf(FS_FRAGMENT) == 0
          and loggedWith("fs01 port: " .. FS_FRAGMENT .. " kept, " .. why), "left alone, " .. label)
end
-- A value the site set: another port, a port of the auto range, a padded value.
for _, port in ipairs({"7846", "22600", "7845 ", ""}) do
    leftAlone(OLD_FS_FRAGMENT:gsub('vmport="0" />', 'vmport="' .. port .. '" />'), NOT_OURS, "the site's vmport '" .. port .. "'")
end
-- White space and comments are not part of the shape: re-indented, attributes over several lines,
-- spaces around "=", "/>" without a space, LF line ends, a byte order mark, comments of the site.
local T = '<subvm_info vmname="fs01" vmtype="FrontSensor" vmport="0"/>'
local RESHAPED = "\239\187\191<hostvm_fragment>\n<!-- site: fs01 stays here -->\n\t<subvm_info vmtype = \"FrontSensor\"\n\t    vmname=\"fs01\"  vmpath=\"_config.zssm\"\n\t    vmaddr=\"\" vmport = \"0\"/>\n  <!-- end -->\n</hostvm_fragment>\n"
upgradeWithFragment(RESHAPED)
check(runSetup() == true and fsFragment() == RESHAPED:gsub('vmport = "0"', 'vmport = "7845"'):gsub("\t<subvm_info",
          "\t<!-- FrontAPCSetup changed vmport from \"0\" (KeelHost's automatic range, beside the HostVM instances' 225xx) to 7845, fs01's fixed port in FrontAPC's range 7840-7849. -->\n\t<subvm_info", 1),
      "white space and comments of the site do not matter; LF, tab indent and BOM kept: " .. tostring(fsFragment()))
-- Shapes that are not this setup's, among them the reviewer's: the declaration in CDATA or nested
-- in another element (not KeelHost's direct child, so not in effect), the real one beside such a
-- sample, a repeated vmport, single quotes, another attribute order or an extra attribute, an
-- XML declaration, another root, fs01 twice, another vmtype, no vmport, fs02 with fs01 only in a
-- comment, broken text.
local OLD_T = OLD_ELEMENT
local NOT_OUR_SHAPES = {
    {"<hostvm_fragment><![CDATA[" .. T .. "]]></hostvm_fragment>", "declaration in CDATA"},
    {"<hostvm_fragment><disabled>" .. T .. "</disabled></hostvm_fragment>", "declaration nested in another element"},
    {"<hostvm_fragment><disabled>" .. OLD_T .. "</disabled>" .. OLD_T .. "</hostvm_fragment>", "a nested sample beside the real declaration"},
    {"<hostvm_fragment><![CDATA[" .. OLD_T .. "]]>" .. OLD_T .. "</hostvm_fragment>", "a CDATA sample beside the real declaration"},
    {OLD_FS_FRAGMENT:gsub('vmport="0" />', 'vmport="0" vmport="7846" />'), "a repeated vmport"},
    {OLD_FS_FRAGMENT:gsub('vmport="0" />', 'vmport="7846" vmport="0" />'), "a repeated vmport, 0 second"},
    {OLD_FS_FRAGMENT:gsub('"', "'"), "single quotes"},
    {"<hostvm_fragment><subvm_info vmport=\"0\" vmtype=\"FrontSensor\" vmname=\"fs01\" vmpath=\"_config.zssm\" vmaddr=\"\" /></hostvm_fragment>", "another attribute order"},
    {OLD_FS_FRAGMENT:gsub('vmaddr=""', 'vmaddr="10.0.0.5"'), "another vmaddr"},
    {OLD_FS_FRAGMENT:gsub('vmport="0" />', 'vmport="0" threads="4" />'), "an extra attribute"},
    {'<?xml version="1.0" encoding="utf-8"?>\r\n' .. OLD_FS_FRAGMENT, "an XML declaration"},
    {OLD_FS_FRAGMENT:gsub("hostvm_fragment", "hostvm_server"), "another root"},
    {"<hostvm_fragment>" .. OLD_T .. OLD_T .. "</hostvm_fragment>", "fs01 twice"},
    {OLD_FS_FRAGMENT:gsub('vmtype="FrontSensor"', 'vmtype="PyVM"'), "another vmtype"},
    {OLD_FS_FRAGMENT:gsub(' vmport="0"', ""), "no vmport"},
    {"<hostvm_fragment><!-- " .. OLD_T .. " --><subvm_info vmtype=\"FrontSensor\" vmname=\"fs02\" vmpath=\"_config.zssm\" vmaddr=\"\" vmport=\"0\" /></hostvm_fragment>", "fs02, fs01 only in a comment"},
    {"<hostvm_fragment><subvm_info vmtype=\"FrontSensor\" vmname=\"fs01\" vmport=0 /></hostvm_fragment>", "unquoted value"},
    {"<hostvm_fragment><subvm_info vmtype=\"FrontSensor\" vmname=\"fs01\" vmport=\"0", "cut off"},
}
for _, case in ipairs(NOT_OUR_SHAPES) do
    check(FrontSensorPortFixed(case[1]) == nil, "not this setup's shape: " .. case[2])
    leftAlone(case[1], NOT_OURS, case[2])
end
leftAlone("<hostvm_fragment><!-- " .. OLD_T, "it has an unterminated comment", "unterminated comment")
-- The text is this setup's, but KeelHost's reader does not see fs01 alone (cannot read it, or
-- reads another declaration): left alone as well.
leftAlone(OLD_FS_FRAGMENT, "KeelHost's reader does not find fs01 alone in it", "KeelHost cannot read it",
          function() subvms[lower(FS_FRAGMENT)] = false end)
leftAlone(OLD_FS_FRAGMENT, "KeelHost's reader does not find fs01 alone in it", "KeelHost reads two declarations",
          function() subvms[lower(FS_FRAGMENT)] = {"fs01", "fs02"} end)
-- fs01 declared by the site elsewhere (no 020): no fragment is created or rewritten.
upgradeFromV1()
files[lower(FS_FRAGMENT)], subvms[lower(FS_FRAGMENT)] = nil, nil
addFile(HOST .. "\\keelhost.d\\025-site.xml")
contents[lower(HOST .. "\\keelhost.d\\025-site.xml")] = OLD_FS_FRAGMENT
subvms[lower(HOST .. "\\keelhost.d\\025-site.xml")] = {"fs01"}
check(runSetup() == true and not exists(FS_FRAGMENT) and contents[lower(HOST .. "\\keelhost.d\\025-site.xml")] == OLD_FS_FRAGMENT
      and commandAt("write " .. HOST .. "\\keelhost.d\\025-site.xml") == nil, "fs01 in the site's own fragment: not touched")

-- Interrupted or failing: the change never fails setup and is finished by running setup again.
-- Rewriting fails (FileWriteText leaves the old file whole): logged, fs01 still on 0, setup goes on.
upgradeWithFragment(OLD_FS_FRAGMENT, {copyFails = {FS_FRAGMENT}})
check(runSetup() == true and fsFragment() == OLD_FS_FRAGMENT and commandAt("service start FrontAPC")
      and loggedWith("fs01 port: could not rewrite " .. FS_FRAGMENT .. " (Win32 error 5)"), "rewrite fails: logged, setup goes on")
copyFails, logs = {}, {}
check(runSetup() == true and fsFragment():find(NEW_ELEMENT, 1, true) and loggedWith('fs01 port: changed vmport="0"'),
      "running setup again fixes it")
-- The fragment cannot be read: logged and kept; the next run that can read it fixes it.
upgradeWithFragment(OLD_FS_FRAGMENT, {readFails = {FS_FRAGMENT}})
check(runSetup() == true and fsFragment() == OLD_FS_FRAGMENT and writesOf(FS_FRAGMENT) == 0
      and loggedWith("fs01 port: cannot read " .. FS_FRAGMENT .. " (Win32 error 5)"), "unreadable fragment: logged, kept")
readFails = {}
check(runSetup() == true and fsFragment():find(NEW_ELEMENT, 1, true), "readable again: fixed")
-- Stopped after the rewrite, before anything else (power lost): the next run finds 7845 and
-- carries on with the rest of the upgrade.
upgradeWithFragment(fixed)
check(runSetup() == true and fsFragment() == fixed and writesOf(FS_FRAGMENT) == 0 and commandAt("service start FrontAPC"),
      "after an interrupted run: 7845 already there, the rest done")
-- The legacy hostvm.d\020-frontsensor.xml moved into keelhost.d\ gets the port the same way.
upgradeFromV1()
files[lower(FS_FRAGMENT)], subvms[lower(FS_FRAGMENT)] = nil, nil
local LEGACY_FS = HOST .. "\\hostvm.d\\020-frontsensor.xml"
addFile(LEGACY_FS)
contents[lower(LEGACY_FS)], subvms[lower(LEGACY_FS)] = OLD_FS_FRAGMENT, {"fs01"}
check(runSetup() == true and not exists(LEGACY_FS) and fsFragment() and fsFragment():find(NEW_ELEMENT, 1, true),
      "legacy hostvm.d fragment moved, then fs01 on 7845: " .. table.concat(errors, ";"))

-- A port in use: no check of its own before the service starts (KeelHost's own failure is the
-- check). 7840/7841 taken: the service does not stay up, reported with the ports FrontAPC uses.
upgradeWithFragment(OLD_FS_FRAGMENT, {startedState = "stopped"})
check(runSetup() == false and commandAt("service start FrontAPC") and fsFragment():find(NEW_ELEMENT, 1, true),
      "service stops after its start (a port held by another program): setup fails")
check((errors[#errors] or ""):find("7840", 1, true) and (errors[#errors] or ""):find("7845", 1, true)
      and (errors[#errors] or ""):find("fs01 7845", 1, true), "the message names the ports 7840, 7841 and 7845: " .. tostring(errors[#errors]))
check(loggedWith("FrontAPC uses TCP ports 7840, 7841 and 7845 (control 7840, events 7841, fs01 7845)"),
      "the log names them too")
local probed = false
for _, command in ipairs(commands) do
    if command:find("NetTCPConnection", 1, true) or command:find("netstat", 1, true) then probed = true end
end
check(not probed, "no port probe of its own")
-- Running setup again once the port is free starts it, the fragment already on 7845.
startedState = "running"
check(runSetup() == true and writesOf(FS_FRAGMENT) == 0, "port freed: running setup again starts the service")

----------------------------------------------------------------------------------------------------
-- Which directory is FrontAPC's (review round 1, P1: shared directories)

-- Only the modeler, into KeelBase's install path: refused before anything is touched.
local KEELBASE = "D:\\KeelCon\\KeelBase"
install({args = {s = true, path = KEELBASE, components = "FrontAPC.Modeler"}})
setReg("software\\taijicontrol\\keelbase", "InstallPath", KEELBASE)
addFile(KEELBASE .. "\\Host\\KeelHost.exe")
addFile(KEELBASE .. "\\Uninstall\\UnInstall.exe")
check(runSetup() == false and failed ~= nil and failed:find(KEELBASE, 1, true) ~= nil, "KeelBase root refused: " .. tostring(failed))
check(unzipped == nil and commandAt("secure ") == nil and commandAt("stop ") == nil and commandAt("reg ") == nil,
      "no ACL change, no process stopped, no registry written")
-- Inside another product's install path (TaijiMPC's C:\TaijiControl) is refused too, empty or not.
install({args = {s = true, path = ROOT .. "\\FrontAPC"}})
check(runSetup() == false and failed:find(ROOT, 1, true) ~= nil and unzipped == nil, "inside another product's path refused")
-- An unregistered directory with someone else's files: refused, nothing changed.
install({args = {s = true, path = "D:\\Apps"}})
addFile("D:\\Apps\\Host\\notes.txt")
addFile("D:\\Apps\\readme.txt")
check(runSetup() == false and failed:find("Host\\", 1, true) and failed:find("readme.txt", 1, true) and unzipped == nil,
      "foreign files refused: " .. tostring(failed))
-- A directory that only holds Data\ (left by an earlier uninstall) is accepted.
install({args = {s = true, path = "D:\\FA"}})
addFile("D:\\FA\\Data\\fs01\\_config.zssm")
commands = {}
StartSetup()
check(failed == nil and commandAt("unzip D:\\FA"), "Data\\ left by an uninstall accepted: " .. tostring(failed))
-- The record is written before extraction, so an interrupted first install stays repairable.
install({args = {s = true}})
runSetup()
local recordAt, unzipAt = commandAt("reg Software\\FrontAPC|InstallPath="), commandAt("unzip ")
check(recordAt and unzipAt and recordAt < unzipAt, "install path recorded before extraction")
install({args = {s = true}, recorded = {"Common.Runtime", "FrontAPC.Server"}})
addFile(HOST .. "\\leftover.tmp")
check(runSetup() == true, "recorded path with partial files: repair")

----------------------------------------------------------------------------------------------------
-- Single instance (review round 1, P1: a second installation)

-- A live installation (its uninstaller is there) blocks another path or service name, and its
-- record stays as it was.
local LIVE = {"Common.Runtime", "FrontAPC.Server", "FrontAPC.KeelDeck"}
install({args = {s = true, path = "D:\\FrontAPC2"}, installed = LIVE, recorded = LIVE, serviceName = "FrontAPC"})
check(runSetup() == false and failed:find(INSTALL, 1, true) and unzipped == nil, "second path refused: " .. tostring(failed))
check(getReg(PRODUCT_KEY, "InstallPath") == INSTALL and commandAt("reg ") == nil, "first record untouched")
install({args = {s = true, service = "FrontAPC2"}, installed = LIVE, recorded = LIVE, serviceName = "FrontAPC"})
check(runSetup() == false and failed:find("FrontAPC", 1, true) and unzipped == nil and commandAt(SERVICE_COMMAND) == nil,
      "second service name refused")
check(getReg(PRODUCT_KEY, "ServiceName") == "FrontAPC", "first service record untouched")
-- The same path and service again is an upgrade.
install({args = {s = true}, installed = LIVE, recorded = LIVE, serviceName = "FrontAPC",
         services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}}})
check(runSetup() == true and getReg(PRODUCT_KEY, "InstallPath") == INSTALL, "upgrade in place")
-- A record whose installation was deleted by hand does not block a new one.
install({args = {s = true, path = INSTALL}, recorded = {"Common.Runtime"}, recordedPath = "D:\\Gone", marker = false})
check(runSetup() == true and getReg(PRODUCT_KEY, "InstallPath") == INSTALL, "stale record replaced")

----------------------------------------------------------------------------------------------------
-- Stopping before extraction (review round 1, P1: failures reported as success)

install({args = {s = true}, installed = LIVE, recorded = LIVE, serviceName = "FrontAPC",
         services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}}, stuckServices = {FrontAPC = true}})
check(runSetup() == false and failed:find("FrontAPC", 1, true) and unzipped == nil, "service that does not stop: no extraction")
check(commandAt("service stop FrontAPC") ~= nil, "stop was attempted")
-- A worker or script host left running from Host\ is stopped, or fails setup.
install({args = {s = true}, installed = LIVE, recorded = LIVE, serviceName = "FrontAPC",
         stopErrors = {[HOST .. "\\modules\\FrontSensor\\frontsensor_scripthost.exe"] = 5}})
check(runSetup() == false and failed:find("frontsensor_scripthost.exe", 1, true) and unzipped == nil, "script host that stays: no extraction")
-- The comparison tool belongs to Tools too.
install({args = {s = true, components = "FrontAPC.Tools"},
         stopErrors = {[INSTALL .. "\\Tools\\frontsensor_paracmp.exe"] = 5}})
check(runSetup() == false and failed:find("frontsensor_paracmp.exe", 1, true) and unzipped == nil, "paracmp that stays: no extraction")

----------------------------------------------------------------------------------------------------
-- VC++ runtime and OPC core components (review round 1, P2)

install({args = {s = true}, vcRedistFails = true})
check(runSetup() == false and errors[#errors]:find("vc_redist.x64.exe", 1, true), "VC++ runtime still old: setup fails")
check(getReg(PRODUCT_KEY, "InstallPath") == INSTALL and getReg(UNINSTALL_KEY, "UninstallString") ~= nil,
      "a failure after extraction leaves a registered, repairable installation")
check(commandAt("service start") == nil, "service not started after the failure")
install({args = {s = true}, vcRuntime = "14.52.37029"})
check(runSetup() == true and commandAt("vc_redist.x64.exe") == nil, "current VC++ runtime kept")
install({args = {s = true}, opcFails = true})
check(runSetup() == false and errors[#errors]:find("GBDA_Install_Prereq_x64.msi", 1, true), "OPC still unusable: setup fails")
install({args = {s = true}})
check(runSetup() == true and commandAt("GBDA_Install_Prereq_x64.msi") and commandAt("GBDA_Install_Prereq_x86.msi"),
      "both OPC halves installed and verified")

----------------------------------------------------------------------------------------------------
-- PATH (review round 1, P2)

install({args = {s = true}})
runSetup()
setReg(ENV_KEY, "Path", "C:\\Windows")
commands = {}
AddToolsToPath()
check(commandAt("path " .. INSTALL .. "\\Tools") and getReg(PRODUCT_KEY, "ToolsPathAdded") == "1", "added and recorded")
install({args = {s = true}})
runSetup()
setReg(ENV_KEY, "Path", "C:\\Windows;" .. INSTALL .. "\\Tools\\")
commands = {}
AddToolsToPath()
check(commandAt("path ") == nil and getReg(PRODUCT_KEY, "ToolsPathAdded") == nil, "existing entry neither added nor recorded")

----------------------------------------------------------------------------------------------------
-- Uninstall

local function uninstall(options)
    reset(options)
    addFile(HOST .. "\\KeelHost.exe")
    addFile(HOST .. "\\keelhost.xml")
    addFile(HOST .. "\\keelhost.d\\020-frontsensor.xml")
    addFile(INSTALL .. "\\Redist\\vc_redist.x64.exe")
    addFile(INSTALL .. "\\Data\\fs01\\_config.zssm")
    for value, path in pairs(options.shortcuts or {}) do
        addFile(path)
        setReg(PRODUCT_KEY, value, path)
    end
    if options.shortcuts then setReg(PRODUCT_KEY, "StartMenuDir", MENU_DIR) end
    setReg(ENV_KEY, "Path", "C:\\Windows;" .. INSTALL .. "\\Tools\\;C:\\Tools")
    if options.pathAdded ~= false then setReg(PRODUCT_KEY, "ToolsPathAdded", "1") end
    if options.recorded then
        setReg(UNINSTALL_KEY, "UninstallString", "\"" .. INSTALL .. "\\Uninstall\\UnInstall.exe\"")
    end
    if options.before then options.before() end
    assert(loadfile("projects/FrontAPCSetup/UnInstall/res/UnInstall.lua"))()
    OnInitialize()
    commands = {}
    PreSetup()
end

local OWN_SHORTCUTS = {DesktopShortcut = DECK_SHORTCUT, DesktopModelerShortcut = MODELER_SHORTCUT,
                       StartMenuDeckShortcut = MENU_DECK, StartMenuModelerShortcut = MENU_MODELER,
                       StartMenuUninstallShortcut = MENU_UNINSTALL}
uninstall({installed = ALL, recorded = ALL, services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"},
           HostVM = {"running", ROOT .. "\\KeelHost\\KeelHost.exe"}}, shortcuts = OWN_SHORTCUTS})
local stopAt, removeAt = commandAt("service stop FrontAPC"), commandAt("service remove FrontAPC")
check(stopAt and removeAt and stopAt < removeAt, "own service stopped and removed")
check(commandAt("service stop HostVM") == nil and commandAt("service remove HostVM") == nil and commandAt(ROOT) == nil, "the HostVM service of another product untouched")
for _, dir in ipairs({"Host", "Deck", "Modeler", "Tools", "Redist"}) do
    check(not exists(INSTALL .. "\\" .. dir), "removed " .. dir)
end
check(exists(INSTALL .. "\\Data\\fs01\\_config.zssm"), "instance data kept")
for value, path in pairs(OWN_SHORTCUTS) do
    check(not exists(path), "own shortcut removed: " .. value)
end
check(commandAt("delete " .. MENU_DIR), "empty Start menu folder removed")
check(registry[PRODUCT_KEY] == nil and registry[COMPONENTS_KEY] == nil and registry[UNINSTALL_KEY] == nil,
      "FrontAPC's registry entries removed")
check(commandAt("regdelkey Software\\FrontAPC") and commandAt("regdelkey Software\\TaijiControl") == nil
      and getReg(SHARED_KEY, "InstallPath") == ROOT, "another vendor's key untouched")
check(getReg(ENV_KEY, "Path") == "C:\\Windows;C:\\Tools", "PATH entry removed: " .. tostring(getReg(ENV_KEY, "Path")))
check(QueryByKey("UninstallError") == "", "no failure reported for a clean uninstall")
-- An entry that was in PATH before (no ownership record) stays.
uninstall({installed = ALL, recorded = ALL, pathAdded = false})
check(getReg(ENV_KEY, "Path") == "C:\\Windows;" .. INSTALL .. "\\Tools\\;C:\\Tools", "foreign PATH entry kept")
-- Only the directories of recorded components: a modeler-only installation leaves Host\ alone.
uninstall({installed = {"Common.Runtime", "FrontAPC.Modeler"}, recorded = {"Common.Runtime", "FrontAPC.Modeler"}})
check(not exists(INSTALL .. "\\Modeler") and exists(HOST .. "\\KeelHost.exe"), "unrecorded Host\\ kept")
-- Without a record nothing is deleted and the failure is reported.
uninstall({installed = ALL})
check(QueryByKey("UninstallError") ~= "" and exists(HOST .. "\\KeelHost.exe") and exists(INSTALL .. "\\Deck\\FrontAPC.exe"),
      "no record: nothing deleted")
-- A service that does not stop: nothing deleted, registration kept, failure reported.
uninstall({installed = ALL, recorded = ALL, services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}},
           stuckServices = {FrontAPC = true}})
check(QueryByKey("UninstallError"):find("FrontAPC", 1, true) and exists(HOST .. "\\KeelHost.exe")
      and getReg(PRODUCT_KEY, "InstallPath") == INSTALL and getReg(UNINSTALL_KEY, "UninstallString") ~= nil,
      "stuck service: nothing deleted, registration kept")
check(commandAt("service remove") == nil, "a running service is not removed")
-- The protected KeelBase worker is stopped with the rest of Host\, and kbase01's data stays.
uninstall({installed = ALL, recorded = ALL, services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}},
           before = function() addFile(INSTALL .. "\\Data\\kbase01\\kbase_server.json") end})
check(commandAt("stop " .. HOST .. "\\modules\\KeelBase\\guarded\\release\\keelbaseguard.exe") ~= nil
      and not exists(HOST) and exists(INSTALL .. "\\Data\\kbase01\\kbase_server.json"),
      "uninstall stops the KeelBase guard worker, removes Host\\, keeps kbase01's data")
uninstall({installed = ALL, recorded = ALL, services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}},
           stopErrors = {[HOST .. "\\modules\\KeelBase\\guarded\\release\\KeelHost.exe"] = 5}})
check(QueryByKey("UninstallError"):find("guarded", 1, true) and getReg(PRODUCT_KEY, "InstallPath") == INSTALL
      and exists(HOST .. "\\KeelHost.exe") and exists(INSTALL .. "\\Deck\\FrontAPC.exe")
      and commandAt("service remove") == nil, "a guard worker that stays: reported, service and registration kept, nothing deleted")
-- A leftover process in Host\ that cannot be stopped: the service stays registered, nothing deleted.
uninstall({installed = ALL, recorded = ALL, services = {FrontAPC = {"stopped", HOST .. "\\KeelHost.exe"}},
           stopErrors = {[HOST .. "\\KeelHost.exe"] = 5}})
check(QueryByKey("UninstallError"):find("KeelHost.exe", 1, true) and commandAt("service remove") == nil
      and exists(HOST .. "\\KeelHost.exe"), "leftover process: service kept, nothing deleted")
-- A directory that cannot be deleted (a file in use): registration and shortcuts kept, then a retry
-- with the file released finishes the job.
uninstall({installed = ALL, recorded = ALL, services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}},
           deleteFails = {INSTALL .. "\\Deck"}, shortcuts = OWN_SHORTCUTS})
check(QueryByKey("UninstallError"):find(INSTALL .. "\\Deck", 1, true), "delete failure reported: " .. QueryByKey("UninstallError"))
check(getReg(PRODUCT_KEY, "InstallPath") == INSTALL and getReg(UNINSTALL_KEY, "UninstallString") ~= nil
      and exists(DECK_SHORTCUT), "registration and shortcuts kept for the retry")
check(not exists(HOST) and registry[lower("SYSTEM\\CurrentControlSet\\Services\\FrontAPC")] == nil, "service removed before the failure")
deleteFails = {}
commands = {}
PreSetup()
check(QueryByKey("UninstallError") == "" and not exists(INSTALL .. "\\Deck") and not exists(DECK_SHORTCUT)
      and registry[PRODUCT_KEY] == nil, "retry finishes the uninstall")
-- A service that cannot be removed (still marked for deletion): reported, registration kept.
uninstall({installed = ALL, recorded = ALL, services = {FrontAPC = {"stopped", HOST .. "\\KeelHost.exe"}},
           stuckServices = {FrontAPC = true}})
check(QueryByKey("UninstallError"):find("FrontAPC", 1, true) and exists(HOST .. "\\KeelHost.exe")
      and getReg(PRODUCT_KEY, "InstallPath") == INSTALL, "service not removed: nothing deleted")

-- A shortcut path recorded outside the public desktop and Start menu is not deleted.
uninstall({installed = ALL, recorded = ALL, shortcuts = {DesktopShortcut = "D:\\Elsewhere\\FrontAPC.lnk"}})
check(exists("D:\\Elsewhere\\FrontAPC.lnk"), "recorded shortcut outside the shortcut folders kept")
-- A service of that name that runs another installation's KeelHost is not touched.
uninstall({installed = ALL, recorded = ALL, services = {FrontAPC = {"running", "D:\\Other\\Host\\KeelHost.exe"}}})
check(commandAt(SERVICE_COMMAND) == nil and not exists(HOST), "other installation's service untouched")

----------------------------------------------------------------------------------------------------
-- Review round 2

-- Runs the uninstaller on the state the test left (no reset).
local function runUninstaller()
    assert(loadfile("projects/FrontAPCSetup/UnInstall/res/UnInstall.lua"))()
    OnInitialize()
    commands = {}
    PreSetup()
end

-- P1: a stale FrontAPC record naming another product's install path is not a repair. The shared
-- Uninstall\UnInstall.exe there is no evidence either.
install({args = {s = true, path = ROOT}, recorded = {"Common.Runtime", "FrontAPC.Server"}, recordedPath = ROOT,
         marker = false})
addFile(ROOT .. "\\Uninstall\\UnInstall.exe")
addFile(ROOT .. "\\Host\\KeelHost.exe")
check(runSetup() == false and failed:find(ROOT, 1, true) and unzipped == nil, "stale record on TaijiControl's root refused: " .. tostring(failed))
check(commandAt("secure ") == nil and commandAt("stop ") == nil and commandAt("reg ") == nil and commandAt("write ") == nil,
      "nothing changed for the conflicting record")
-- Even with a FrontAPC marker there: another product's path is refused in every branch.
install({args = {s = true, path = ROOT}, recorded = {"Common.Runtime"}, recordedPath = ROOT})
check(runSetup() == false and failed:find(ROOT, 1, true) and unzipped == nil, "live record on another product's path refused")
-- The recorded path without a matching marker, service or emptiness: its files are not provably FrontAPC's.
install({args = {s = true}, recorded = {"Common.Runtime", "FrontAPC.Server"}, marker = false})
addFile(INSTALL .. "\\Uninstall\\UnInstall.exe")
addFile(INSTALL .. "\\Host\\other.dll")
check(runSetup() == false and failed:find("Host\\", 1, true) and unzipped == nil, "unproven recorded path refused: " .. tostring(failed))
install({args = {s = true}, recorded = {"Common.Runtime"}})
contents[lower(INSTALL .. "\\FrontAPC.install")] = "FrontAPC another-id\n"
addFile(INSTALL .. "\\Host\\other.dll")
check(runSetup() == false and unzipped == nil, "a marker of another install id proves nothing")
-- A recorded service that runs another directory's KeelHost proves nothing about this one.
install({args = {s = true}, installed = LIVE, recorded = LIVE, marker = false,
         services = {FrontAPC = {"stopped", "D:\\Other\\Host\\KeelHost.exe"}}})
check(CheckInstallPathOwnership() == nil, "service of another directory: path not proven")
-- The recorded service running this path's KeelHost proves it (marker lost): upgrade, marker rewritten.
install({args = {s = true}, installed = LIVE, recorded = LIVE, marker = false,
         services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}}})
check(runSetup() == true and contents[lower(INSTALL .. "\\FrontAPC.install")] == "FrontAPC test-id\n",
      "service-proven upgrade rewrites the marker")
-- The marker is written, and read back, before extraction; an interrupted run is then an upgrade.
install({args = {s = true}})
StartSetup()
local markerAt, unzipAt2 = commandAt("write " .. INSTALL .. "\\FrontAPC.install"), commandAt("unzip ")
local id = getReg(PRODUCT_KEY, "InstallId")
check(markerAt and unzipAt2 and markerAt < unzipAt2 and id and contents[lower(INSTALL .. "\\FrontAPC.install")] == "FrontAPC " .. id .. "\n",
      "marker with the recorded install id written before extraction")
install({args = {s = true}, markerWriteFails = true})
check(runSetup() == false and failed:find("FrontAPC.install", 1, true) and unzipped == nil, "marker that cannot be written: no extraction")

-- P1: replacing a stale record starts a new one. The old installation (all components, PATH entry,
-- shortcuts) is gone; the new one, at another path, has only the modeler.
install({args = {s = true, path = INSTALL, components = "FrontAPC.Modeler"}, recorded = ALL, recordedPath = "D:\\Gone",
         marker = false, pathValue = "C:\\Windows;D:\\Gone\\Tools"})
setReg(PRODUCT_KEY, "ToolsPathAdded", "1")
setReg(PRODUCT_KEY, "DesktopShortcut", DECK_SHORTCUT)
addFile(DECK_SHORTCUT)
check(runSetup() == true, "stale record replaced by a modeler-only install: " .. tostring(failed) .. table.concat(errors, ";"))
local recordedNow = {}
for _, key in ipairs(ALL) do
    if getReg(COMPONENTS_KEY, key) ~= nil then table.insert(recordedNow, key) end
end
check(table.concat(recordedNow, ",") == "Common.Runtime,FrontAPC.Modeler", "new record names only this run: " .. table.concat(recordedNow, ","))
check(getReg(COMPONENTS_KEY, "FrontAPC.Server") == nil and getReg(PRODUCT_KEY, "ToolsPathAdded") == nil, "no Server, no PATH ownership inherited")
check(getReg(PRODUCT_KEY, "InstallId") ~= "test-id", "a new install id")
check(getReg(ENV_KEY, "Path") == "C:\\Windows", "the old installation's own PATH entry removed: " .. tostring(getReg(ENV_KEY, "Path")))
check(not exists(DECK_SHORTCUT) and getReg(PRODUCT_KEY, "DesktopShortcut") == nil, "the old installation's KeelDeck shortcut removed")
-- The uninstaller then removes what this installation put there, and nothing it did not.
addFile(HOST .. "\\KeelHost.exe")
setReg(ENV_KEY, "Path", "C:\\Windows;" .. INSTALL .. "\\Tools")
runUninstaller()
check(QueryByKey("UninstallError") == "" and not exists(INSTALL .. "\\Modeler") and exists(HOST .. "\\KeelHost.exe"),
      "the uninstall of the replacement keeps Host\\: " .. QueryByKey("UninstallError"))
check(getReg(ENV_KEY, "Path") == "C:\\Windows;" .. INSTALL .. "\\Tools", "and the PATH entry it did not add")
check(commandAt("stop " .. INSTALL .. "\\Deck\\FrontAPC.exe") == nil
      and commandAt("stop " .. INSTALL .. "\\Deck\\KeelDeck.exe") == nil
      and commandAt("stop " .. HOST) == nil,
      "and stops no program of an unrecorded component")
check(not exists(INSTALL .. "\\FrontAPC.install") and registry[PRODUCT_KEY] == nil, "marker and record removed")
-- A marker the uninstaller could not delete does not block installing there again.
install({args = {s = true}})
addFile(INSTALL .. "\\FrontAPC.install")
addFile(INSTALL .. "\\Data\\fs01\\_config.zssm")
check(runSetup() == true, "leftover marker and Data\\ accepted")

-- P1: every record write is read back; a lost service name stops setup before extraction.
install({args = {s = true}, regWriteFails = {"Software\\FrontAPC|ServiceName"}})
check(runSetup() == false and failed:find("ServiceName", 1, true) and unzipped == nil, "service name not recorded: no extraction")
install({args = {s = true}, regWriteFails = {"Software\\FrontAPC\\Components|FrontAPC.Server"}})
check(runSetup() == false and unzipped == nil, "component not recorded: no extraction")
install({args = {s = true}, regWriteFails = {"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\FrontAPC|UninstallString"}})
check(runSetup() == false and errors[#errors]:find("UninstallString", 1, true) and commandAt("service start") == nil,
      "uninstall entry not written: setup fails before the service starts")
-- A PATH entry whose record cannot be written is taken out again.
install({args = {s = true}})
runSetup()
setReg(ENV_KEY, "Path", "C:\\Windows")
regWriteFails[lower("Software\\FrontAPC|ToolsPathAdded")] = true
AddToolsToPath()
check(getReg(ENV_KEY, "Path") == "C:\\Windows" and getReg(PRODUCT_KEY, "ToolsPathAdded") == nil, "unrecorded PATH entry taken out")

-- P1: a record naming another service (an early build's /service=) deletes nothing: removing
-- Host\ would leave that service behind.
uninstall({installed = ALL, recorded = ALL, serviceName = "FA2", services = {FA2 = {"running", HOST .. "\\KeelHost.exe"}}})
check(QueryByKey("UninstallError"):find("FA2", 1, true) and exists(HOST .. "\\KeelHost.exe")
      and exists(INSTALL .. "\\Deck\\FrontAPC.exe") and getReg(PRODUCT_KEY, "InstallPath") == INSTALL,
      "other service name recorded: nothing deleted, record kept")
check(#commands == 0 and QueryByKey("RecordError") ~= "", "nothing stopped; the native host is told before it starts")

-- Our service with the online service unrecorded: inconsistent, nothing deleted.
uninstall({installed = ALL, recorded = {"Common.Runtime", "FrontAPC.KeelDeck"},
           services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}}})
check(QueryByKey("UninstallError"):find("FrontAPC.Server", 1, true) and exists(INSTALL .. "\\Deck\\FrontAPC.exe"),
      "own service without a Server record: nothing deleted")

-- P2: an incomplete or unreadable record deletes nothing.
uninstall({installed = ALL, recorded = {}})
check(QueryByKey("UninstallError"):find("Common.Runtime", 1, true) and exists(INSTALL .. "\\Modeler\\FrontSensor.exe")
      and getReg(PRODUCT_KEY, "InstallPath") == INSTALL, "no components recorded: nothing deleted, InstallPath kept")
uninstall({installed = ALL, recorded = ALL, marker = false})
check(QueryByKey("UninstallError"):find("FrontAPC.install", 1, true) and exists(HOST .. "\\KeelHost.exe"), "no marker: nothing deleted")
uninstall({installed = ALL, recorded = ALL, regReadDenied = {"Software\\FrontAPC\\Components|FrontAPC.Modeler"}})
check(QueryByKey("UninstallError"):find("FrontAPC.Modeler", 1, true) and exists(INSTALL .. "\\Modeler\\FrontSensor.exe"),
      "unreadable record: nothing deleted")
uninstall({installed = ALL, regReadDenied = {"Software\\FrontAPC|InstallPath"}})
check(QueryByKey("UninstallError"):find("InstallPath", 1, true) and QueryByKey("InstallPath") == "", "unreadable install path")
-- PATH write-back and the final deletions are checked; a retry finishes.
uninstall({installed = ALL, recorded = ALL, regWriteFails = {ENV_KEY .. "|Path"}})
check(QueryByKey("UninstallError"):find("PATH", 1, true) and getReg(PRODUCT_KEY, "InstallPath") == INSTALL,
      "PATH not written back: record kept")
regWriteFails = {}
PreSetup()
check(QueryByKey("UninstallError") == "" and getReg(ENV_KEY, "Path") == "C:\\Windows;C:\\Tools", "retry removes the PATH entry")
uninstall({installed = ALL, recorded = ALL, regDeleteFails = {"Software\\FrontAPC"}})
check(QueryByKey("UninstallError"):find("Software\\FrontAPC", 1, true) and getReg(PRODUCT_KEY, "InstallPath") == INSTALL
      and exists(INSTALL .. "\\FrontAPC.install"), "product key not deleted: reported, record and marker kept")
regDeleteFails = {}
PreSetup()
check(QueryByKey("UninstallError") == "" and registry[PRODUCT_KEY] == nil and not exists(INSTALL .. "\\FrontAPC.install"),
      "retry removes the record and the marker")
uninstall({installed = ALL, recorded = ALL, regDeleteFails = {"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\FrontAPC"}})
check(QueryByKey("UninstallError") ~= "" and getReg(PRODUCT_KEY, "InstallPath") == INSTALL, "uninstall entry not deleted: record kept")

-- P2: client programs are stopped by PreSetup, after the record is checked, for recorded components only.
uninstall({installed = ALL})
check(#commands == 0 and QueryByKey("InstallPath") == "", "no record: no program stopped, no install path for the native check")
uninstall({installed = ALL, recorded = ALL})
for _, program in ipairs({"Deck\\FrontAPC.exe", "Deck\\KeelDeck.exe", "Modeler\\FrontSensor.exe", "Tools\\frontsensorctrl.exe", "Tools\\frontsensor_paracmp.exe"}) do
    check(commandAt("stop " .. INSTALL .. "\\" .. program), "stopped: " .. program)
end
uninstall({installed = ALL, recorded = ALL, stopErrors = {[INSTALL .. "\\Deck\\FrontAPC.exe"] = 5}})
check(QueryByKey("UninstallError"):find("FrontAPC.exe", 1, true) and exists(INSTALL .. "\\Deck\\FrontAPC.exe")
      and commandAt("service stop") == nil, "FrontAPC client that stays: nothing else done")

-- P3: one spelling of the install path.
for _, path in ipairs({"C:\\PROGRA~1\\FrontAPC", "C:\\FrontAPC\\..\\Other", "C:\\FrontAPC.", "C:\\FrontAPC \\x",
                       "C:\\\\FrontAPC", "C:\\.\\FrontAPC", "\\\\server\\share\\FrontAPC"}) do
    install({args = {s = true, path = path}})
    check(runSetup() == false and unzipped == nil and failed ~= nil, "path refused: " .. path)
end
install({args = {s = true, path = "D:\\Program Files\\FrontAPC (x64)"}})
StartSetup()
check(ui.text["pathedit"] == "D:\\Program Files\\FrontAPC (x64)" and unzipped ~= nil and failed == nil,
      "an ordinary long path accepted: " .. tostring(failed))

----------------------------------------------------------------------------------------------------
-- Review round 3

-- P1: the service name is FrontAPC whatever the record says; the record naming another service is
-- refused by setup and uninstaller alike (round 4 tightens what counts as certain, below).
-- A record with ServiceName=FrontAPC and no service referring to Host\ besides FrontAPC: repair
-- (modeler only), then uninstall, removes the service with Host\.
install({args = {s = true, components = "FrontAPC.Modeler"}, installed = ALL, recorded = ALL,
         services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}}})
addFile(HOST .. "\\KeelHost.exe")
check(runSetup() == true and getReg(PRODUCT_KEY, "ServiceName") == "FrontAPC", "repair keeps FrontAPC")
runUninstaller()
check(QueryByKey("UninstallError") == "" and registry[lower("SYSTEM\\CurrentControlSet\\Services\\FrontAPC")] == nil
      and not exists(HOST), "uninstall after the repair removes the service")
-- A live installation recorded with another service name is not repaired: refused before any change,
-- and the uninstaller refuses too.
install({args = {s = true}, installed = ALL, recorded = ALL, serviceName = "FA2",
         services = {FA2 = {"running", HOST .. "\\KeelHost.exe"}}})
check(runSetup() == false and failed:find("FA2", 1, true) and unzipped == nil and commandAt("reg ") == nil
      and commandAt("stop ") == nil and commandAt("secure ") == nil, "record with service FA2: repair refused")
check(getReg(PRODUCT_KEY, "ServiceName") == "FA2" and serviceStates.FA2 == "running", "record and FA2 untouched")
runUninstaller()
check(QueryByKey("UninstallError"):find("FA2", 1, true) and exists(INSTALL .. "\\" .. MARKERS["FrontAPC.Server"]), "and not uninstalled either")

-- P2: a stale record of the same path (no marker, no service, empty directory) does not narrow the
-- defaults of the fresh install that replaces it.
install({args = {s = true}, recorded = {"Common.Runtime", "FrontAPC.Modeler"}, marker = false})
check(selection() == table.concat(ALL, ","), "stale same-path record: all components by default: " .. selection())
check(runSetup() == true and getReg(COMPONENTS_KEY, "FrontAPC.Server") ~= nil and getReg(COMPONENTS_KEY, "FrontAPC.Tools") ~= nil,
      "and all of them installed and recorded")
-- A proven record keeps its selection (plus KeelDeck) on upgrade.
install({args = {s = true}, installed = {"Common.Runtime", "FrontAPC.Modeler"}, recorded = {"Common.Runtime", "FrontAPC.Modeler"}})
check(selection() == "Common.Runtime,FrontAPC.KeelDeck,FrontAPC.Modeler", "upgrade keeps the recorded selection: " .. selection())
-- /components still wins over a stale record.
install({args = {s = true, components = "FrontAPC.Tools"}, recorded = {"Common.Runtime", "FrontAPC.Modeler"}, marker = false})
check(selection() == "Common.Runtime,FrontAPC.Tools", "explicit /components kept: " .. selection())

-- P2: a record holding only the PATH mark is a record: the mark is cleared, not inherited, and the
-- PATH entry it cannot be tied to stays.
install({args = {s = true, components = "FrontAPC.Modeler"}, pathValue = "C:\\Windows;" .. INSTALL .. "\\Tools"})
setReg(PRODUCT_KEY, "ToolsPathAdded", "1")
check(runSetup() == true and getReg(PRODUCT_KEY, "ToolsPathAdded") == nil, "orphan PATH mark cleared: " .. tostring(failed))
check(getReg(ENV_KEY, "Path") == "C:\\Windows;" .. INSTALL .. "\\Tools", "the PATH entry is not inferred to be FrontAPC's")
runUninstaller()
check(QueryByKey("UninstallError") == "" and getReg(ENV_KEY, "Path") == "C:\\Windows;" .. INSTALL .. "\\Tools",
      "and the uninstaller keeps it")
-- Only a shortcut record left: cleared as well, the shortcut it names removed.
install({args = {s = true, components = "FrontAPC.Modeler"}})
setReg(PRODUCT_KEY, "DesktopShortcut", DECK_SHORTCUT)
addFile(DECK_SHORTCUT)
check(runSetup() == true and getReg(PRODUCT_KEY, "DesktopShortcut") == nil and not exists(DECK_SHORTCUT),
      "orphan shortcut record cleared")
-- An unreadable product key counts as a record: cleared (and the clearing checked), not skipped.
install({args = {s = true, components = "FrontAPC.Modeler"}, regReadDenied = {"Software\\FrontAPC|*"}})
check(RecordKeysExist() == true, "a product key that cannot be opened may hold a record")
install({args = {s = true, components = "FrontAPC.Modeler"}})
check(RecordKeysExist() == false, "no keys: no record")

----------------------------------------------------------------------------------------------------
-- Review round 4: service ownership must be certain before Host\ or the record is touched

-- Nothing of these changes anything: no record write, no ACL, no process stopped, no deletion.
local function untouched()
    return unzipped == nil and commandAt("reg ") == nil and commandAt("secure ") == nil and commandAt("stop ") == nil
        and commandAt("delete ") == nil and commandAt(SERVICE_COMMAND) == nil and commandAt("write ") == nil
end
local function uninstallerUntouched()
    return exists(INSTALL .. "\\" .. MARKERS["FrontAPC.Server"]) and getReg(PRODUCT_KEY, "InstallPath") == INSTALL
        and getReg(UNINSTALL_KEY, "UninstallString") ~= nil and commandAt("stop ") == nil and commandAt("delete ") == nil
        and commandAt(SERVICE_COMMAND) == nil
end

-- The early build's FA2 service, its name lost from the record: repair and uninstall both refuse,
-- before anything is changed, one after the other.
local FA2 = {FA2 = {"running", HOST .. "\\KeelHost.exe"}}
uninstall({installed = ALL, recorded = ALL, serviceName = false, services = FA2})
check(QueryByKey("UninstallError"):find("FA2", 1, true) and uninstallerUntouched(), "lost FA2 name: uninstall refused")
install({args = {s = true, components = "FrontAPC.Modeler"}, installed = ALL, recorded = ALL, serviceName = false, services = FA2})
check(runSetup() == false and failed:find("FA2", 1, true) and untouched() and getReg(PRODUCT_KEY, "ServiceName") == nil,
      "lost FA2 name: repair refused, no FrontAPC written: " .. tostring(failed))
setReg(UNINSTALL_KEY, "UninstallString", "\"" .. INSTALL .. "\\Uninstall\\UnInstall.exe\"")
runUninstaller()
check(QueryByKey("UninstallError"):find("FA2", 1, true) and uninstallerUntouched() and serviceStates.FA2 == "running",
      "and the uninstall after it still refuses; FA2 untouched")
-- FA2 next to a recorded FrontAPC: Host\ is referred to by a service that is not FrontAPC.
local BOTH = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}, FA2 = {"stopped", HOST .. "\\KeelHost.exe"}}
uninstall({installed = ALL, recorded = ALL, services = BOTH})
check(QueryByKey("UninstallError"):find("FA2", 1, true) and uninstallerUntouched(), "FrontAPC plus FA2: uninstall refused")
install({args = {s = true}, installed = ALL, recorded = ALL, services = BOTH})
check(runSetup() == false and failed:find("FA2", 1, true) and untouched(), "FrontAPC plus FA2: setup refused")
-- A service referring to Host\ through its parameters (not ImagePath) counts too.
uninstall({installed = ALL, recorded = ALL, services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}},
           before = function()
               setReg("SYSTEM\\CurrentControlSet\\Services\\Wrapper", "ImagePath", "C:\\Windows\\srvany.exe")
               setReg("SYSTEM\\CurrentControlSet\\Services\\Wrapper", "Application", HOST .. "\\KeelHost.exe")
           end})
check(QueryByKey("UninstallError"):lower():find("wrapper", 1, true), "a wrapper service naming Host\\ refuses: " .. QueryByKey("UninstallError"))
-- The service name cannot be read: refused, even though it may well be FrontAPC.
uninstall({installed = ALL, recorded = ALL, services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}},
           regReadDenied = {"Software\\FrontAPC|ServiceName"}})
check(uncertainLogged(QueryByKey("UninstallError"), "ServiceName") and uninstallerUntouched()
      and serviceStates.FrontAPC == "running", "unreadable ServiceName: uninstall refused")
install({args = {s = true}, installed = ALL, recorded = ALL, services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}},
         regReadDenied = {"Software\\FrontAPC|ServiceName"}})
check(runSetup() == false and uncertainLogged(failed, "ServiceName") and untouched(), "unreadable ServiceName: setup refused")
-- Unreadable is not missing: refused even with no service referring to Host\ at all.
uninstall({installed = ALL, recorded = ALL, regReadDenied = {"Software\\FrontAPC|ServiceName"}})
check(uncertainLogged(QueryByKey("UninstallError"), "ServiceName: error 5") and uninstallerUntouched(), "unreadable ServiceName, no service: uninstall refused")
install({args = {s = true}, installed = ALL, recorded = ALL, regReadDenied = {"Software\\FrontAPC|ServiceName"}})
check(runSetup() == false and uncertainLogged(failed, "ServiceName: error 5") and untouched(), "unreadable ServiceName, no service: setup refused")
-- The record lacks the name while FrontAPC refers to Host\: not certain either (the record has to be
-- restored); with no service referring to Host\ at all, it is.
uninstall({installed = ALL, recorded = ALL, serviceName = false, services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}}})
check(QueryByKey("UninstallError"):find("ServiceName", 1, true) and uninstallerUntouched(), "missing name with FrontAPC: refused")
install({args = {s = true}, installed = ALL, recorded = ALL, serviceName = false, services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}}})
check(runSetup() == false and untouched(), "missing name with FrontAPC: setup refused")
uninstall({installed = ALL, recorded = ALL, serviceName = false})
check(QueryByKey("UninstallError") == "" and not exists(HOST), "missing name, no service anywhere near Host\\: uninstalled")
-- The services cannot be listed (reg.exe does not run, or fails): refused.
for _, mode in ipairs({"fails", "error"}) do
    uninstall({installed = ALL, recorded = ALL, services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}}, serviceList = mode})
    check(QueryByKey("UninstallError") ~= "" and uninstallerUntouched(), "services not listed (" .. mode .. "): uninstall refused")
    install({args = {s = true}, serviceList = mode})
    check(runSetup() == false and untouched(), "services not listed (" .. mode .. "): setup refused")
end
-- Another service name in a stale record (P3 of round 4): refused too, the record left as it is.
install({args = {s = true}, recorded = {"Common.Runtime"}, serviceName = "FA2", marker = false})
check(runSetup() == false and failed:find("FA2", 1, true) and untouched() and getReg(PRODUCT_KEY, "ServiceName") == "FA2",
      "stale record naming FA2: refused, record kept")
-- A fresh install where a leftover service other than FrontAPC points at the empty target: refused.
install({args = {s = true}, services = {FA2 = {"stopped", HOST .. "\\KeelHost.exe"}}})
check(runSetup() == false and failed:find("FA2", 1, true) and untouched(), "fresh install under FA2's Host\\: refused")
-- The ordinary cases still go: a fresh install, an upgrade, an uninstall.
install({args = {s = true}})
check(runSetup() == true and commandAt("capture ") ~= nil, "fresh install lists the services and goes on")
install({args = {s = true}, installed = LIVE, recorded = LIVE, services = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}}})
check(runSetup() == true, "upgrade goes on")

----------------------------------------------------------------------------------------------------
-- Review round 5: every spelling of Host\'s path counts, whole components only, and an incomplete
-- service list is no list

local SERVICES_KEY = "SYSTEM\\CurrentControlSet\\Services\\"
local FRONTAPC = {FrontAPC = {"running", HOST .. "\\KeelHost.exe"}}
-- Uninstalls (then repairs) FrontAPC with one more service whose value name holds text, and checks
-- whether both refuse, naming the service, before anything is changed, or both go on.
local function withService(label, name, valueName, text, refused, options)
    options = options or {}
    local function add()
        serviceCase[name:lower()] = name
        setReg(SERVICES_KEY .. name .. (options.subkey or ""), valueName, text)
    end
    local function logged()
        if options.logged == nil then return true end
        for _, line in ipairs(logs) do if line:lower():find(options.logged:lower(), 1, true) then return true end end
        return false
    end
    uninstall({installed = ALL, recorded = ALL, services = FRONTAPC, before = add, shortNames = options.shortNames})
    local message = QueryByKey("UninstallError")
    check(logged(), label .. ": uninstall logs " .. tostring(options.logged))
    if refused then
        check(message:find(name, 1, true) and (options.expect == nil or message:find(options.expect, 1, true))
              and uninstallerUntouched() and serviceStates.FrontAPC == "running",
              label .. ": uninstall refused: " .. message)
    else
        check(message == "" and not exists(HOST) and getReg(SERVICES_KEY .. name .. (options.subkey or ""), valueName) == text,
              label .. ": uninstalled, the other service kept: " .. message)
    end
    install({args = {s = true}, installed = LIVE, recorded = LIVE, services = FRONTAPC, shortNames = options.shortNames})
    add()
    local ok = runSetup()
    check(logged(), label .. ": setup logs " .. tostring(options.logged))
    if refused then
        check(ok == false and failed:find(name, 1, true) and untouched(), label .. ": setup refused: " .. tostring(failed))
    else
        check(ok == true, label .. ": setup goes on: " .. tostring(failed))
    end
end

-- P1: the spellings of Host\ a service may use, expanded and compared as paths.
local UNVERIFIED = "无法核实"
withService("REG_EXPAND_SZ %SystemDrive%", "FA2", "ImagePath", "%SystemDrive%\\FrontAPC\\Host\\KeelHost.exe daemon FA2", true)
withService("variable in lower case", "FA2", "ImagePath", "\"%systemdrive%\\frontapc\\host\\KeelHost.exe\" daemon FA2", true)
withService("quoted, with arguments", "FA2", "ImagePath", "\"C:\\FrontAPC\\Host\\KeelHost.exe\" daemon FA2 -x", true)
withService("unquoted, with arguments", "FA2", "ImagePath", "C:\\FrontAPC\\Host\\KeelHost.exe daemon FA2", true)
withService("Host\\ only as an argument", "FA2", "ImagePath", "C:\\Tools\\runner.exe --home=C:\\FrontAPC\\Host", true)
withService("Host\\ itself, quoted", "FA2", "AppDirectory", "\"C:\\FrontAPC\\Host\"", true, {subkey = "\\Parameters"})
withService("forward slashes, other case", "FA2", "ImagePath", "c:/FRONTAPC/host/KeelHost.exe", true)
withService("8.3 short name", "FA2", "ImagePath", "C:\\FRONTA~1\\Host\\KeelHost.exe", true, {shortNames = {[INSTALL] = "FRONTA~1"}})
withService("8.3 short name of Host\\", "FA2", "ImagePath", "C:\\FrontAPC\\HOST~1\\KeelHost.exe", true, {shortNames = {[HOST] = "HOST~1"}})
withService("trailing dot", "FA2", "ImagePath", "C:\\FrontAPC.\\Host\\KeelHost.exe", true)
withService("\\\\?\\ prefix", "FA2", "ImagePath", "\\\\?\\C:\\FrontAPC\\Host\\KeelHost.exe", true)
withService("\\??\\ prefix", "FA2", "ImagePath", "\\??\\C:\\FrontAPC\\Host\\KeelHost.exe", true)
withService("admin share", "FA2", "ImagePath", "\\\\localhost\\C$\\FrontAPC\\Host\\KeelHost.exe", true)
withService("REG_MULTI_SZ entry", "FA2", "Paths", {"C:\\Windows", "C:\\FrontAPC\\Host\\modules"}, true, {subkey = "\\Parameters"})
withService("non-ASCII service name", "前端服务", "ImagePath", "C:\\FrontAPC\\Host\\KeelHost.exe", true)
-- . and .. components are resolved by the text, as Windows does: into Host\ refuses, out of it does not.
withService(".. component", "FA2", "ImagePath", "C:\\FrontAPC\\Data\\..\\Host\\KeelHost.exe", true)
withService(". component", "FA2", "ImagePath", "C:\\FrontAPC\\.\\Host\\KeelHost.exe", true)
withService(".. after the drive root", "FA2", "ImagePath", "C:\\..\\FrontAPC\\Host\\KeelHost.exe", true)
withService("two .. components", "FA2", "ImagePath", "\"C:\\FrontAPC\\Data\\a\\..\\..\\Host\\KeelHost.exe\" daemon FA2", true)
-- Resolving only adds: Host\ as written counts even when a .. then leaves it (the safe side).
withService(".. out of Host\\ (as written, still Host\\)", "Backup", "ImagePath", "C:\\FrontAPC\\Host\\..\\Tools\\runner.exe", true)
-- Review #41 round 2: each path resolved on its own; a .. in a later argument never takes back the
-- program path before it; doubled separators, blanks and single quotes in directory names.
withService("relative .. arguments after Host\\KeelHost.exe", "FA2", "ImagePath",
            "C:\\FrontAPC\\Host\\KeelHost.exe daemon FA2 --log ..\\..\\..\\Logs", true)
withService("quoted, relative .. arguments after it", "FA2", "ImagePath",
            "\"C:\\FrontAPC\\Host\\KeelHost.exe\" --log ..\\..\\Logs --cfg ..\\x", true)
withService("several paths in one Parameters value", "FA2", "Paths",
            "C:\\Tools\\a.exe;..\\..\\x;C:\\FrontAPC\\Data\\..\\Host\\modules;D:\\y\\..\\z", true, {subkey = "\\Parameters"})
withService("doubled separator before ..", "FA2", "ImagePath", "C:\\FrontAPC\\\\Data\\..\\Host\\KeelHost.exe", true)
withService("doubled separator then ..", "FA2", "ImagePath", "C:\\FrontAPC\\Data\\\\..\\Host\\KeelHost.exe", true)
withService("single quote in a directory name", "FA2", "ImagePath", "C:\\FrontAPC\\O'Brien\\..\\Host\\KeelHost.exe", true)
withService("blank in a directory name", "FA2", "ImagePath", "\"C:\\Program Files\\..\\FrontAPC\\Host\\KeelHost.exe\" -x ..", true)
withService("doubled separator only", "FA2", "ImagePath", "C:\\FrontAPC\\\\Host\\\\KeelHost.exe daemon FA2", true)
withService("resolved program path, relative .. arguments after it", "FA2", "ImagePath",
            "C:\\FrontAPC\\Data\\..\\Host\\KeelHost.exe daemon FA2 --log ..\\..\\..\\Logs", true)
withService(".. into a sibling", "Backup", "ImagePath", "C:\\FrontAPC\\Data\\..\\HostBackup\\KeelHost.exe", false)
withService("a later relative path naming Host", "Backup", "ImagePath", "C:\\FrontAPC\\Host2\\x.exe --log ..\\Host", false)
-- Review #41 round 1: another service's value that cannot be checked (an unexpanded variable left
-- before a path) does not stop anything; it is logged. A path in it that does name Host\ still counts.
withService("unexpanded variable", "FA2", "ImagePath", "%FRONTAPC_HOME%\\Host\\KeelHost.exe", false,
            {logged = "Service scan: not checked HKLM\\SYSTEM\\CurrentControlSet\\Services\\FA2\\ImagePath = %FRONTAPC_HOME%\\Host\\KeelHost.exe (an unexpanded variable)"})
withService("an unrelated service's log path on another drive", "VendorAgent", "LogPath", "D:\\Vendor\\%VENDOR_INSTANCE%\\Logs", false,
            {subkey = "\\Parameters", logged = "VendorAgent\\Parameters\\LogPath = D:\\Vendor\\%VENDOR_INSTANCE%\\Logs (an unexpanded variable)"})
withService("unexpanded variable beside Host\\", "FA2", "ImagePath", "%TOOLS%\\runner.exe --home=C:\\FrontAPC\\Host", true)
withService("unexpanded variable beside Host\\, in Parameters", "FA2", "Args", "C:\\FrontAPC\\Host\\KeelHost.exe -log %LOGROOT%\\fa2", true,
            {subkey = "\\Parameters"})

-- P2: a directory next to Host\ whose name starts the same is not Host\; nor is a file named so.
withService("sibling HostBackup\\", "Backup", "ImagePath", "\"C:\\FrontAPC\\HostBackup\\KeelHost.exe\" daemon Backup", false)
withService("sibling Host.old\\", "Backup", "ImagePath", "C:\\FrontAPC\\Host.old\\KeelHost.exe", false)
withService("sibling Host-2\\", "Backup", "ImagePath", "C:\\FrontAPC\\Host-2\\KeelHost.exe", false)
withService("file Host.exe", "Backup", "ImagePath", "C:\\FrontAPC\\Host.exe", false)
withService("another install's Host\\", "Backup", "ImagePath", "C:\\FrontAPC2\\Host\\KeelHost.exe", false)
withService("Host\\ below another directory", "Backup", "ImagePath", "C:\\Old\\FrontAPC\\Host\\KeelHost.exe", false)
withService("other drive", "Backup", "ImagePath", "D:\\FrontAPC\\Host\\KeelHost.exe", false)
withService("display text with a variable", "Backup", "DisplayName", "@frontapc.inf,%FrontAPC.SvcDesc%;FrontAPC helper", false)

-- P1/P3: a scan that did not finish, or whose output does not parse, leaves the services unknown.
for _, mode in ipairs({"garbage", "count", "noend", "afterend", "truncated", "timedout", "exit", "noown", "twoown", "lockedcount"}) do
    uninstall({installed = ALL, recorded = ALL, services = FRONTAPC, serviceList = mode})
    check(QueryByKey("UninstallError") ~= "" and uninstallerUntouched() and serviceStates.FrontAPC == "running",
          "scan output " .. mode .. ": uninstall refused: " .. QueryByKey("UninstallError"))
    install({args = {s = true}, installed = LIVE, recorded = LIVE, services = FRONTAPC, serviceList = mode})
    check(runSetup() == false and untouched(), "scan output " .. mode .. ": setup refused")
end

-- The scan is handed the install path whatever characters it has (the script's quoting, UTF-8 to
-- UTF-16), and finds Host\ there.
local ODD = "D:\\Front'APC 工具𝔽"
install({args = {s = true, path = ODD}})
StartSetup()
check(unzipped ~= nil and failed == nil and commandAt("capture ") ~= nil, "fresh install into " .. ODD .. ": " .. tostring(failed))
install({args = {s = true, path = ODD}})
serviceCase.fa2 = "FA2"
setReg(SERVICES_KEY .. "FA2", "ImagePath", "\"" .. ODD .. "\\Host\\KeelHost.exe\" daemon FA2")
StartSetup()
check(unzipped == nil and failed:find("FA2", 1, true) and untouched(), "a service under " .. ODD .. "\\Host refuses: " .. tostring(failed))

-- Both scripts' copies of the scan, called directly.
for _, load in ipairs({function() install({args = {s = true}}) end,
                       function() uninstall({installed = ALL, recorded = ALL}) end}) do
    load()
    serviceCase.fa2 = "FA2"
    setReg(SERVICES_KEY .. "FA2", "ImagePath", "\"" .. ODD .. "\\Host\\KeelHost.exe\" daemon FA2")
    setReg(SERVICES_KEY .. "Backup", "ImagePath", ODD .. "\\HostBackup\\KeelHost.exe")
    local scan, why = ServiceScan(ODD .. "\\Host", true)
    local names = {}
    for _, entry in ipairs(scan and scan.referring or {}) do table.insert(names, entry.name) end
    check(scan ~= nil and table.concat(names, ",") == "FA2" and #scan.maybe == 0 and ServiceRunsHost(scan) == "absent",
          "ServiceScan(" .. ODD .. "\\Host) = " .. (scan and table.concat(names, ",") or tostring(why)))
end


----------------------------------------------------------------------------------------------------
-- Review round 6: one judgement of the FrontAPC service, scan and action alike; unreadable keys

local FRONTAPC_KEY = SERVICES_KEY .. "FrontAPC"
local function frontapcImage(image)
    return function() setReg(FRONTAPC_KEY, "ImagePath", image) end
end
-- P1: FrontAPC's own ImagePath in another spelling of this Host\KeelHost.exe: the uninstaller stops
-- and removes it, then deletes Host\; setup upgrades it.
for _, case in ipairs({
        {"%SystemDrive% path", "%SystemDrive%\\FrontAPC\\Host\\KeelHost.exe daemon FrontAPC"},
        {"quoted %SystemDrive% path", "\"%SystemDrive%\\FrontAPC\\Host\\KeelHost.exe\" daemon FrontAPC"},
        {"8.3 short name", "C:\\FRONTA~1\\Host\\KeelHost.exe daemon FrontAPC", {[INSTALL] = "FRONTA~1"}},
        {"slashes and case", "\"c:/FRONTAPC/host/keelhost.EXE\" daemon FrontAPC"},
        {"\\\\?\\ prefix", "\\\\?\\C:\\FrontAPC\\Host\\KeelHost.exe daemon FrontAPC"},
        {"plain path", "C:\\FrontAPC\\Host\\KeelHost.exe daemon FrontAPC"}}) do
    for _, state in ipairs({"stopped", "running"}) do
        uninstall({installed = ALL, recorded = ALL, services = {FrontAPC = {state, HOST .. "\\KeelHost.exe"}},
                   before = frontapcImage(case[2]), shortNames = case[3]})
        check(QueryByKey("UninstallError") == "" and registry[lower(FRONTAPC_KEY)] == nil and serviceStates.FrontAPC == nil
              and not exists(HOST) and getReg(PRODUCT_KEY, "InstallPath") == nil,
              "FrontAPC as " .. case[1] .. " (" .. state .. "): stopped, removed, then Host deleted: " .. QueryByKey("UninstallError"))
    end
    install({args = {s = true}, installed = LIVE, recorded = LIVE, services = FRONTAPC, shortNames = case[3]})
    frontapcImage(case[2])()
    check(runSetup() == true and commandAt("service stop FrontAPC") ~= nil, "FrontAPC as " .. case[1] .. ": upgraded: " .. tostring(failed))
end
-- The marker lost, the record proven by FrontAPC running this Host\ in a %SystemDrive% spelling.
install({args = {s = true}, installed = LIVE, recorded = LIVE, services = FRONTAPC, marker = false})
frontapcImage("%SystemDrive%\\FrontAPC\\Host\\KeelHost.exe daemon FrontAPC")()
check(RecordProvesPath(INSTALL) == true, "the %SystemDrive% service proves the record")
-- A legacy HostVM.exe FrontAPC in a %SystemDrive% spelling is reconfigured in place.
install({args = {s = true}, installed = LIVE, recorded = LIVE, services = FRONTAPC})
frontapcImage("%SystemDrive%\\FrontAPC\\Host\\HostVM.exe daemon FrontAPC")()
check(runSetup() == true and commandAt("sc.exe config FrontAPC") ~= nil, "legacy HostVM.exe FrontAPC reconfigured: " .. tostring(failed))

-- FrontAPC referring to Host\ without running its KeelHost: refused before anything, both ways.
for _, image in ipairs({"C:\\FrontAPC\\Host\\tools\\other.exe daemon FrontAPC",
                        "C:\\Windows\\System32\\cmd.exe /c C:\\FrontAPC\\Host\\KeelHost.exe",
                        "%FRONTAPC_HOME%\\Host\\KeelHost.exe daemon FrontAPC",
                        "C:\\FrontAPC\\Data\\..\\Host\\KeelHost.exe daemon FrontAPC",
                        "\"C:\\FrontAPC\\Host\\KeelHost.exe daemon FrontAPC",
                        "C:\\FrontAPC\\Host\\KeelHost daemon FrontAPC",
                        -- Review #41 round 2: not exactly Host\\KeelHost.exe as written: in use, never elsewhere.
                        "C:\\FrontAPC\\\\Data\\..\\Host\\KeelHost.exe daemon FrontAPC",
                        "C:\\FrontAPC\\Data\\\\..\\Host\\KeelHost.exe daemon FrontAPC",
                        "C:\\FrontAPC\\O'Brien\\..\\Host\\KeelHost.exe daemon FrontAPC",
                        "C:\\FrontAPC\\\\Host\\KeelHost.exe daemon FrontAPC",
                        "C:\\FrontAPC\\Host\\\\KeelHost.exe daemon FrontAPC"}) do
    uninstall({installed = ALL, recorded = ALL, services = FRONTAPC, before = frontapcImage(image)})
    check(QueryByKey("UninstallError"):find("ImagePath", 1, true) and uninstallerUntouched()
          and serviceStates.FrontAPC == "running", "FrontAPC as " .. image .. ": uninstall refused: " .. QueryByKey("UninstallError"))
    install({args = {s = true}, installed = LIVE, recorded = LIVE, services = FRONTAPC})
    frontapcImage(image)()
    check(runSetup() == false and untouched(), "FrontAPC as " .. image .. ": setup refused: " .. tostring(failed))
end
-- FrontAPC whose settings hold a . or .. path, even one that resolves elsewhere: cannot be told, refused.
uninstall({installed = ALL, recorded = ALL, services = FRONTAPC, before = function()
    setReg(FRONTAPC_KEY, "ImagePath", "C:\\Tools\\srvany.exe")
    setReg(FRONTAPC_KEY .. "\\Parameters", "Application", "C:\\FrontAPC\\Data\\..\\..\\Other\\KeelHost.exe")
end})
check(QueryByKey("UninstallError") ~= "" and uninstallerUntouched(), "FrontAPC with a .. setting: refused: " .. QueryByKey("UninstallError"))
install({args = {s = true}, installed = LIVE, recorded = LIVE, services = FRONTAPC})
setReg(FRONTAPC_KEY, "ImagePath", "C:\\Tools\\srvany.exe")
setReg(FRONTAPC_KEY .. "\\Parameters", "Application", "C:\\FrontAPC\\Data\\..\\..\\Other\\KeelHost.exe")
check(runSetup() == false and (failed or ""):find("无法核实", 1, true) and untouched(),
      "FrontAPC with a .. setting: setup refused as unverifiable: " .. tostring(failed))
-- ServiceRunsHost alone, both scripts: an ImagePath that only resolves into Host\ is in use.
for _, load in ipairs({function() install({args = {s = true}}) end, function() uninstall({installed = ALL, recorded = ALL}) end}) do
    load()
    for _, image in ipairs({"C:\\FrontAPC\\\\Host\\KeelHost.exe daemon FrontAPC", "c:\\frontapc\\data\\..\\host\\keelhost.exe",
                            "%FRONTAPC_HOME%\\Host\\KeelHost.exe"}) do
        local scan = {own = {exists = true, image = image}, drive = "c", segments = {{"frontapc"}, {"host"}}, referring = {}, maybe = {}}
        check(ServiceRunsHost(scan) == "unknown", "ServiceRunsHost(" .. image .. ") = " .. tostring(ServiceRunsHost(scan)))
    end
    local scan = {own = {exists = true, image = "C:\\Other\\Host\\KeelHost.exe"}, drive = "c", segments = {{"frontapc"}, {"host"}}, referring = {}, maybe = {}}
    check(ServiceRunsHost(scan) == "elsewhere", "ServiceRunsHost of another directory: elsewhere")
end
-- FrontAPC whose wrapper settings name Host\ while ImagePath runs something elsewhere: refused too.
uninstall({installed = ALL, recorded = ALL, services = FRONTAPC, before = function()
    setReg(FRONTAPC_KEY, "ImagePath", "C:\\Tools\\srvany.exe")
    setReg(FRONTAPC_KEY .. "\\Parameters", "Application", HOST .. "\\KeelHost.exe")
end})
check(QueryByKey("UninstallError") ~= "" and uninstallerUntouched(), "FrontAPC wrapping Host\\: refused: " .. QueryByKey("UninstallError"))
-- FrontAPC running another directory's KeelHost, nothing of it naming this Host\: never stopped or
-- removed; Host\ goes.
uninstall({installed = ALL, recorded = ALL, services = FRONTAPC, before = frontapcImage("%SystemDrive%\\Other\\Host\\KeelHost.exe daemon FrontAPC")})
check(QueryByKey("UninstallError") == "" and commandAt(SERVICE_COMMAND) == nil and registry[lower(FRONTAPC_KEY)] ~= nil
      and not exists(HOST), "FrontAPC of another directory: kept, Host deleted")
install({args = {s = true}, installed = LIVE, recorded = LIVE, services = FRONTAPC})
frontapcImage("C:\\FrontAPC\\HostBackup\\KeelHost.exe daemon FrontAPC")()
check(runSetup() == false and failed:find("HostBackup", 1, true) and untouched(), "setup refuses FrontAPC of HostBackup\\: " .. tostring(failed))

-- Before Host\ is deleted a fresh scan must find no service referring to it: a scan that fails then,
-- or a service that refers to it then, keeps Host\ and the record.
for _, mode in ipairs({"failafterremove", "referafterremove"}) do
    uninstall({installed = ALL, recorded = ALL, services = FRONTAPC, serviceList = mode})
    check(QueryByKey("UninstallError") ~= "" and exists(HOST .. "\\KeelHost.exe") and getReg(PRODUCT_KEY, "InstallPath") == INSTALL
          and getReg(UNINSTALL_KEY, "UninstallString") ~= nil and commandAt("service remove FrontAPC") ~= nil,
          "rescan before deleting Host (" .. mode .. "): nothing deleted: " .. QueryByKey("UninstallError"))
end
-- The rescan that fails says what was done (the service is gone) and what was not, the cause in the log.
uninstall({installed = ALL, recorded = ALL, services = FRONTAPC, serviceList = "failafterremove"})
local rescanMessage = QueryByKey("UninstallError")
local rescanLogged = false
for _, line in ipairs(logs) do if line:find("Service scan failed: PowerShell could not run (error 5)", 1, true) then rescanLogged = true end end
check((rescanMessage:find("FrontAPC 服务已删除", 1, true) or rescanMessage:find("The FrontAPC service was removed", 1, true))
      and not rescanMessage:find("不删除任何东西", 1, true) and not rescanMessage:find("deletes nothing", 1, true) and rescanLogged,
      "failed rescan: the message says the service was removed: " .. rescanMessage)
-- With no FrontAPC service to remove, a failed rescan does not claim one was removed.
uninstall({installed = ALL, recorded = ALL, serviceList = "failrescan"})
local keptMessage = QueryByKey("UninstallError")
check((keptMessage:find("没有删除程序目录", 1, true) or keptMessage:find("program directories were not deleted", 1, true))
      and not keptMessage:find("服务已删除", 1, true) and not keptMessage:find("service was removed", 1, true)
      and commandAt("service remove") == nil and exists(HOST .. "\\KeelHost.exe") and getReg(PRODUCT_KEY, "InstallPath") == INSTALL,
      "failed rescan, no service removed: directories and record kept: " .. keptMessage)
-- A scan that fails only after setup installed the service (the last check) still logs why.
install({args = {s = true}, serviceList = "failafterinstall"})
local installedOk = runSetup()
local lastScanLogged, failedScans = false, 0
for _, line in ipairs(logs) do
    if line:find("Service scan failed: ", 1, true) then failedScans = failedScans + 1 end
    if line:find("Service scan failed: PowerShell could not run (error 5)", 1, true) then lastScanLogged = true end
end
check(installedOk == false and commandAt("service install FrontAPC") ~= nil and lastScanLogged and failedScans == 1
      and (errors[#errors] or ""):find("KeelHost.exe", 1, true),
      "scan failing after the service was installed: setup fails, cause logged once: " .. tostring(errors[#errors]))
-- A scan that fails before anything is logged once, not once per caller.
install({args = {s = true}, installed = LIVE, recorded = LIVE, services = FRONTAPC, serviceList = "fails"})
check(runSetup() == false, "failing scan: setup refused")
failedScans = 0
for _, line in ipairs(logs) do if line:find("Service scan failed: ", 1, true) then failedScans = failedScans + 1 end end
check(failedScans == 1, "failing scan logged once (" .. failedScans .. ")")
-- Without Server no Host\ is deleted, so no rescan either.
uninstall({installed = {"Common.Runtime", "FrontAPC.Modeler"}, recorded = {"Common.Runtime", "FrontAPC.Modeler"}, serviceList = "failafterremove"})
check(QueryByKey("UninstallError") == "", "no Host\\ to delete: no rescan needed")

-- P2 (revised after a field report): keys the scan cannot read decide nothing. Whatever the key
-- (a service key itself, Parameters or anything below it, a key of a service's own) and whatever the
-- reason (denied, a read error, deleted meanwhile), setup and the uninstaller go on, and the log
-- names the full key and the reason.
local function skipLogged(key, why)
    local want = ("Service scan: skipped HKLM\\SYSTEM\\CurrentControlSet\\Services\\" .. key .. " (" .. why .. ")"):lower()
    for _, line in ipairs(logs) do if line:lower():find(want, 1, true) then return true end end
    return false
end
for _, locked in ipairs({{"FA2", "denied"}, {"FA2", "error"}, {"FA2", "gone"}, {"FA2\\Parameters", "denied"},
                         {"FA2\\Parameters", "gone"}, {"FA2\\Parameters\\Sub", "denied"}, {"FA2\\Custom", "denied"},
                         {"FA2\\Custom", "error"}, {"mpssvc\\Parameters\\AppCs", "error"},
                         {"ExecutionContext\\Parameters\\Reserved\\ExecutionContextProfiles\\A\\B", "denied"},
                         {"FA2\\Parameters\\Security", "denied"}, {"FrontAPC\\Security", "denied"},
                         {"FrontAPC\\Parameters", "error"}}) do
    local keys = {[locked[1]] = locked[2]}
    local label = "unreadable " .. locked[1] .. " (" .. locked[2] .. ")"
    uninstall({installed = ALL, recorded = ALL, services = FRONTAPC, lockedKeys = keys})
    check(QueryByKey("UninstallError") == "" and not exists(HOST) and registry[lower(SERVICES_KEY .. "FrontAPC")] == nil
          and skipLogged(locked[1], locked[2]), label .. ": uninstalled, logged: " .. QueryByKey("UninstallError"))
    install({args = {s = true}, installed = LIVE, recorded = LIVE, services = FRONTAPC, lockedKeys = keys})
    check(runSetup() == true and skipLogged(locked[1], locked[2]), label .. ": setup goes on, logged: " .. tostring(failed))
end
-- What can be read still decides: a service whose readable values name Host\ refuses, however much
-- else of it is locked.
for _, case in ipairs({{"ImagePath", "", {["FA2\\Parameters"] = "denied", ["FA2\\Custom"] = "error"}},
                       {"Application", "\\Parameters", {["FA2\\Parameters\\Sub"] = "denied", ["FA2\\Security"] = "denied"}}}) do
    local before = function()
        serviceCase.fa2 = "FA2"
        setReg(SERVICES_KEY .. "FA2" .. case[2], case[1], HOST .. "\\KeelHost.exe daemon FA2")
    end
    uninstall({installed = ALL, recorded = ALL, services = FRONTAPC, lockedKeys = case[3], before = before})
    check(QueryByKey("UninstallError"):find("FA2", 1, true) and uninstallerUntouched() and serviceStates.FrontAPC == "running",
          "FA2 " .. case[1] .. " naming Host\\, the rest locked: uninstall refused: " .. QueryByKey("UninstallError"))
    install({args = {s = true}, installed = LIVE, recorded = LIVE, services = FRONTAPC, lockedKeys = case[3]})
    before()
    check(runSetup() == false and failed:find("FA2", 1, true) and untouched(),
          "FA2 " .. case[1] .. " naming Host\\, the rest locked: setup refused: " .. tostring(failed))
end
-- The one key that must be read: FrontAPC's own. When it exists but cannot be opened, neither setup
-- nor the uninstaller can tell whether it runs this Host\, so both stop with a short message, the key
-- in the log.
local function ownUnreadable(message, why)
    message = tostring(message)
    if not (message:find("无法读取 Windows 服务 FrontAPC 的注册表键", 1, true)
            or message:find("Cannot read the registry key of the Windows service FrontAPC", 1, true)) or #message > 220 then
        return false
    end
    for _, line in ipairs(logs) do
        if line:find("Service scan failed: cannot read HKLM\\SYSTEM\\CurrentControlSet\\Services\\FrontAPC (" .. why .. ")", 1, true) then
            return true
        end
    end
    return false
end
for _, why in ipairs({"denied", "error"}) do
    uninstall({installed = ALL, recorded = ALL, services = FRONTAPC, lockedKeys = {FrontAPC = why}})
    check(ownUnreadable(QueryByKey("UninstallError"), why) and uninstallerUntouched() and serviceStates.FrontAPC == "running"
          and exists(HOST .. "\\KeelHost.exe"), "FrontAPC's key " .. why .. ": uninstall refused: " .. QueryByKey("UninstallError"))
    install({args = {s = true}, installed = LIVE, recorded = LIVE, services = FRONTAPC, lockedKeys = {FrontAPC = why}})
    check(runSetup() == false and ownUnreadable(failed, why) and untouched(), "FrontAPC's key " .. why .. ": setup refused: " .. tostring(failed))
    install({args = {s = true}, lockedKeys = {FrontAPC = why}})
    StartSetup()
    check(unzipped == nil and ownUnreadable(failed, why), "FrontAPC's key " .. why .. ": fresh install refused: " .. tostring(failed))
end
-- A scan that fails says so in one short line; the cause is in the log.
uninstall({installed = ALL, recorded = ALL, services = FRONTAPC, serviceList = "exit"})
check(uncertainLogged(QueryByKey("UninstallError"), "PowerShell exit code 1"), "failed scan: short message, cause logged: " .. QueryByKey("UninstallError"))
install({args = {s = true}, installed = LIVE, recorded = LIVE, services = FRONTAPC, serviceList = "noend"})
check(runSetup() == false and uncertainLogged(failed, "output ends early"), "failed scan: short message, cause logged: " .. tostring(failed))
-- The keys Windows locks on Windows Server 2025 (once an allowlist, now just some of the unreadable
-- keys) are skipped, and logged.
local WINDOWS_LOCKED = {["mpssvc\\Parameters\\AppCs"] = "denied", ["BTHPORT\\Parameters\\Keys"] = "denied",
    ["mpssvc\\Parameters\\PortKeywords\\DHCP"] = "denied", ["NDIS\\Parameters\\Reserved"] = "denied",
    ["ExecutionContext\\Parameters\\Reserved\\ExecutionContextProfiles\\Balanced"] = "denied",
    ["PolicyAgent\\Parameters\\Cache"] = "denied", ["ADOVMPPackage\\Final"] = "denied",
    ["FA2\\Security"] = "denied", ["FA3\\Parameters"] = "gone"}
uninstall({installed = ALL, recorded = ALL, services = FRONTAPC, lockedKeys = WINDOWS_LOCKED})
local skippedLogged = 0
for _, line in ipairs(logs) do if line:find("Service scan: skipped", 1, true) then skippedLogged = skippedLogged + 1 end end
check(QueryByKey("UninstallError") == "" and not exists(HOST) and skippedLogged >= 9,
      "Windows' own locked keys skipped and logged (" .. skippedLogged .. "): " .. QueryByKey("UninstallError"))
install({args = {s = true}, installed = LIVE, recorded = LIVE, services = FRONTAPC, lockedKeys = WINDOWS_LOCKED})
check(runSetup() == true, "and setup goes on: " .. tostring(failed))

-- P3: the messages name where the value is; the log names where a value not checked is.
uninstall({installed = ALL, recorded = ALL, services = FRONTAPC, before = function()
    serviceCase.fa2 = "FA2"
    setReg(SERVICES_KEY .. "FA2\\Parameters", "Application", "%TOOLS%\\x.exe")
end})
local notChecked = false
for _, line in ipairs(logs) do
    if line:lower():find("service scan: not checked hklm\\system\\currentcontrolset\\services\\fa2\\parameters\\application = %tools%\\x.exe", 1, true) then
        notChecked = true
    end
end
check(QueryByKey("UninstallError") == "" and notChecked, "where the value not checked is: logged: " .. QueryByKey("UninstallError"))
uninstall({installed = ALL, recorded = ALL, services = FRONTAPC, before = frontapcImage("%TOOLS%\\x.exe daemon FrontAPC")})
check(QueryByKey("UninstallError"):find("ImagePath = %TOOLS%\\x.exe", 1, true), "where FrontAPC's unverifiable value is: " .. QueryByKey("UninstallError"))

-- The service as configured is checked by the same judgement: KeelHost not registering it, or sc.exe
-- not changing a legacy HostVM.exe service, fails setup.
install({args = {s = true}, failServiceConfig = true})
check(runSetup() == false and (errors[#errors] or ""):find("KeelHost.exe", 1, true), "service not configured: setup fails: " .. tostring(errors[#errors]))
install({args = {s = true}, installed = LIVE, recorded = LIVE, services = FRONTAPC, failServiceConfig = true})
frontapcImage("%SystemDrive%\\FrontAPC\\Host\\HostVM.exe daemon FrontAPC")()
check(runSetup() == false and commandAt("sc.exe config FrontAPC") ~= nil and (errors[#errors] or ""):find("KeelHost.exe", 1, true),
      "legacy service not reconfigured: setup fails: " .. tostring(errors[#errors]))

-- Both scripts' copies of the shared judgements, called directly (setup's second gate,
-- CheckServiceOwner, would hide a fault in its copy of ServiceOwnershipProblem).
local STRINGS = {SERVICE_UNCERTAIN = "uncertain %s", SERVICE_OTHER_RECORDED = "recorded %s", SERVICE_OTHER = "other %s %s %s",
                 SERVICE_UNVERIFIED = "unverified %s %s %s", SERVICE_UNRECORDED = "unrecorded %s %s", SERVICE_STILL_REFERS = "still %s %s %s",
                 SERVICE_RESCAN_UNCERTAIN = "rescan uncertain", SERVICE_RESCAN_FAILED = "rescan failed"}
for _, load in ipairs({function(o) install(o) end, function(o) uninstall(o) end}) do
    load({args = {s = true}, installed = ALL, recorded = ALL, services = FRONTAPC, serviceList = "fails"})
    check((ServiceOwnershipProblem(PRODUCT_KEY, HOST, STRINGS) or ""):find("^uncertain"), "scan failure: uncertain")
    check(HostStillServed(HOST, STRINGS, true) == "rescan uncertain" and HostStillServed(HOST, STRINGS) == "rescan failed",
          "rescan failure: the message by whether the service was removed")
    load({args = {s = true}, installed = ALL, recorded = ALL, services = FRONTAPC})
    setReg(PRODUCT_KEY, "ServiceName", "FrontAPC") service("FrontAPC", "running", HOST .. "\\KeelHost.exe")
    frontapcImage("C:\\FrontAPC\\Host\\tools\\other.exe daemon FrontAPC")()
    check((ServiceOwnershipProblem(PRODUCT_KEY, HOST, STRINGS) or ""):find("^unverified FrontAPC"), "FrontAPC running other.exe: unverified")
    check((HostStillServed(HOST, STRINGS) or ""):find("^still FrontAPC"), "rescan: FrontAPC still refers")
    load({args = {s = true}, installed = ALL, recorded = ALL, services = FRONTAPC})
    setReg(PRODUCT_KEY, "ServiceName", "FrontAPC") service("FrontAPC", "running", HOST .. "\\KeelHost.exe")   -- the uninstaller fixture already ran PreSetup
    check(ServiceOwnershipProblem(PRODUCT_KEY, HOST, STRINGS) == nil and ServiceRunsHost(ServiceScan(HOST)) == "keelhost",
          "FrontAPC running Host\\KeelHost.exe: certain")
    registry[lower(FRONTAPC_KEY)] = nil
    check(HostStillServed(HOST, STRINGS) == nil, "rescan: nothing refers any more")
    serviceCase.fa2 = "FA2"
    setReg(SERVICES_KEY .. "FA2", "ImagePath", HOST .. "\\KeelHost.exe daemon FA2")
    check((HostStillServed(HOST, STRINGS) or ""):find("^still FA2"), "rescan: another service still refers")
end

----------------------------------------------------------------------------------------------------
-- KeelDeck files an extraction could not replace (review round 2 of #43). KeelDeck is closed before
-- extraction, and setup fails with nothing changed when it cannot be; after setup, the installed
-- branding.ini and keeldeck_core.dll are compared with the packed ones, and a difference is only
-- logged and shown as a reminder: setup still succeeds and the service still starts.
local DECK_EXE_PATH = INSTALL .. "\\Deck\\FrontAPC.exe"
local LEGACY_DECK_EXE_PATH = INSTALL .. "\\Deck\\KeelDeck.exe"
local DECK_BRANDING = INSTALL .. "\\Deck\\branding.ini"
local DECK_CORE = INSTALL .. "\\Deck\\keeldeck_core.dll"
local BRANDING_PRINT, CORE_PRINT = "1188:0a1b2c3d", "12483072:4e5f6a7b"
local fingerprinted
local function deckSetup(prints, options)
    options = options or {args = {s = true}, installed = ALL, recorded = ALL, services = FRONTAPC}
    options.deckFingerprints = {BRANDING_PRINT, CORE_PRINT}
    install(options)
    fingerprinted = {}
    FileFingerprint = function(path)  -- the stand-in for reading the installed file
        table.insert(fingerprinted, path)
        local value = prints[lower(path)]
        if value == "unreadable" then return nil, "Permission denied" end
        return value
    end
    ui.text.errortiplab = nil
    return runSetup()
end
local function warned() return ui.text.errortiplab or "" end
local function loggedWarning()
    for _, line in ipairs(logs) do if line:find("[Warning]", 1, true) then return true end end
    return false
end
local function packed() return {[lower(DECK_BRANDING)] = BRANDING_PRINT, [lower(DECK_CORE)] = CORE_PRINT} end

check(deckSetup(packed()) == true and #fingerprinted == 2 and warned() == "" and not loggedWarning(),
      "upgrade, both Deck files the packed ones: checked, no warning")
check(commandAt("stop " .. DECK_EXE_PATH) ~= nil and commandAt("unzip ") ~= nil
      and commandAt("stop " .. DECK_EXE_PATH) < commandAt("unzip "),
      "a running KeelDeck is closed before extraction")

local prints = packed(); prints[lower(DECK_BRANDING)] = "1100:00000000"
check(deckSetup(prints) == true and warned():find(DECK_BRANDING, 1, true) and loggedWarning()
      and commandAt("service start FrontAPC") ~= nil and getReg(UNINSTALL_KEY, "UninstallString") ~= nil,
      "old branding.ini left: setup still succeeds, the service starts, a reminder names the file: " .. warned())
prints = packed(); prints[lower(DECK_CORE)] = "12483072:ffffffff"
check(deckSetup(prints) == true and warned():find(DECK_CORE, 1, true) and not warned():find(DECK_BRANDING, 1, true),
      "old keeldeck_core.dll left: setup succeeds with a reminder")
prints = packed(); prints[lower(DECK_CORE)] = "unreadable"
check(deckSetup(prints) == true and warned() == "" and not loggedWarning(),
      "a file that cannot be read: only logged as not checked, no reminder, setup succeeds")
local notChecked = false
for _, line in ipairs(logs) do if line:find("not checked", 1, true) and line:find(DECK_CORE, 1, true) then notChecked = true end end
check(notChecked, "the unreadable file is logged as not checked")
local realExists = installx.FilePathExists
installx.FilePathExists = function(path)  -- the extraction did not create branding.ini
    if lower(path) == lower(DECK_BRANDING) then return false end
    return realExists(path)
end
check(deckSetup(packed()) == true and warned():find(DECK_BRANDING, 1, true) and #fingerprinted == 1,
      "branding.ini missing after extraction: setup succeeds with a reminder: " .. warned())
installx.FilePathExists = realExists
check(deckSetup({}, {args = {components = "FrontAPC.Modeler", s = true}}) == true and #fingerprinted == 0,
      "KeelDeck not selected: nothing checked")
install({args = {s = true}, installed = ALL, recorded = ALL, services = FRONTAPC})
fingerprinted = {}
FileFingerprint = function(path) table.insert(fingerprinted, path) return nil end
check(runSetup() == true and #fingerprinted == 0, "source-tree Install.lua (no fingerprints): not checked")
for _, line in ipairs(commands) do
    check(not line:find("certutil", 1, true), "no external hashing program: " .. line)
end

-- A FrontAPC client that cannot be closed fails setup before anything is extracted or stopped.
install({args = {s = true}, installed = ALL, recorded = ALL, services = FRONTAPC,
         stopErrors = {[DECK_EXE_PATH] = 5}})
check(runSetup() == false and unzipped == nil and (errors[#errors] or ""):find("FrontAPC.exe", 1, true)
      and commandAt("service stop") == nil,
      "FrontAPC.exe cannot be closed: setup fails before extraction and the service is left running: " .. tostring(errors[#errors]))

-- Upgrading from an earlier build that shipped Deck\KeelDeck.exe: stop it before extraction,
-- remove the retired Deck\KeelDeck.exe, install Deck\FrontAPC.exe, and update shortcuts.
install({args = {s = true}, installed = ALL, recorded = ALL, services = FRONTAPC,
         files = {[LEGACY_DECK_EXE_PATH] = "old-exe"}})
check(runSetup() == true
      and commandAt("stop " .. LEGACY_DECK_EXE_PATH) ~= nil
      and commandAt("stop " .. LEGACY_DECK_EXE_PATH) < commandAt("unzip ")
      and not exists(LEGACY_DECK_EXE_PATH)
      and exists(DECK_EXE_PATH)
      and commandAt("shortcut " .. DECK_SHORTCUT .. " -> " .. DECK_EXE_PATH .. " (FrontAPC)") ~= nil,
      "upgrade from legacy Deck\\KeelDeck.exe stops and removes it, installs Deck\\FrontAPC.exe")

install({args = {s = true}, installed = ALL, recorded = ALL, services = FRONTAPC,
         files = {[LEGACY_DECK_EXE_PATH] = "old-exe"},
         stopErrors = {[LEGACY_DECK_EXE_PATH] = 5}})
check(runSetup() == false and unzipped == nil and (errors[#errors] or ""):find("KeelDeck.exe", 1, true)
      and commandAt("service stop") == nil,
      "running legacy Deck\\KeelDeck.exe that cannot be closed aborts before extraction")

-- Upgrading a legacy install that only has Deck\KeelDeck.exe (no Deck\FrontAPC.exe yet):
-- RefreshInstalledComponents recognizes it as installed, and when FrontAPC.KeelDeck is
-- not selected (e.g. Modeler-only update), legacy Deck\KeelDeck.exe is neither stopped nor removed.
install({args = {s = true, components = "FrontAPC.Modeler"},
         installed = {"Common.Runtime", "FrontAPC.Server", "FrontAPC.Modeler"},
         recorded = ALL, services = FRONTAPC,
         files = {[LEGACY_DECK_EXE_PATH] = "old-exe"}})
check(ComponentPresent("FrontAPC.KeelDeck") == true
      and runSetup() == true
      and commandAt("stop " .. LEGACY_DECK_EXE_PATH) == nil
      and exists(LEGACY_DECK_EXE_PATH)
      and not exists(DECK_EXE_PATH),
      "legacy-only Deck\\KeelDeck.exe is detected as installed and stays untouched when FrontAPC.KeelDeck is not selected")

-- Uninstalling an older installation where legacy Deck\KeelDeck.exe cannot be closed fails before stopping service.
uninstall({installed = ALL, recorded = ALL, services = FRONTAPC,
           files = {[LEGACY_DECK_EXE_PATH] = "old-exe"},
           stopErrors = {[LEGACY_DECK_EXE_PATH] = 5}})
check(QueryByKey("UninstallError"):find("KeelDeck.exe", 1, true)
      and commandAt("service stop") == nil
      and exists(LEGACY_DECK_EXE_PATH),
      "uninstall refuses when legacy Deck\\KeelDeck.exe cannot be closed: " .. QueryByKey("UninstallError"))

-- FileFingerprint itself, on real files (FNV-1a 32-bit test vectors; build_FrontAPCSetup.py's
-- file_fingerprint() is tested with the same ones).
install({args = {s = true}})
local temp = os.tmpname()
for _, case in ipairs({{"", "0:811c9dc5"}, {"a", "1:e40c292c"}, {"foobar", "6:bf9cf968"},
                       {string.rep("\0\255", 70000), nil}}) do
    local f = assert(io.open(temp, "wb")); f:write(case[1]); f:close()
    local value = FileFingerprint(temp)
    if case[2] then
        check(value == case[2], "FileFingerprint of " .. #case[1] .. " bytes: " .. tostring(value))
    else
        check(value and value:match("^140000:%x%x%x%x%x%x%x%x$"), "FileFingerprint across 64 KiB chunks: " .. tostring(value))
    end
end
os.remove(temp)
check(FileFingerprint(temp) == nil, "FileFingerprint of a missing file: nil")

print("FrontAPCSetup: " .. count .. " cases passed")
