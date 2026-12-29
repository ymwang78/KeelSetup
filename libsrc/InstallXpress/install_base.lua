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

-- "paused" counts as running: NSSM reports it while it waits to start the collector again, which
-- exits at once until a site sets tag_csv_path in the official config.ini (empty as delivered).
-- NSSM itself runs then, holds its file and may start Python at any time.
function DataCollectorState(root)
    local state = installx.ServiceState("TaiJiDataCollector")
    local registration = DataCollectorRegistration(root)
    if state == nil and registration == "absent" then return "absent" end
    if registration == "owned" and state == "paused" then return "running" end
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
        if DataCollectorState(root) == (remove and "absent" or "running") then
            if not remove and installx.ServiceState("TaiJiDataCollector") == "paused" then
                installx.LogPrint("WARNING: TaiJiDataCollector is registered but its program exits; set tag_csv_path in "
                    .. dir .. "config.ini, then restart the service")
            end
            return true
        end
        installx.Sleep(200)
    end
    return false
end

-- Components packed unchanged from the Taiji release server; others maintain them. Setup does not
-- set permissions on their directories, which keep what they inherit from the install root. Earlier
-- installers did harden them, and the listed subdirectories (parents first): undo that, and only
-- that. Permissions the site set itself stay. A failure is logged and does not stop the setup.
-- TaiJiDataSvc\\data, the PostgreSQL cluster (password hashes, pg_hba.conf), is the exception: Users
-- get no access, so it is not listed and keeps the permissions it has.
VENDOR_DIRECTORIES = {
    {name = "TaiJiDataSvc"},
    {name = "TaiJiDataClient", subdirs = {"log", "log\\datacollector", "log\\dataviewer"}},
    {name = "TaiJiPYSim"},
}

local function RestoreInheritedPermissions(path, subdirs)
    local restored, problem, code = installx.FilePathRestoreInheritance(path, subdirs)
    if restored > 0 then
        installx.LogPrint("Inherited permissions restored: " .. path .. " (" .. restored .. " directories)")
    end
    if problem then
        installx.LogPrint("WARNING: cannot restore inherited permissions of " .. problem .. ", error " .. tostring(code))
    end
end

function RestoreVendorDirectories(root)
    for _, dir in ipairs(VENDOR_DIRECTORIES) do
        RestoreInheritedPermissions(root .. "\\" .. dir.name, dir.subdirs)
    end
end

-- TaiJiMPC_Projects, where the clients save projects by default, belongs to the users: it inherits
-- from the install root (the hardening of earlier installers is undone), and Users may modify what is
-- in it, files an administrator or the service made too. Whoever made it, it never stops the setup; a
-- link is left as it is. TaijiHost6 loads these projects as SYSTEM: the owner accepted that risk.
function OpenProjectsDirectory(root, create)
    local path = root .. "\\TaiJiMPC_Projects"
    if installx.FilePathExists(path) then
        RestoreInheritedPermissions(path)
    elseif not create then
        return
    end
    local ok, problem, code = installx.FilePathAllowUsersModify(path, true)
    if not ok then
        installx.LogPrint("WARNING: Users may not be able to save in " .. tostring(problem) .. ", error " .. tostring(code))
    end
end

-- Lets Users modify one file, or one directory and what is in it, that a program run by an ordinary
-- user writes; what is around it stays as it is. A failure is logged and does not stop the setup.
function AllowClientWrite(path, directory)
    local ok, problem, code = installx.FilePathAllowUsersModify(path, directory)
    if not ok then
        installx.LogPrint("WARNING: Users cannot write " .. tostring(problem) .. ", error " .. tostring(code))
    end
end

-- DataCollector, run by an ordinary user, saves its settings in the config.ini delivered beside it.
-- An administrator's setup extracted that file, so on Windows Server the inherited permissions do
-- not let Users change it. Runs after the extraction, on every setup, selected or not: earlier ones
-- left the file closed. Only this file is opened. A missing one is not created: an empty config.ini
-- would count as the site's own and keep the next setup from delivering the real one.
function AllowDataClientWrites(root)
    local config = root .. "\\TaiJiDataClient\\config.ini"
    if installx.FilePathExists(config) then AllowClientWrite(config, false) end
end

-- TaiJiOPCSim holds sample .ojp projects (ojp\Distillation.ojp) and simulator configs that an
-- ordinary user opens and modifies (TaiJiMPC5 creates a sibling .ojp.temp and writes .log beside
-- the .ojp even when opening it). Like TaiJiMPC_Projects, it inherits from the install root (the
-- hardening of earlier installers is undone), and Users may modify the directory and everything
-- below it that still inherits (links, hard links and site-protected subtrees stay as they are).
-- Created only when asked; when create is true (before archive extraction), nested reparse points
-- inside the tree are refused as well. Returns true when opened or absent, or false, problem, code.
function OpenOpcSimDirectory(root, create)
    local path = root .. "\\TaiJiOPCSim"
    if installx.FilePathExists(path) then
        RestoreInheritedPermissions(path)
    elseif not create then
        return true
    end
    local ok, problem, code = installx.FilePathAllowUsersModify(path, true, create == true)
    if not ok then
        installx.LogPrint("WARNING: Users cannot write " .. tostring(problem) .. ", error " .. tostring(code))
        return false, problem, code
    end
    return true
