-- InstallXpress base library
-- Automatically loaded into every installer Lua state before the project script.
-- Defines common constants and utility functions shared across all projects.
--
-- NOTE: The content of this file is also embedded as a C string literal in
-- LuaExtention.cpp (g_install_base_lua). Keep both in sync when editing.
-- TODO: Replace with CMake file(READ ...) to generate the C string automatically.

-- Registry root key indices (matches _hRootKeyID[] in LuaExtention.cpp)
HRootKey = {
    HKEY_CLASSES_ROOT   = 0,
    HKEY_CURRENT_USER   = 1,
    HKEY_LOCAL_MACHINE  = 2,
    HKEY_USERS          = 3,
    HKEY_CURRENT_CONFIG = 4,
}

-- Shell special-folder IDs for FilePathGetSpecialLocation()
CSIDL = {
    DESKTOP                 = 0,
    PROGRAMS                = 2,
    CONTROLS                = 3,
    PRINTERS                = 4,
    PERSONAL                = 5,
    FAVORITES               = 6,
    STARTUP                 = 7,
    RECENT                  = 8,
    SENDTO                  = 9,
    STARTMENU               = 11,
    MYDOCUMENTS             = 5,
    MYMUSIC                 = 13,
    MYVIDEO                 = 14,
    DESKTOPDIRECTORY        = 16,
    DRIVES                  = 17,
    NETWORK                 = 18,
    NETHOOD                 = 19,
    FONTS                   = 20,
    TEMPLATES               = 21,
    COMMON_STARTMENU        = 22,
    COMMON_PROGRAMS         = 23,
    COMMON_STARTUP          = 24,
    COMMON_DESKTOPDIRECTORY = 25,
    APPDATA                 = 26,
    PRINTHOOD               = 27,
    PROGRAM_FILES           = 38,
}

-- Run a batch file via cmd.exe; returns true on success.
-- Silently skips files that do not exist.
-- An NSSM registration belongs here only when both the wrapper and the wrapped
-- application match. Distinguish access failures and pending removal from absence.
function DataCollectorRegistration(root)
    local key = "SYSTEM\\CurrentControlSet\\Services\\TaiJiDataCollector"
    local image, kind, stage = installx.RegQueryValue(HRootKey.HKEY_LOCAL_MACHINE, key, "ImagePath")
    if image == nil and kind == 2 and stage == "key" then return "absent" end
    local app = installx.RegQueryValue(HRootKey.HKEY_LOCAL_MACHINE, key .. "\\Parameters", "Application")
    local function matches(value, relative)
        if type(value) ~= "string" then return false end
        value = value:match('^%s*"([^"]+)"%s*$') or value:match("^%s*(.-)%s*$")
        return value:gsub("/", "\\"):lower() == (root .. "\\TaiJiDataClient\\" .. relative):lower()
    end
    if not matches(image, "bin\\nssm.exe") or not matches(app, "DataCollector.exe") then return "conflict" end
    return "owned"
end

function DataCollectorState(root)
    local state = installx.ServiceState("TaiJiDataCollector")
    local registration = DataCollectorRegistration(root)
    if state == nil and registration == "absent" then return "absent" end
    if registration == "owned" and (state == "running" or state == "stopped") then return state end
    return "conflict"
end

-- Keep the vendor scripts unmodified. Redirect stdin so their final PAUSE
-- cannot hang setup. PAUSE can mask a failed NSSM command, so verify SCM too.
function RunDataCollectorBatch(root, remove)
    local dir = root .. "\\TaiJiDataClient\\"
    local path = dir .. (remove and "uninstall_TaijiDataCollector.bat" or "install_TaijiDataCollector.bat")
    if path:find('[%%"\r\n]') or not installx.FilePathExists(path) then return false end
    local state = DataCollectorState(root)
    if remove and state == "absent" then return true end
    if state == "conflict" or (not remove and state ~= "absent") then return false end
    local exit, _, _, _, timeout = installx.ProcessCaptureOutput('cmd.exe /d /v:off /s /c ""' .. path .. '" <nul"', 60)
    if exit ~= 0 or timeout then return false end
    for i = 1, 30 do
        if DataCollectorState(root) == (remove and "absent" or "running") then return true end
        installx.Sleep(200)
    end
    return false
end

-- Components packed unchanged from the Taiji release server; others maintain them. Setup never sets
-- permissions on their directories, which keep what they inherit from the install root. Earlier
-- installers did harden them, and the listed subdirectories (parents first): undo that, and only
-- that. Permissions the site set itself stay. A failure is logged and does not stop the setup.
VENDOR_DIRECTORIES = {
    {name = "TaiJiDataSvc", subdirs = {"data"}},
    {name = "TaiJiDataClient", subdirs = {"log", "log\\datacollector", "log\\dataviewer"}},
    {name = "TaiJiPYSim"},
    {name = "Tools"},
}

function RestoreVendorDirectories(root)
    for _, dir in ipairs(VENDOR_DIRECTORIES) do
        local path = root .. "\\" .. dir.name
        local restored, problem, code = installx.FilePathRestoreInheritance(path, dir.subdirs)
        if restored > 0 then
            installx.LogPrint("Inherited permissions restored: " .. path .. " (" .. restored .. " directories)")
        end
        if problem then
            installx.LogPrint("WARNING: cannot restore inherited permissions of " .. problem .. ", error " .. tostring(code))
        end
    end
end

function RunBatchFile(batchPath, waitSeconds)
    if not installx.FilePathExists(batchPath) then
        installx.LogPrint("Skip missing batch file: " .. batchPath)
        return false
    end
    local command = 'cmd.exe /S /C call "' .. batchPath .. '"'
    installx.LogPrint("RunBatchFile: " .. command)
    return installx.ProcessExecute(command, false, waitSeconds or 30)
end

-- Show an error message in the UI error label.
-- Projects may override this function.
function ErrorHint(msg)
    installx.LogPrint("[Error] " .. tostring(msg))
    installx.DuiText("errortiplab", tostring(msg))
    installx.DuiVisible("errortiplab", true)
end