end

-- True when TaiJiDataSvc is there, except for the empty directory a setup that failed before
-- extracting it left (PrepareDataServiceDirectory). One that cannot be listed counts as installed:
-- it may hold a database.
function DataServiceInstalled(root)
    local path = root .. "\\TaiJiDataSvc"
    if not installx.FilePathExists(path) then return false end
    local files, dirs = installx.FilePathListFiles(path), installx.FilePathListDirs(path)
    if not files or not dirs or #files > 0 or #dirs > 1 then return true end
    if #dirs == 0 then return false end
    if dirs[1]:lower() ~= "data" then return true end
    files, dirs = installx.FilePathListFiles(path .. "\\data"), installx.FilePathListDirs(path .. "\\data")
    return not files or not dirs or #files > 0 or #dirs > 0
end

-- A new TaiJiDataSvc: data gives Users no access before the archive fills it. An installed one is
-- left as it is. Returns true, or false, the refused path and the Win32 error.
function PrepareDataServiceDirectory(root)
    if DataServiceInstalled(root) then return true end
    local path = root .. "\\TaiJiDataSvc"
    local ok, problem, code = installx.FilePathCreateInheriting(path)
    if ok then ok, problem, code = installx.FilePathSecure(path .. "\\data", false) end
    if ok then return true end
    return false, problem, code
end

-- The vendor directories this run fills: created with inherited permissions; one that exists keeps
-- its permissions, but a link or another user's directory is refused, since any user may create
-- directories in the root. Returns true, or false, the refused path and the Win32 error.
function PrepareVendorDirectories(root, names)
    for _, name in ipairs(names) do
        local ok, problem, code = installx.FilePathCreateInheriting(root .. "\\" .. name)
        if not ok then return false, problem, code end
    end
    return true
end

-- Our own program directories below the install root, with the subdirectories Users cannot read,
-- and the vendor data directory they cannot read either. TaiJiMPC5_Projects: the projects TaijiHost5
-- loads, Python code among them, as SYSTEM. TaiJiMPC_Projects and TaiJiOPCSim are not among them:
-- OpenProjectsDirectory, OpenOpcSimDirectory.
local HOST_PRIVATE = {"keelhost.d", "hostvm.d"}
local OWN_DIRECTORIES = {
    {name = "Common"}, {name = "Uninstall"}, {name = "WinPy313"}, {name = "Tools"},
    {name = "TaiJiMPC5"}, {name = "TaiJiMPC6"},
    {name = "TaijiHost5", private = HOST_PRIVATE}, {name = "TaijiHost6", private = HOST_PRIVATE},
    {name = "HostVM", private = HOST_PRIVATE}, {name = "HostVM5", private = HOST_PRIVATE},
    {name = "KeelHost", private = HOST_PRIVATE}, {name = "TaiJiMPC5_Projects"},
    {name = "TaiJiDataSvc\\data", closed = true},
}

-- The install root keeps (or, created here, gets) the permissions Windows gives it, so that the
-- vendor directories inherit those. Earlier installers hardened a root they created; that is undone
-- when its permissions are still exactly theirs. Our own directories may have been protected by
-- such a root alone: each that exists is secured itself first, and if one cannot be, the root stays
-- hardened. Below any root, those named in create (the ones this run fills) that do not exist yet are
-- created secured. Existing ones below a root that is not hardened keep their permissions, as before
-- (the site's users may have files there), but one that is a link or another user's is refused.
-- Returns true, or false, the refused path and the Win32 error.
function PrepareInstallRoot(root, create)
    root = root:gsub("/", "\\"):gsub("\\+$", "")
    local hardened, code = false, nil
    if not installx.FilePathExists(root) then
        installx.LogPrint("Makedir " .. root .. " ...")
        local ok, problem, code = installx.FilePathCreateInheriting(root)
        if not ok then return false, problem, code end
    elseif root:find("\\", 1, true) then  -- not a drive
        hardened, code = installx.FilePathIsHardened(root)
        if hardened == nil then
            installx.LogPrint("WARNING: cannot read the permissions of " .. root .. ", error " .. tostring(code))
        end
    end
    local wanted = {}
    for _, name in ipairs(create or {}) do wanted[name:lower()] = true end
    for _, dir in ipairs(OWN_DIRECTORIES) do
        local path = root .. "\\" .. dir.name
        local exists = installx.FilePathExists(path)
        if exists and wanted[dir.name:lower()] then
            local ok, problem, err = installx.FilePathCreateInheriting(path)  -- only checks it
            if not ok then return false, problem, err end
        end
        if (exists and hardened) or (not exists and wanted[dir.name:lower()]) then
            local ok, problem, err = installx.FilePathSecure(path, not dir.closed, dir.private)
            if not ok and not exists then return false, problem, err end
            if not ok then
                installx.LogPrint("WARNING: " .. root .. " stays hardened, cannot secure " .. tostring(problem) .. ", error " .. tostring(err))
                hardened = false
            end
        end
    end
    if hardened then RestoreInheritedPermissions(root) end
    return true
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
