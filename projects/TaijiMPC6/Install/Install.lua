-- HRootKey, CSIDL, RunBatchFile, ErrorHint are provided by the framework base library.
--
-- Command line (also for a silent /s install):
--   /path=<dir>         install root instead of the recorded one (Software\TaijiControl InstallPath)
--                       or C:\TaijiControl
--   /components=<list>  groups ("TaijiMPC") and items ("TaijiSim.PYSim") besides the required ones

-- Resource ID constants (mirrors resource.h)
local RES = {
    LICENSE  = 133,     -- IDR_REGCONTENT1
    LICENSE_EN = 143,   -- IDR_REGCONTENT_EN
    BACKGROUND = 138,   -- IDB_RES_BACKGROUND
    PNG_CN = 130,       -- IDB_RES_PNG
    PNG_EN = 142,       -- IDB_RES_PNG_EN
}

-- apps/KeelDeck/build_TaijiMPC6.py writes the release version here at build time and restores it afterwards.
local _VERSION = "5.2.41.3"
-- It also writes the file version of the Common\vcredist\vc_redist.x64.exe it packs: the programs
-- need at least the VC++ runtime of the toolset that built them, which is the one bundled.
local VC_REDIST_VERSION = "14.52.37029.0"
local _dirCompany = "C:\\TaijiControl"
local _dirExeHomeDir = _dirCompany .. "\\TaiJiMPC6"
local _dirExeFullPath = _dirCompany .. "\\TaiJiMPC6\\TaiJiMPC.exe"

local _bCustomPath = false

local _strResourceCN = {
	SETUP = "泰极MPC安装程序",
	CHOOSE_INSTALL_PATH = "选择安装路径",
	LICENSE = "安装许可协议",
	COMPONENTS = "选择安装组件",
	COMPONENTS_BACK = "返回",
	SPACE_NOT_ENOUGH = "系统空间不足",
	SPACE_HINT = "安装位置空间不足：需要约 %s，可用 %s，请另外选择安装位置",
	SPACE_LABEL = "所需空间约 %s，可用 %s",
	BAD_PATH = "安装路径必须是本机磁盘上的绝对路径: ",
	UNSAFE_PATH = "无法安全地使用安装目录（%s，错误 %s）：路径上或目录里有链接点，或者目录、或目录里的文件是其他用户创建的。请检查并删除它，或换一个目录",
	LOADING = "正在加载",
	PREPARING = "正在准备安装...",
	STOPPING_SERVICES = "正在停止服务...",
	INSTALL_FAILED = "安装失败",
	EXTRACT_START_FAILED = "无法启动组件解压，请检查安装包完整性后重试",
	SERVICE_STOP_FAILED = "无法停止需要暂停的服务 %s，请先手动停止该服务后重试",
	SERVICE_RESTART_FAILED = "已暂停的服务 %s 未能恢复运行，请手动启动该服务",
	SERVICE_IDENTITY_CHANGED = "服务 %s 的可执行路径已变更（%s），出于安全原因未自动重启，请人工核查",
	SERVICE_QUERY_FAILED = "无法查询服务 %s 的状态（错误 %s），不能确认它已停止或已恢复运行，请检查该服务",
	SERVICE_STOP_UNCONFIRMED = "已请求停止的服务 %s 仍未停止，暂无法恢复运行，请待其停止后手动启动该服务",
	SERVICE_OWNER_UNKNOWN = "Windows 服务 %s 已存在，但读不到它的可执行路径，无法确认它属于本安装目录，请先核查或删除该服务后重试",
	LICENSE_RES = RES.LICENSE,
	KEELHOST_CONFIG_FAILED = "无法生成 KeelHost 配置文件: ",
	KEELHOST_STALE_FAILED = "无法删除旧版本留下的宿主文件: ",
	SERVICE_TAKEN = "Windows 服务 %s 属于另一处安装（%s），请安装到那个目录或先处理该服务",
	SERVICE_CONFIG_FAILED = "Windows 服务 %s 配置未生效（当前指向 %s，期望 %s），请检查服务管理器是否占用并重试",
	MODULE_ARGS_UNREADABLE = "无法读取 Windows 服务 %s 的 --module-dir 参数（%s），为免丢失站点模块目录未修改该服务，请检查其 ImagePath 后重试",
	SERVICE_ROLLBACK_FAILED = "Windows 服务 %s 的原 ImagePath 未能恢复（应为 %s，当前 %s，%s），请手动恢复后重试",
	SERVICE_SWITCH_START_FAILED = "Windows 服务 %s 改用 TaijiHost.exe 后未能启动（状态 %s），旧版宿主文件均已保留",
	SERVICE_SWITCH_ROLLED_BACK = "已恢复其原 ImagePath：%s",
	SERVICE_ROLLBACK_CONFLICT = "Windows 服务 %s 的 ImagePath 已被改为 %s，不再是本安装写入的 TaijiHost.exe 命令行，为安全起见未改回其原 ImagePath（%s），也未启动该服务，请人工核查",
	SERVICE_HOST_START_FAILED = "Windows 服务 %s 未能以 TaijiHost.exe 启动（状态 %s），旧版宿主文件均已保留，请检查该服务后重试",
	SERVICE_IMAGEPATH_CONFLICT = "Windows 服务 %s 的 ImagePath 不是本安装预期的命令行（%s；当前 %s，期望 %s），为安全起见未写入其 ImagePath、未启动该服务，也未清理旧版宿主文件，请人工核查",
	SERVICE_CHANGED_SINCE_SCAN = "Windows 服务 %s 在模块扫描后被改为另一个可执行文件（扫描时 %s，现在 %s），为安全起见未修改也未启动该服务，请人工核查后重试",
	MODULE_SCOPE_RESCAN_FAILED = "Windows 服务 %s 的模块搜索参数在扫描后已变化，按新参数调整配置片段失败：%s",
	WINPY_NEEDS_PYKEELHOST = "当前 WinPy313 缺少 pykeelhost，安装/升级 KeelHost 必须同时升级 WinPy313",
	MIGRATION_NOTICE_PYHOSTVM = "已迁移脚本仍导入旧版 pyhostvm，请尽快改为 pykeelhost：%s",
	MIGRATION_NOTICE_PYHOSTVM_SHORT = "%d 个迁移脚本仍导入 pyhostvm(请改为 pykeelhost)",
	MIGRATION_NOTICE_PYHOSTVM_AND_KEPT = "提示：迁移脚本 %s 仍导入旧版 pyhostvm，已保留兼容模块，请尽快改为 pykeelhost",
	MIGRATION_NOTICE_PYHOSTVM_AND_KEPT_SHORT = "%d 个迁移脚本仍导入 pyhostvm(已保留兼容，请改为 pykeelhost)",
	MIGRATION_NOTICE_MISSING_SCRIPT = "迁移配置引用了缺失的 Python 脚本：%s",
	MIGRATION_NOTICE_MISSING_SCRIPT_SHORT = "%d 个迁移配置引用了缺失脚本",
	MIGRATION_NOTICE_DISABLED_FRAGMENTS = "已禁用缺少模块的旧配置（.disabled）：%s",
	MIGRATION_NOTICE_DISABLED_FRAGMENTS_SHORT = "已禁用 %d 个缺模块旧配置(.disabled)",
	MIGRATION_NOTICE_KEPT_PYHOSTVM = "已保留共享 WinPy313 中的旧版 pyhostvm（%s）",
	MIGRATION_NOTICE_KEPT_PYHOSTVM_SHORT = "已保留旧版 pyhostvm(%s)",
	MIGRATION_NOTICE_KEPT_HOSTVM5 = "兼容共存的 HostVM5",
	MIGRATION_NOTICE_KEPT_SCRIPT = "兼容脚本：%s",
	MIGRATION_NOTICE_KEPT_SCRIPT_SHORT = "兼容旧脚本",
	MIGRATION_NOTICE_SEE_DETAILS = "详见悬停提示/日志",
	RELATIVE_PATH_MIGRATE_FAILED = "迁移老配置失败：%s 的相对路径 %s 依赖原 HostVM 目录基准且无法自动改写，请先修正配置后重试",
	ICU_FAILED = "无法部署 ICU 运行库: ",
	VC_RUNTIME_OLD = "VC++ 运行库升级失败：当前版本 %s，本程序需要 %s 或更新的版本，否则泰极MPC 和 KeelHost 无法启动。请重启计算机后以管理员身份运行 %s",
	VC_RUNTIME_NONE = "未安装",
	REQUIRED = "必装",
	INSTALLED = "已安装",
	INSTALLED_VERSION = "已安装版本 %s",
	KEPT = "已安装，保留现有数据，不会重新安装",
	NOTHING_SELECTED = "请至少选择一个组件",
	UNKNOWN_COMPONENT = "未知组件: ",
	UNAVAILABLE_COMPONENT = "本安装包无法安装的组件: ",
	UNREADABLE_COMPONENT = "安装包已损坏，请重新下载。读不出的组件: ",
	OPCSIM_REMOVED = "TaijiSim.OPCSim 已移除，请改用 PySim (TaijiSim.PYSim)",
	HINT_ADDED = "已同时选择 %s（%s 需要）",
	HINT_REMOVED = "已同时取消 %s（它需要 %s）",
	HINT_MISSING = "无法选择 %s：安装包不含 %s",
	LIST_SEP = "、",
	HINT_SEP = "；",
}

local _strResourceEN = {
	SETUP = "Taiji MPC Installation Program",
	CHOOSE_INSTALL_PATH = "Choose Install Path",
	LICENSE = "License Agreement",
	COMPONENTS = "Select Components",
	COMPONENTS_BACK = "Back",
	SPACE_NOT_ENOUGH = "System space is not enough",
	SPACE_HINT = "Not enough space at the install path: needs about %s, %s free. Please choose another install path",
	SPACE_LABEL = "Needs about %s, %s free",
	BAD_PATH = "The install path must be an absolute path on a local drive: ",
	UNSAFE_PATH = "Cannot use the install path safely (%s, error %s): a junction or link is on the way or inside, or another user created the directory or a file in it. Check and delete it, or choose another path",
	LOADING = "Loading",
	PREPARING = "Preparing installation...",
	STOPPING_SERVICES = "Stopping services...",
	INSTALL_FAILED = "Installation Failed",
	EXTRACT_START_FAILED = "Failed to start component extraction. Please verify the installer package and retry",
	SERVICE_STOP_FAILED = "Failed to stop service %s before upgrading shared files; please stop it manually and retry",
	SERVICE_RESTART_FAILED = "Paused service %s failed to restart; please start it manually",
	SERVICE_IDENTITY_CHANGED = "Service %s executable path changed (%s); skipped automatic restart for safety, please verify manually",
	SERVICE_QUERY_FAILED = "Cannot query the state of service %s (error %s), so it cannot be confirmed stopped or restarted; please check the service",
	SERVICE_STOP_UNCONFIRMED = "Service %s was asked to stop but has not stopped yet, so it cannot be restarted now; start it manually once it has stopped",
	SERVICE_OWNER_UNKNOWN = "The Windows service %s exists but its executable path cannot be read, so it cannot be confirmed to belong to this install directory. Check or remove that service, then retry",
	LICENSE_RES = RES.LICENSE_EN,
	KEELHOST_CONFIG_FAILED = "Failed to create the KeelHost config: ",
	KEELHOST_STALE_FAILED = "Failed to delete a host file left by an earlier version: ",
	SERVICE_TAKEN = "The Windows service %s belongs to another installation (%s). Install into that directory or remove the conflicting service first",
	SERVICE_CONFIG_FAILED = "Windows service %s configuration did not take effect (current %s, expected %s). Close Services MMC or resolve the conflict and retry",
	MODULE_ARGS_UNREADABLE = "Cannot read the --module-dir arguments of Windows service %s (%s). The service was left unchanged so that no site module directory is lost; check its ImagePath and retry",
	SERVICE_ROLLBACK_FAILED = "The original ImagePath of Windows service %s could not be restored (expected %s, current %s, %s). Restore it manually and retry",
	SERVICE_SWITCH_START_FAILED = "Windows service %s did not start from TaijiHost.exe (state %s); the legacy host files were kept",
	SERVICE_SWITCH_ROLLED_BACK = "its original ImagePath was restored: %s",
	SERVICE_ROLLBACK_CONFLICT = "The ImagePath of Windows service %s was changed to %s, which is no longer the TaijiHost.exe command line this setup wrote; for safety its original ImagePath (%s) was not put back and the service was not started. Verify it manually",
	SERVICE_HOST_START_FAILED = "Windows service %s did not start from TaijiHost.exe (state %s); the legacy host files were kept. Check the service and retry",
	SERVICE_IMAGEPATH_CONFLICT = "The ImagePath of Windows service %s is not the command line this setup expected (%s; current %s, expected %s); for safety it was not written, the service was not started and the legacy host files were kept. Verify it manually",
	SERVICE_CHANGED_SINCE_SCAN = "Windows service %s was pointed at another executable after the module scan (scanned %s, now %s); for safety it was neither changed nor started. Verify it and retry",
	MODULE_SCOPE_RESCAN_FAILED = "The module search arguments of Windows service %s changed after the module scan, and the config fragments could not be adjusted to them: %s",
	WINPY_NEEDS_PYKEELHOST = "The installed WinPy313 lacks pykeelhost; upgrading KeelHost requires upgrading WinPy313 together",
	MIGRATION_NOTICE_PYHOSTVM = "Migrated scripts still import legacy pyhostvm (update to pykeelhost): %s",
	MIGRATION_NOTICE_PYHOSTVM_SHORT = "%d script(s) import pyhostvm (update to pykeelhost)",
	MIGRATION_NOTICE_PYHOSTVM_AND_KEPT = "Notice: Migrated script(s) %s still import pyhostvm (compatibility kept); please update to pykeelhost",
	MIGRATION_NOTICE_PYHOSTVM_AND_KEPT_SHORT = "%d script(s) import pyhostvm (compat kept; use pykeelhost)",
	MIGRATION_NOTICE_MISSING_SCRIPT = "Migrated config references missing Python scripts: %s",
	MIGRATION_NOTICE_MISSING_SCRIPT_SHORT = "%d missing Python script(s)",
	MIGRATION_NOTICE_DISABLED_FRAGMENTS = "Disabled legacy config(s) for uninstalled modules (.disabled): %s",
	MIGRATION_NOTICE_DISABLED_FRAGMENTS_SHORT = "Disabled %d legacy config(s) (.disabled)",
	MIGRATION_NOTICE_KEPT_PYHOSTVM = "Kept legacy pyhostvm in shared WinPy313 (%s)",
	MIGRATION_NOTICE_KEPT_PYHOSTVM_SHORT = "Kept legacy pyhostvm (%s)",
	MIGRATION_NOTICE_KEPT_HOSTVM5 = "coexisting HostVM5 compatibility",
	MIGRATION_NOTICE_KEPT_SCRIPT = "script: %s",
	MIGRATION_NOTICE_KEPT_SCRIPT_SHORT = "legacy script",
	MIGRATION_NOTICE_SEE_DETAILS = "see tooltip/log",
	RELATIVE_PATH_MIGRATE_FAILED = "Failed to migrate legacy config: %s has relative path %s tied to the old HostVM directory and could not be rewritten automatically",
	ICU_FAILED = "Failed to deploy the ICU runtime: ",
	VC_RUNTIME_OLD = "Failed to update the VC++ runtime: it is %s, and Tai-Ji MPC and KeelHost need %s or newer to start. Restart the computer and run %s as administrator",
	VC_RUNTIME_NONE = "not installed",
	REQUIRED = "required",
	INSTALLED = "installed",
	INSTALLED_VERSION = "Installed version %s",
	KEPT = "Installed; the existing data is kept and it is not reinstalled",
	NOTHING_SELECTED = "Select at least one component",
	UNKNOWN_COMPONENT = "Unknown component: ",
	UNAVAILABLE_COMPONENT = "Components this installer cannot install: ",
	UNREADABLE_COMPONENT = "This installer is damaged, download it again. Components that cannot be read: ",
	OPCSIM_REMOVED = "TaijiSim.OPCSim has been removed; please use PySim (TaijiSim.PYSim) instead",
	HINT_ADDED = "Also selected %s (needed by %s)",
	HINT_REMOVED = "Also deselected %s (it needs %s)",
	HINT_MISSING = "Cannot select %s: this installer lacks %s",
	LIST_SEP = ", ",
	HINT_SEP = "; ",
}

local _strResource = _strResourceCN
local _lang = 1  -- index into the {Chinese, English} name pairs below

local KEELHOST_SERVICE = "TaijiHost6"
local LEGACY_HOSTVM_SERVICE = "HostVM"
local PYKEELHOST_MARKER = "WinPy313\\python\\Lib\\site-packages\\pykeelhost\\tj010_start.py"
local PYHOSTVM_DIR = "WinPy313\\python\\Lib\\site-packages\\pyhostvm"
_migrationNotices = {}
local _disabledFragmentNames = {}
local _missingPyScripts = {}
local _pyhostvmMigratedScripts = {}
local _keptPyHostVMInfo = nil
local _pendingPlan = nil

-- True when the installed WinPy313 provides pykeelhost. Coexisting legacy pyhostvm is tolerated
-- because pykeelhost and pyhostvm are independent top-level packages and an un-upgraded coexisting
-- product (e.g. legacy HostVM5) or migrated custom script may still need pyhostvm.
function WinPyHasPyKeelHost()
    return installx.FilePathExists(_dirCompany .. "\\" .. PYKEELHOST_MARKER) == true
end

-- An absolute path on a local drive ("C:\\..."): the services run as LocalSystem, which cannot use
-- a mapped drive or another machine's share.
local function IsLocalAbsolutePath(path)
    return tostring(path or ""):match("^%a:\\") ~= nil
end

local function NormalizePath(path)
    local value = tostring(path or ""):gsub("/", "\\")
    local prefix = ""
    if value:sub(1, 2) == "\\\\" then
        prefix = "\\\\"
        value = value:sub(3)
    end
    value = value:gsub("\\+", "\\"):gsub("\\+$", "")
    return prefix .. value
end

local function SamePath(a, b)
    if a == nil or b == nil then return false end
    local pa = tostring(a):gsub('^%s*"(.-)"%s*$', "%1")
    local pb = tostring(b):gsub('^%s*"(.-)"%s*$', "%1")
    return NormalizePath(pa):lower() == NormalizePath(pb):lower()
end

local function IsUnderDir(path, dir)
    if path == nil or dir == nil then return false end
    local p = NormalizePath(path):lower()
    local d = NormalizePath(dir):lower()
    if d == "" then return false end
    local prefix = d .. "\\"
    return p:sub(1, #prefix) == prefix and #p > #prefix
end

local function ServiceExists(name)
    return installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, "SYSTEM\\CurrentControlSet\\Services\\" .. name, "") ~= nil
end

-- Executable path of a service command line (an ImagePath), or nil when there is none.
local function ImagePathExecutable(image)
    if type(image) ~= "string" or image == "" then
        return nil
    end
    local quoted = image:match('^%s*"([^"]+)"')
    if quoted then
        return quoted
    end
    local exe = image:match("^%s*(.-%.[eE][xX][eE])%s") or image:match("^%s*(.-%.[eE][xX][eE])$")
    if exe then
        return exe
    end
    return image:match("^%s*(%S+)")
end

-- Executable path of a Windows service from its ImagePath registry value, or nil when absent.
local function ServiceExecutable(name)
    return ImagePathExecutable(installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE,
        "SYSTEM\\CurrentControlSet\\Services\\" .. name, "ImagePath"))
end

-- Match the complete executable, never a sibling or another product under the same root.
local function OwnsHostExecutable(name, exe)
    if not exe then return false end
    local lname = name:lower()
    if lname == "taijihost6" then
        return SamePath(exe, _dirCompany .. "\\TaijiHost6\\TaijiHost.exe")
    end
    return (lname == "hostvm" and (SamePath(exe, _dirCompany .. "\\HostVM\\HostVM.exe")
            or SamePath(exe, _dirCompany .. "\\TaijiHost6\\TaijiHost.exe")))
        or ((lname == "keelhost" or lname == "hostvm")
            and SamePath(exe, _dirCompany .. "\\KeelHost\\KeelHost.exe"))
end

function ServiceBelongsToInstallRoot(name)
    return OwnsHostExecutable(name, ServiceExecutable(name))
end

local function ForeignServiceExists(name)
    local exe = ServiceExecutable(name)
    return (exe ~= nil or ServiceExists(name)) and not ServiceBelongsToInstallRoot(name)
end

local function HasLegacyHostVMFiles()
    for _, rel in ipairs({"HostVM\\hostvm.xml", "HostVM\\keelhost.xml", "HostVM\\hostvm.d", "HostVM\\HostVM.exe"}) do
        if installx.FilePathExists(_dirCompany .. "\\" .. rel) then
            return true
        end
    end
    return false
end

-- True when this install root has a legacy HostVM installation (either an owned "HostVM" Windows
-- service pointing under HostVM\ or KeelHost\, or legacy files under HostVM\).
function IsLegacyHostVMSite()
    return ServiceBelongsToInstallRoot(LEGACY_HOSTVM_SERVICE) or HasLegacyHostVMFiles()
end

function ActiveHostServiceName()
    return KEELHOST_SERVICE
end

-- Fails closed before extraction when the target host Windows service already exists and belongs
-- to another installation (e.g. a standalone KeelHost elsewhere on this machine).
function CheckHostServiceOwner()
    if not ComponentSelected("TaijiMPC.KeelHost") then
        return true
    end
    local svcName = ActiveHostServiceName()
    if ForeignServiceExists(svcName) then
        return false, string.format(_strResource.SERVICE_TAKEN, svcName, tostring(ServiceExecutable(svcName)))
    end
    return true
end

-- Paths here are joined as root .. "\\" .. name, so the root keeps no trailing backslash ("D:\\"
-- becomes "D:"); forward slashes become backslashes.
function ResetInstallPath(installPath)
    _dirCompany = tostring(installPath):gsub("/", "\\"):gsub("\\+$", "")
    _dirExeHomeDir = _dirCompany .. "\\TaiJiMPC6"
    _dirExeFullPath = _dirCompany .. "\\TaiJiMPC6\\TaiJiMPC.exe"
end

----------------------------------------------------------------------------------------------------
-- Components
--
-- The component page lists these groups and items. Every item is one INSTALLSOFT archive (res: its
-- ID in resource.h, file name in Install.rc); archives keep their paths relative to the install
-- root, so the installed layout does not depend on what was selected. A group only gathers its
-- items. The skin's controls are grp_<group> and item_<group>_<item>.
--   required         always installed; its checkbox is disabled
--   deps             items it cannot run without. Selecting it also selects those that are not
--                    installed yet; deselecting one of those also deselects it
--   marker           path under the install root that exists once the item is installed
--   keepIfInstalled  never extracted over an existing installation (TaiJiDataSvc keeps its database)
--   dirs             directories under the install root its archive fills; SecureInstallDirectories
--                    lets only SYSTEM and Administrators change them, Users may read
--   vendor           packed unchanged from the Taiji release server: its dirs (VENDOR_DIRECTORIES in
--                    install_base.lua) are not secured and keep their inherited permissions, except
--                    TaiJiDataSvc\data (PrepareDataServiceDirectory)
--   privateSubdirs   {[dir] = {names}}: directories directly below one of dirs that give Users no
--                    access at all, at no point: they hold secrets
-- An item whose archive this installer does not carry (installx.PackageInfo returns nil) is hidden.
-- /components=<list> on the command line selects groups ("TaijiMPC") and items ("TaijiSim.PYSim").
local COMPONENTS = {
    { id = "Common", name = {"公共组件", "Common"}, items = {
        { id = "Runtime", res = 150, required = true, marker = "Common\\vcredist", dirs = {"Common", "Uninstall"},
          name = {"基础运行库", "Runtime"},
          desc = {"VC++ 运行库、ICU、OPC 核心组件、加密狗驱动安装程序和卸载程序",
                  "VC++ runtime, ICU, OPC core components, the Sentinel driver installer and the uninstaller"} },
        { id = "Ident", res = 151, marker = "Common\\Ident32", dirs = {"Common"},
          name = {"辨识组件", "Identification"},
          desc = {"32 位辨识 Worker 和它的运行库", "32-bit identification worker and its runtime"} },
        { id = "WinPy313", res = 152, marker = "WinPy313\\python\\python.exe", dirs = {"WinPy313"},
          name = {"Python 3.13 环境", "Python 3.13"},
          desc = {"WinPy313，含 MPC 算法包", "WinPy313 with the MPC algorithm packages"} },
    }},
    { id = "TaijiMPC", name = {"TaijiMPC", "TaijiMPC"}, items = {
        -- keelhost.d\100-tjsysid.xml (and its template) carries the identification secret key.
        { id = "KeelHost", res = 160, marker = "TaijiHost6\\TaijiHost.exe", deps = {"Common.WinPy313", "Common.Ident"},
          dirs = {"TaijiHost6"}, privateSubdirs = {TaijiHost6 = {"keelhost.d"}},
          name = {"TaijiHost6 服务", "TaijiHost6 service"},
          desc = {"后台服务，运行 MPC 算法与辨识", "Background service running MPC and identification"} },
        -- Spelled as in the archive, which creates the directory when it is not there.
        { id = "TaijiMPC6", res = 161, marker = "TaiJiMPC6\\TaiJiMPC.exe", dirs = {"TaijiMPC6"},
          name = {"TaijiMPC6 客户端", "TaijiMPC6 client"},
          desc = {"TaijiMPC6 组态与监控客户端", "TaijiMPC6 configuration and monitoring client"} },
    }},
    { id = "DataService", name = {"DataService", "DataService"}, items = {
        { id = "Svr", res = 170, marker = "TaiJiDataSvc", keepIfInstalled = true,
          vendor = true, dirs = {"TaiJiDataSvc"},
          name = {"数据服务 Svr", "Data server"},
          desc = {"TaiJiDataSvc 数据库服务（PostgreSQL）", "TaiJiDataSvc database service (PostgreSQL)"} },
        -- DataCollector.exe (like DataViewer.exe and tsdbAdmin.exe) only launches its .py: it loads
        -- python3.dll from Software\TaijiControl\PythonEnv and calls Py_Main.
        { id = "Client", res = 171, marker = "TaiJiDataClient\\DataCollector.exe", deps = {"Common.WinPy313"},
          vendor = true, dirs = {"TaiJiDataClient"},
          name = {"数据采集 Client", "Data collector"},
          desc = {"TaiJiDataCollector 采集服务", "TaiJiDataCollector service"} },
    }},
    { id = "TaijiSim", name = {"TaijiSim", "TaijiSim"}, items = {
        -- The OPC server taiji-opcsim-server.exe is self-contained, but pySim.exe, which runs the
        -- simulation model, is a pySim.py launcher like DataCollector.exe.
        { id = "PYSim", res = 181, marker = "TaiJiPYSim\\opcserver_win_i386\\taiji-opcsim-server.exe", deps = {"Common.WinPy313"},
          vendor = true, dirs = {"TaiJiPYSim"},
          name = {"Python 仿真 PYSim", "Python simulator"},
          desc = {"TaiJiPYSim 仿真服务", "TaiJiPYSim simulation service"} },
    }},
    { id = "Tool", name = {"Tool", "Tools"}, items = {
        { id = "RUS", res = 190, marker = "Tools\\RUS_TJC.exe", dirs = {"Tools"},
          name = {"RUS_TJC 授权工具", "RUS_TJC license tool"},
          desc = {"加密狗授权更新工具", "Sentinel license update tool"} },
    }},
}

-- Installed components and the version that installed them, for upgrades and the uninstaller.
local COMPONENTS_KEY = "Software\\TaijiControl\\TaiJiMPC6\\Components"
-- A group whose items are only partly selected draws a blue square inside its empty checkbox:
-- a solid patch of the checked checkbox in setup.png / setupEn.png, scaled into the middle.
local function PartialImage()
    local resId = (_lang == 2) and RES.PNG_EN or RES.PNG_CN
    return "res='" .. resId .. "' restype='png' source='602,3,606,7' dest='5,5,13,13'"
end
local MB = 1024 * 1024

local _order = {}      -- items in page order
local _items = {}      -- "Group.Item" -> item
local _selected = {}   -- "Group.Item" -> true when it is to be installed in this run
local _installed = {}  -- "Group.Item" -> true when its marker exists under the install path
local _picked = false  -- whether /components or a click chose components: the defaults no longer apply
local _hint = nil      -- what the last click selected or deselected besides the clicked item
local _argError = nil  -- what is wrong with /path, /components or the installer itself; StartSetup refuses while it is set
local _argProblems = {}  -- its parts, {text = message, path = true for the /path one, broken = true: cannot be cleared}

local function SetArgError()
    local texts = {}
    for _, problem in ipairs(_argProblems) do table.insert(texts, problem.text) end
    _argError = #texts > 0 and table.concat(texts, _strResource.HINT_SEP) or nil
end

local function L(pair)
    return pair[_lang] or pair[1]
end

local function FormatSize(bytes)
    if bytes >= 1024 * MB then
        return string.format("%.1f GB", bytes / (1024 * MB))
    end
    return string.format("%d MB", math.max(1, math.ceil(bytes / MB)))
end

-- true: always selected (required); false: never selected (kept installation); nil: up to the user.
local function LockedState(item)
    if item.required then return true end
    if item.keepIfInstalled and _installed[item.key] then return false end
    return nil
end

local function GroupById(groupId)
    for _, group in ipairs(COMPONENTS) do
        if group.id:lower() == tostring(groupId):lower() then return group end
    end
end

-- Legacy silent /components aliases mapped onto their renamed component IDs.
local COMPONENT_ALIASES = {
    ["taijimpc.hostvm"] = "taijimpc.keelhost",
}

function RefreshInstalledComponents()
    for _, item in ipairs(_order) do
        local present = installx.FilePathExists(_dirCompany .. "\\" .. item.marker) == true
        if present and item.key == "DataService.Svr" then present = DataServiceInstalled(_dirCompany) end
        if not present and item.key == "TaijiMPC.KeelHost" then
            present = IsLegacyHostVMSite() or installx.FilePathExists(_dirCompany .. "\\KeelHost\\KeelHost.exe")
        end
        _installed[item.key] = present
        local locked = LockedState(item)
        if locked ~= nil or item.info == nil then
            _selected[item.key] = (locked == true and item.info ~= nil) or nil
        end
    end
end

-- Reads which archives the installer carries and what is installed, and selects the defaults:
-- everything for a fresh install, the installed components for an upgrade. On the page the product's
-- own group (TaijiHost6 and the client) is selected either way: where TaijiMPC5 was installed first,
-- the shared components it brought make this look like an upgrade, with neither of the two there. A
-- silent install without /components keeps to what is installed, as before.
function LoadComponents()
    _order, _items, _selected, _installed, _hint, _picked = {}, {}, {}, {}, nil, false
    local unreadable = {}
    for _, group in ipairs(COMPONENTS) do
        group.control = "grp_" .. group.id
        for _, item in ipairs(group.items) do
            item.group = group
            item.key = group.id .. "." .. item.id
            item.control = "item_" .. group.id .. "_" .. item.id
            item.info, item.why = installx.PackageInfo(item.res)
            if item.why == "unreadable" then
                table.insert(unreadable, item.key)
                installx.LogPrint("Component " .. item.key .. " cannot be read (resource " .. item.res .. ")")
            elseif item.info == nil then
                installx.LogPrint("Component " .. item.key .. " not in this installer (resource " .. item.res .. ")")
            end
            table.insert(_order, item)
            _items[item.key] = item
        end
    end
    if #unreadable > 0 then
        table.insert(_argProblems,
            {text = _strResource.UNREADABLE_COMPONENT .. table.concat(unreadable, ", "), broken = true})
    end
    RefreshInstalledComponents()
    local upgrade = false
    for _, item in ipairs(_order) do
        if item.info and not item.required and _installed[item.key] then upgrade = true end
    end
    local page = not installx.SysGetArg("s")
    for _, item in ipairs(_order) do
        if item.info and LockedState(item) == nil
            and (not upgrade or _installed[item.key] or (page and item.group.id == "TaijiMPC")) then
            -- Through SelectComponent: an item whose dependency is neither installed nor in this
            -- installer stays deselected.
            SelectComponent(item.key, true)
        end
    end
end

local function NewNotes()
    return {added = {}, removed = {}, missing = {}}
end

local function DependsOn(item, key)
    for _, dep in ipairs(item.deps or {}) do
        if dep == key then return true end
    end
    return false
end

-- Whether an already-installed dependency satisfies `item` without re-selecting `dep`.
-- KeelHost requires WinPy313 to provide pykeelhost without legacy pyhostvm: a legacy WinPy313 on
-- disk does not satisfy KeelHost and must be upgraded together with it.
local function DepSatisfied(item, dep)
    -- 辨识组件可以不带：本安装器确实没带它时不挡 TaijiHost6；带了但读不出来的照旧挡住。
    if item.key == "TaijiMPC.KeelHost" and dep == "Common.Ident" and _items[dep].why == "missing" then return true end
    if not _installed[dep] then return false end
    if item.key == "TaijiMPC.KeelHost" and dep == "Common.WinPy313" then
        return WinPyHasPyKeelHost()
    end
    return true
end

-- Selects or deselects one item and whatever its dependencies require; notes (optional) collects
-- those extra changes for the hint line. Returns whether the item ends up as asked.
function SelectComponent(key, on, notes)
    local item = _items[key]
    if item == nil or item.info == nil then return false end
    local locked = LockedState(item)
    if locked ~= nil then
        return locked == on
    end
    if on then
        if _selected[key] then return true end
        for _, dep in ipairs(item.deps or {}) do
            local depItem = _items[dep]
            if not DepSatisfied(item, dep) and (depItem == nil or depItem.info == nil) then
                if notes then table.insert(notes.missing, {key, dep}) end
                return false
            end
        end
        _selected[key] = true
        for _, dep in ipairs(item.deps or {}) do
            if not _selected[dep] and not DepSatisfied(item, dep) then
                SelectComponent(dep, true, notes)
                if notes then table.insert(notes.added, {dep, key}) end
            end
        end
    else
        if not _selected[key] then return true end
        _selected[key] = nil
        for _, other in ipairs(_order) do
            if _selected[other.key] and DependsOn(other, key) and not DepSatisfied(other, key) then
                SelectComponent(other.key, false, notes)
                if notes then table.insert(notes.removed, {other.key, key}) end
            end
        end
    end
    return true
end

-- "all", "none" or "partial", over the items the user can have: a required item counts as
-- selected, a kept installation (never selected) does not count.
function ComponentGroupState(groupId)
    local group = GroupById(groupId)
    local total, chosen = 0, 0
    for _, item in ipairs(group and group.items or {}) do
        if item.info and LockedState(item) ~= false then
            total = total + 1
            if _selected[item.key] then chosen = chosen + 1 end
        end
    end
    if total > 0 and chosen == total then return "all" end
    if chosen == 0 then return "none" end
    return "partial"
end

-- A click on a group selects all its items, or deselects them when all were selected.
function SelectComponentGroup(groupId, notes)
    local group = GroupById(groupId)
    if group == nil then return end
    local on = ComponentGroupState(group.id) ~= "all"
    for _, item in ipairs(group.items) do
        if item.info and LockedState(item) == nil then
            SelectComponent(item.key, on, notes)
        end
    end
end

-- /components=<names>: exactly the named groups and items (and what they need) besides the
-- required ones. Returns the names it does not know, and the requested items it cannot install
-- (no archive in this installer, or a dependency that is neither installed nor in it). An
-- installed item counts as satisfied even when it is not selected: it stays as it is, as a
-- kept TaiJiDataSvc does.
function ApplyComponentArg(text)
    _selected, _picked = {}, true
    for _, item in ipairs(_order) do
        if item.info and LockedState(item) == true then _selected[item.key] = true end
    end
    local unknown, unavailable, removed = {}, {}, {}
    local opcsimReported = false
    for token in tostring(text):gmatch("[^,;%s]+") do
        local wanted = COMPONENT_ALIASES[token:lower()] or token:lower()
        if wanted == "taijisim.opcsim" or wanted == "opcsim" then
            if not opcsimReported then
                opcsimReported = true
                table.insert(removed, _strResource.OPCSIM_REMOVED)
            end
        else
            local found = false
            for _, item in ipairs(_order) do
                if item.group.id:lower() == wanted or item.key:lower() == wanted then
                    found = true
                    local satisfiedExisting = _installed[item.key]
                    if item.key == "TaijiMPC.KeelHost" and not WinPyHasPyKeelHost() then
                        satisfiedExisting = false
                    end
                    if not SelectComponent(item.key, true) and not satisfiedExisting then
                        table.insert(unavailable, item.key)
                    end
                end
            end
            if not found then table.insert(unknown, token) end
        end
    end
    return unknown, unavailable, removed
end

-- Selects the missing dependencies of every selected item again, or deselects an item whose
-- dependency cannot be had. Needed after the install path changes: a dependency that was
-- installed at the old path (so not selected) may be missing at the new one.
function ReconcileComponentDependencies(notes)
    local changed = true
    while changed do
        changed = false
        for _, item in ipairs(_order) do
            if _selected[item.key] and LockedState(item) == nil then
                for _, dep in ipairs(item.deps or {}) do
                    if not _selected[dep] and not DepSatisfied(item, dep) then
                        changed = true
                        local depItem = _items[dep]
                        if depItem and depItem.info and SelectComponent(dep, true, notes) then
                            if notes then table.insert(notes.added, {dep, item.key}) end
                        else
                            _selected[item.key] = nil
                            if notes then table.insert(notes.missing, {item.key, dep}) end
                            break
                        end
                    end
                end
            end
        end
    end
end

function ComponentSelected(key)
    return _selected[key] == true
end

-- Installed on this machine once this run is done.
function ComponentPresent(key)
    return _selected[key] == true or _installed[key] == true
end

-- The archives this run extracts, biggest first: the extractor runs a few at a time, and the
-- biggest archive started last would finish last.
function ComponentPlan()
    local plan = {}
    for _, item in ipairs(_order) do
        if _selected[item.key] and item.info then table.insert(plan, item) end
    end
    table.sort(plan, function(a, b)
        if a.info.size ~= b.info.size then return a.info.size > b.info.size end
        return a.res < b.res
    end)
    return plan
end

-- Bytes the install path must have free: all of a new component, a tenth of one that is
-- overwritten (only its growth), and some room for the post-setup steps.
function ComponentSpaceNeeded()
    local need = 100 * MB
    for _, item in ipairs(ComponentPlan()) do
        if _installed[item.key] then
            need = need + item.info.size // 10
        else
            need = need + item.info.size
        end
    end
    return need
end

local function FreeSpaceAt(path)
    local root = tostring(path):match("^%a:\\") or tostring(path):match("^%a:$")
    if root and #root == 2 then root = root .. "\\" end
    return installx.DiskFreeSpace(root or path)
end

local function DescribeNotes(notes)
    local function names(keys)
        local list = {}
        for _, key in ipairs(keys) do table.insert(list, L(_items[key].name)) end
        return table.concat(list, _strResource.LIST_SEP)
    end
    local parts = {}
    -- Group the items added for one dependent: "selected A, B (needed by C)".
    local addedBy, addedOrder = {}, {}
    for _, entry in ipairs(notes.added) do
        if addedBy[entry[2]] == nil then
            addedBy[entry[2]] = {}
            table.insert(addedOrder, entry[2])
        end
        table.insert(addedBy[entry[2]], entry[1])
    end
    for _, by in ipairs(addedOrder) do
        table.insert(parts, string.format(_strResource.HINT_ADDED, names(addedBy[by]), L(_items[by].name)))
    end
    for _, entry in ipairs(notes.removed) do
        table.insert(parts, string.format(_strResource.HINT_REMOVED, L(_items[entry[1]].name), L(_items[entry[2]].name)))
    end
    for _, entry in ipairs(notes.missing) do
        local dep = _items[entry[2]]
        table.insert(parts, string.format(_strResource.HINT_MISSING, L(_items[entry[1]].name), dep and L(dep.name) or entry[2]))
    end
    if #parts == 0 then return nil end
    return table.concat(parts, _strResource.HINT_SEP)
end

local function ComponentLabel(item)
    local text = L(item.name) .. "  " .. FormatSize(item.info.size)
    if item.required then
        text = text .. " · " .. _strResource.REQUIRED
    elseif _installed[item.key] then
        text = text .. " · " .. _strResource.INSTALLED
    end
    return text
end

local function ComponentTooltip(item)
    local text = L(item.desc)
    if item.keepIfInstalled and _installed[item.key] then
        text = text .. "\n" .. _strResource.KEPT
    end
    if _installed[item.key] then
        local version = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, COMPONENTS_KEY, item.key)
        if (version == nil or version == "") and item.key == "TaijiMPC.KeelHost" then
            version = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, COMPONENTS_KEY, "TaijiMPC.HostVM")
        end
        if version ~= nil and version ~= "" then
            text = text .. "\n" .. string.format(_strResource.INSTALLED_VERSION, tostring(version))
        end
    end
    return text
end

local function SetAttribute(control, name, value)
    if installx.DuiAttribute then installx.DuiAttribute(control, name, value) end
end

-- Writes the selection state into the component page. DuiOptionSelect(..., false) does not send
-- selectchanged, so this does not re-enter OnSelChanged.
function RefreshComponentPage()
    for _, group in ipairs(COMPONENTS) do
        local shown, selectable = false, false
        for _, item in ipairs(group.items) do
            installx.DuiVisible(item.control, item.info ~= nil)
            if item.info then
                shown = true
                local locked = LockedState(item)
                selectable = selectable or locked == nil
                installx.DuiText(item.control, ComponentLabel(item))
                installx.DuiOptionSelect(item.control, _selected[item.key] == true, false)
                installx.DuiEnable(item.control, locked == nil)
                SetAttribute(item.control, "tooltip", ComponentTooltip(item))
            end
        end
        local state = ComponentGroupState(group.id)
        installx.DuiVisible(group.control, shown)
        installx.DuiText(group.control, L(group.name))
        installx.DuiOptionSelect(group.control, state == "all", false)
        installx.DuiEnable(group.control, selectable)
        SetAttribute(group.control, "foreimage", state == "partial" and PartialImage() or "")
    end
    installx.DuiText("compbackbtn", _strResource.COMPONENTS_BACK)
    installx.DuiText("comphintlab", _hint or "")
    SetAttribute("comphintlab", "tooltip", _hint or "")
    installx.DuiTextColor("comphintlab", 0xFF5DA5FF)
    local need, free = ComponentSpaceNeeded(), FreeSpaceAt(_dirCompany)
    installx.DuiText("compspacelab", string.format(_strResource.SPACE_LABEL, FormatSize(need), free and FormatSize(free) or "?"))
    installx.DuiTextColor("compspacelab", (free and free < need) and 0xFFFF0000 or 0xFF7F7F7F)
end

----------------------------------------------------------------------------------------------------
-- Pages

local function ShowMainPage()
    installx.DuiTabSelect("installlayout", 0)
    installx.DuiVisible("sureportlayout", true)
    installx.DuiVisible("custombtn", true)
    installx.DuiText("titletext", _strResource.SETUP)
    installx.DuiTextColor("titletext", 0xFFFFFFFF)
    installx.DuiSetBkImage("mainlayout", "res='" .. RES.BACKGROUND .. "' restype='png' source='0,0,600,221' corner='300,208,5,5'")
end

local function ShowComponentPage()
    if (installx.DuiVisible("customlayout")) then
        CustomLayeroutHide()
    end
    installx.DuiTabSelect("installlayout", 2)
    -- The page uses the height of the bottom bar, whose links do not apply to it.
    installx.DuiVisible("sureportlayout", false)
    installx.DuiText("titletext", _strResource.COMPONENTS)
    installx.DuiTextColor("titletext", 0xFF5DA5FF)
    installx.DuiSetBkImage("mainlayout", "res='" .. RES.BACKGROUND .. "' restype='png' source='20,210,80,216'")
    RefreshComponentPage()
end

-- Keep Lua string resources strictly aligned with the Windows UI display language selected by
-- Install.cpp (same pattern as projects/Rto/Install/Install.lua). Falls back to SysUILang() and
-- finally SysACP() for standalone Lua test harnesses where DuiText returns a stub boolean.
function SelectStringResource()
	local progressText = installx.DuiText("installprogress")
	local titleText = installx.DuiText("titletext")
	local licenseText = installx.DuiText("lookprotbtn")

	if progressText == "Loading" or titleText == _strResourceEN.SETUP or licenseText == _strResourceEN.LICENSE then
		_strResource, _lang = _strResourceEN, 2
		installx.LogPrint("Language resource: en (from skin)")
	elseif progressText == "正在载入" or titleText == _strResourceCN.SETUP or licenseText == _strResourceCN.LICENSE then
		_strResource, _lang = _strResourceCN, 1
		installx.LogPrint("Language resource: zh-CN (from skin)")
	elseif installx.SysUILang then
		local uiLang = installx.SysUILang()
		if uiLang == "zh" then
			_strResource, _lang = _strResourceCN, 1
			installx.LogPrint("Language resource: zh-CN (from SysUILang)")
		else
			_strResource, _lang = _strResourceEN, 2
			installx.LogPrint("Language resource: en (from SysUILang)")
		end
	else
		local acp = installx.SysACP()
		if acp == 936 then
			_strResource, _lang = _strResourceCN, 1
		else
			_strResource, _lang = _strResourceEN, 2
		end
		installx.LogPrint("Language resource fallback ACP: ", acp)
	end
end

function OnInitialize()
	SelectStringResource()

	-- /path=, else the root the TaijiControl products were installed to, else the default. A bad
	-- /path is replaced by that and reported like a bad /components, so a silent install stops; on
	-- the page, choosing a path or changing the selection clears it.
	_argProblems = {}
	local path = installx.SysGetArg("path")
	if type(path) == "string" and path ~= "" and not IsLocalAbsolutePath(path:gsub("/", "\\")) then
		table.insert(_argProblems, {text = _strResource.BAD_PATH .. path, path = true})
		path = nil
	end
	if type(path) ~= "string" or path == "" then
		path = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl", "InstallPath")
	end
	if type(path) ~= "string" or path == "" then
		path = "C:\\TaijiControl"
	end
	ResetInstallPath(path)
	installx.DuiText("pathedit", _dirCompany)
	installx.LogPrint("Install path " .. _dirCompany)

	LoadComponents()
	local arg = installx.SysGetArg("components")
	if type(arg) == "string" then
		local unknown, unavailable, removed = ApplyComponentArg(arg)
		for _, msg in ipairs(removed or {}) do
			table.insert(_argProblems, {text = msg})
		end
		if #unknown > 0 then
			table.insert(_argProblems, {text = _strResource.UNKNOWN_COMPONENT .. table.concat(unknown, ", ")})
		end
		if #unavailable > 0 then
			table.insert(_argProblems, {text = _strResource.UNAVAILABLE_COMPONENT .. table.concat(unavailable, ", ")})
		end
	end
	SetArgError()
	if _argError then
		-- A silent install refuses to start rather than report success without them; with the
		-- page the user can correct the selection (and sees the path that replaced a bad /path).
		installx.LogPrint(_argError)
		ErrorHint(_argError)
	end
	RefreshComponentPage()
end

function OnButtonClick(btnName)
	installx.LogPrint("OnButtonClick: ", btnName)
    if (btnName == "custombtn") then
        _bCustomPath = not _bCustomPath
        installx.DuiVisible("customlayout", _bCustomPath)
        if (_bCustomPath) then
            installx.DuiWindowPos("_MainFrame", 0, 0, 600, 428)
        else
            installx.DuiWindowPos("_MainFrame", 0, 0, 600, 380)
        end
    elseif (btnName == "browfilebtn") then
        local installPath = installx.FilePathChoose(_strResource.CHOOSE_INSTALL_PATH, _dirCompany)
        if installPath ~= nil and installPath ~= "" then
            if not IsLocalAbsolutePath(installPath:gsub("/", "\\")) then
                ErrorHint(_strResource.BAD_PATH .. installPath)
                return
            end
            ResetInstallPath(installPath)
            installx.DuiText("pathedit", _dirCompany)
            -- The chosen path replaces a bad /path, and so does away with its error.
            for i = #_argProblems, 1, -1 do
                if _argProblems[i].path then table.remove(_argProblems, i) end
            end
            local hadError = _argError ~= nil
            SetArgError()
            if _argError then
                ErrorHint(_argError)
            elseif hadError then
                installx.DuiVisible("errortiplab", false)
            end
            -- Installed components, and so locks, dependencies and space, belong to the install path.
            RefreshInstalledComponents()
            local notes = NewNotes()
            ReconcileComponentDependencies(notes)
            -- The new path may have the Python that TaijiHost6 lacked at the old one.
            for _, item in ipairs(_picked and {} or GroupById("TaijiMPC").items) do
                SelectComponent(item.key, true)
            end
            _hint = DescribeNotes(notes)
            RefreshComponentPage()
        end
    elseif (btnName == "closebtn") then
        if (installx.DuiTabSelect("installlayout") > 0) then
            ShowMainPage()
        else
            installx.DuiMessage(0x10, 0, 0) -- WM_CLOSE
        end
    elseif (btnName == "nextbtn") then
        -- Step two: the components; starinstallbtn on that page starts the installation.
        ShowComponentPage()
    elseif (btnName == "compbackbtn") then
        ShowMainPage()
    elseif (btnName == "lookprotbtn") then
        if (installx.DuiVisible("customlayout")) then
            CustomLayeroutHide()
        end
        installx.DuiTabSelect("installlayout", 1)
        installx.DuiVisible("custombtn", false)
        installx.DuiText("titletext", _strResource.LICENSE)
        installx.DuiTextColor("titletext", 0xFF5DA5FF)
        installx.DuiText("portcontent", _strResource.LICENSE_RES)
        installx.DuiSetBkImage("mainlayout", "res='" .. RES.BACKGROUND .. "' restype='png' source='20,210,80,216'")
    elseif (btnName == "starinstallbtn") then
        StartSetup()
    elseif (btnName == "starusebtn") then
        _FinishInstall()
	elseif (btnName == "bootstartbtn") then
	elseif (btnName == "runbtn") then
	elseif (btnName == "showtxbtn") then
    end
end

function OnSelChanged(btnName, isSelected)
    if (btnName == "protcheckbtn") then
        installx.DuiEnable("nextbtn", isSelected)
        return
    end
    local groupId = btnName:match("^grp_(%w+)$")
    local groupOfItem, itemId = btnName:match("^item_(%w+)_(%w+)$")
    if groupId == nil and groupOfItem == nil then
        return
    end
    -- The option has already flipped itself; the page is redrawn from the selection either way.
    -- Once the user picks components, a bad /components argument no longer matters (a bad /path
    -- was already replaced by the recorded or default root, shown on the page).
    -- A damaged installer is not a matter of selection: that problem stays.
    if _argError then
        for i = #_argProblems, 1, -1 do
            if not _argProblems[i].broken then table.remove(_argProblems, i) end
        end
        SetArgError()
        if _argError then ErrorHint(_argError) else installx.DuiVisible("errortiplab", false) end
    end
    _picked = true
    local notes = NewNotes()
    if groupId then
        SelectComponentGroup(groupId, notes)
    else
        SelectComponent(groupOfItem .. "." .. itemId, isSelected, notes)
    end
    _hint = DescribeNotes(notes)
    RefreshComponentPage()
end

local _image_index = 0
local _lastPercent = 0   -- prevents progress bar going backwards during parallel extraction
local _unzipTotal = 0    -- unpacked bytes of the archives being extracted
local _unzipDone = 0

-- Extraction runs from 5% to 92%, by unpacked bytes over all selected archives: one message per
-- archive entry, nCurrentSize being that entry's size.
function OnUnzipProgress(nNotifyID, nTotalFileNum, nCurFileIndex, nTotalSize, nCurrentSize)
	-- If this is the callback with completion values (-1), skip updating progress here
	if nCurFileIndex == -1 or nTotalFileNum == -1 then
		return
	end
	_unzipDone = _unzipDone + (nCurrentSize or 0)
	if _unzipTotal <= 0 then
		return
	end
	local percent = 5 + math.floor(87 * math.min(_unzipDone, _unzipTotal) / _unzipTotal)
	-- Clamp to avoid backwards steps when packages extract in parallel
	if percent <= _lastPercent then return end
	_lastPercent = percent

	local bgRes = "res='" .. RES.BACKGROUND .. "' restype='png'"
	if _image_index < 3 and percent > 80 then
		_image_index = 3
		installx.DuiSetBkImage("mainlayout", bgRes .. " source='0,666,600,886' corner='300,208,5,5'")
	elseif _image_index < 2 and percent > 50 then
		_image_index = 2
		installx.DuiSetBkImage("mainlayout", bgRes .. " source='0,444,600,664' corner='300,208,5,5'")
	elseif _image_index < 1 and percent > 15 then
		_image_index = 1
		installx.DuiSetBkImage("mainlayout", bgRes .. " source='0,222,600,442' corner='300,208,5,5'")
	end
	installx.DuiProgress("installprogress", percent, _strResource.LOADING  .. " " .. percent .. "%" )
end

-- Returns false and the message to show when the system drive or the install path lacks space.
function CheckDiskSpace()
    local freeSystemSpace = installx.DiskFreeSpace("")
    if (freeSystemSpace ~= nil and freeSystemSpace <= 10*1024*1024) then
        return false, _strResource.SPACE_NOT_ENOUGH
    end
    -- An unknown free space (the drive cannot be queried) does not block the install.
    local need, free = ComponentSpaceNeeded(), FreeSpaceAt(_dirCompany)
    if (free ~= nil and free < need) then
        return false, string.format(_strResource.SPACE_HINT, FormatSize(need), FormatSize(free))
    end
    return true
end

function CustomLayeroutHide()
    installx.DuiVisible("customlayout", false)
    installx.DuiWindowPos("_MainFrame", 0, 0, 600, 380)
end

----------------------------------------------------------------------------------------------------
-- Services and processes of the components

-- Windows services the install_*.bat of a component registers, and the processes to make sure of.
-- exe: the service's own process; python: the component's launchers that load python3.dll from the
-- shared WinPy313 and so hold its files open; servicePython: the service process is one of them.
-- Both are paths under the install root: a process is only ever stopped by its full path, never by
-- its bare image name, which would also stop another installation's copy of it.
local SERVICES = {
    ["DataService.Svr"] = {name = "TaiJiDataSvc", dir = "TaiJiDataSvc",
                           install = "TaiJiDataSvc\\install_TaiJiDataSvc.bat"},
    ["DataService.Client"] = {name = "TaiJiDataCollector", exe = "TaiJiDataClient\\DataCollector.exe",
                              dir = "TaiJiDataClient",
                              install = "TaiJiDataClient\\install_TaijiDataCollector.bat",
                              python = {"TaiJiDataClient\\DataCollector.exe", "TaiJiDataClient\\DataViewer.exe",
                                        "TaiJiDataClient\\tsdbAdmin.exe"},
                              servicePython = true},
    ["TaijiSim.PYSim"] = {name = "TaiJiOPCSim", exe = "TaiJiPYSim\\opcserver_win_i386\\taiji-opcsim-server.exe",
                          dir = "TaiJiPYSim",
                          install = "TaiJiPYSim\\install_taijiopcsim.bat", python = {"TaiJiPYSim\\pySim.exe"}},
}

local _hostServiceName = nil     -- target service, independent of the previous registration
-- The services this setup paused, in that order: {name, exe, expectedDirs, useHostExe, prevState,
-- stopConfirmed}. An entry is recorded BEFORE its stop is requested, so a service whose stop only
-- completes after StopSelectedComponents gave up waiting is still checked, and started again, by
-- RestorePausedServices on every exit path.
local _pausedServices = {}
local _postSetupRestoreDone = false

local SERVICE_POLLS, SERVICE_POLL_MS = 20, 500
local STOPPING = {stop_pending = true}
local STARTING = {start_pending = true, continue_pending = true}

local function IsUnderAnyDir(path, dirs)
    if path == nil or dirs == nil then return false end
    for _, dir in ipairs(dirs) do
        if IsUnderDir(path, dir) then
            return true
        end
    end
    return false
end

-- A component's service is this installation's when its ImagePath, read again on every call, runs
-- from the component's directory under the install root. Returns owned and the executable (nil when
-- the ImagePath cannot be read, which is never owned).
local function ComponentServiceOwned(service)
    local exe = ServiceExecutable(service.name)
    if service.name == "TaiJiDataCollector" then
        return DataCollectorRegistration(_dirCompany) == "owned", exe
    end
    return exe ~= nil and IsUnderDir(exe, _dirCompany .. "\\" .. service.dir), exe
end

local function ServiceConflictMessage(name, exe)
    if exe == nil then
        return string.format(_strResource.SERVICE_OWNER_UNKNOWN, name)
    end
    return string.format(_strResource.SERVICE_TAKEN, name, exe)
end

-- The conflict when a service named like a component's exists but is not this installation's
-- (registered to another directory, or its ImagePath unreadable); nil when there is no such service
-- or it is ours. A conflicting service is never stopped, started or recorded by this setup.
local function ComponentServiceConflict(service)
    if service.name == "TaiJiDataCollector" then
        if DataCollectorRegistration(_dirCompany) == "conflict" then
            return ServiceConflictMessage(service.name, ServiceExecutable(service.name))
        end
        return nil
    end
    if not ServiceExists(service.name) then
        return nil
    end
    local owned, exe = ComponentServiceOwned(service)
    if owned then
        return nil
    end
    return ServiceConflictMessage(service.name, exe)
end

-- Fails closed before anything is stopped or extracted when the service name of a selected
-- component is taken by another installation, as CheckHostServiceOwner does for the host service:
-- the component's install script refuses to register a service that exists, and starting that one
-- would run the other installation's copy. Returns true, or false and the conflict.
local function CheckComponentServiceOwners()
    for _, item in ipairs(_order) do
        local service = SERVICES[item.key]
        if service and ComponentSelected(item.key) then
            local conflict = ComponentServiceConflict(service)
            if conflict then
                installx.LogPrint("ERROR: " .. conflict)
                return false, conflict
            end
        end
    end
    return true
end

-- installx.ServiceState: the state's name; nil when there is no such service; "unknown" and a
-- Win32 error when the service control manager cannot tell, which is neither stopped nor absent.
-- A paused data collector is running: NSSM waits to start it again (DataCollectorState).
local function QueryServiceState(name)
    local state, err = installx.ServiceState(name)
    if name == "TaiJiDataCollector" and state == "paused" then
        return "running"
    end
    return state, err
end

local function DescribeServiceState(state, err)
    if state == "unknown" then
        return "unknown, error " .. tostring(err)
    end
    return tostring(state)
end

-- Running, or on its way there. A pause for an upgrade of files a service loads restores exactly
-- this: a service an administrator stopped stays stopped.
local function IsRunningState(state)
    return state == "running" or STARTING[state] == true
end

-- Reads the state again while it is one of `pending`, at most SERVICE_POLLS more times.
local function PollServiceState(name, pending)
    local state, err = QueryServiceState(name)
    local polls = 0
    while pending[state] and polls < SERVICE_POLLS do
        polls = polls + 1
        if installx.Sleep then
            installx.Sleep(SERVICE_POLL_MS)
        end
        state, err = QueryServiceState(name)
    end
    return state, err
end

-- Waits for a service asked to stop to reach "stopped"; one that no longer exists holds no file
-- either. A state that cannot be read never counts as stopped. Returns stopped, state, err.
local function WaitServiceStopped(name)
    local state, err = PollServiceState(name, STOPPING)
    return state == nil or state == "stopped", state, err
end

-- The state of a service StopSelectedComponents may pause: true and the state, or false and the
-- message when the service control manager cannot tell (setup stops rather than guess).
local function ReadPausableServiceState(name)
    local state, err = QueryServiceState(name)
    if state == "unknown" then
        local msg = string.format(_strResource.SERVICE_QUERY_FAILED, name, tostring(err))
        installx.LogPrint("ERROR: " .. msg)
        return false, msg
    end
    return true, state
end

-- Pauses the running service of `entry`: records it, has `stop` request the stop (and end the
-- service's own process at its path), then waits for "stopped". Returns true once confirmed;
-- otherwise false and the message, the entry staying recorded, unconfirmed, for
-- RestorePausedServices to read again and start once the stop has completed.
local function PauseService(entry, stop)
    if entry.name == "TaiJiDataCollector" and not ComponentServiceOwned(SERVICES["DataService.Client"]) then
        return false, ServiceConflictMessage(entry.name, ServiceExecutable(entry.name))
    end
    entry.stopConfirmed = false
    table.insert(_pausedServices, entry)
    stop()
    local stopped, state, err = WaitServiceStopped(entry.name)
    if not stopped then
        local msg = string.format(_strResource.SERVICE_STOP_FAILED, entry.name)
        installx.LogPrint("ERROR: " .. msg .. " (state=" .. DescribeServiceState(state, err) .. ")")
        return false, msg
    end
    entry.stopConfirmed = true
    return true
end

local function VerifyPausedServiceIdentity(entry)
    local curExe = ServiceExecutable(entry.name)
    if entry.name == "TaiJiDataCollector" and not ComponentServiceOwned(SERVICES["DataService.Client"]) then
        return false, curExe
    end
    if entry.exe == nil or curExe == nil or not SamePath(curExe, entry.exe) or not IsUnderAnyDir(curExe, entry.expectedDirs) then
        return false, curExe
    end
    return true, curExe
end

function PendingPausedServices()
    local names = {}
    for _, entry in ipairs(_pausedServices) do
        table.insert(names, entry.name)
    end
    return names
end

-- PostSetup has set up again (configured and started) the service `name` of a selected component
-- that StopSelectedComponents stopped: from now on it is PostSetup's, not restored from
-- _pausedServices. Entries of services paused for another component's upgrade are kept.
local function ForgetSelectedService(name)
    local kept = {}
    for _, entry in ipairs(_pausedServices) do
        if not (entry.selected and tostring(entry.name):lower() == tostring(name):lower()) then
            table.insert(kept, entry)
        end
    end
    _pausedServices = kept
end

-- This setup has just pointed the service `name` of a selected component at `exe` and read the new
-- command line back as written (the HostVM.exe -> TaijiHost.exe switch). The entry
-- StopSelectedComponents recorded for it follows, before the service is started: from now on
-- RestorePausedServices restores the service as this setup configured it, instead of refusing it
-- as changed by someone else. Returns the executable recorded before (nil when there is no entry),
-- for the switch to be undone.
local function RetargetSelectedService(name, exe)
    for _, entry in ipairs(_pausedServices) do
        if entry.selected and tostring(entry.name):lower() == tostring(name):lower() then
            local previous = entry.exe
            entry.exe = exe
            return previous
        end
    end
    return nil
end

-- This setup leaves the service `name` of a selected component as it finds it, and never starts
-- it: its ImagePath is no longer what this setup wrote or found there (another executable set by
-- someone else meanwhile, or one that cannot be read), or could not be put back. The entry
-- StopSelectedComponents recorded stays, and RestorePausedServices reports `msg` for it instead of
-- starting it. Returns true when there is an entry (the restore then reports it), false when there
-- is none (the caller reports it).
local function HoldSelectedService(name, msg)
    for _, entry in ipairs(_pausedServices) do
        if entry.selected and tostring(entry.name):lower() == tostring(name):lower() then
            entry.held = msg
            return true
        end
    end
    return false
end

-- PostSetup has issued the start of the service `name` of a selected component (`commandOk`: what
-- ProcessExecute returned, the result of waiting for the command, not its exit code). The entry
-- StopSelectedComponents recorded for it, if any, is dropped only once the start is confirmed:
-- the service still is the one recorded (its executable as recorded, which follows a switch this
-- setup made, RetargetSelectedService) and the service control manager reports it running, or
-- "start_pending" after a command that succeeded (a database that starts slowly).
-- "continue_pending" is not handed over: the restore waits for it and reports it. Otherwise the
-- entry stays. Returns why, then the executable, the state and its error as this read them:
--   "ok": handed over;
--   "identity_conflict" (the executable nil when none can be read): the service is no longer the
--     one recorded. The caller never stops, starts or cleans up after it, and
--     RestorePausedServices refuses to start it;
--   "not_running": it is that service, not confirmed started: RestorePausedServices starts it
--     again, waits for it, and keeps and reports it when it does not run;
--   nil: there is no entry.
local function HandOverSelectedService(name, commandOk)
    for _, entry in ipairs(_pausedServices) do
        if entry.selected and tostring(entry.name):lower() == tostring(name):lower() then
            local state, err = QueryServiceState(name)
            local idOk, curExe = VerifyPausedServiceIdentity(entry)
            if idOk and (state == "running" or (commandOk and state == "start_pending")) then
                ForgetSelectedService(name)
                return "ok", curExe, state, err
            end
            installx.LogPrint("Service " .. name .. " not confirmed started (state=" .. DescribeServiceState(state, err)
                .. ", command " .. (commandOk and "ok" or "failed") .. ", identity " .. (idOk and "ok" or "changed")
                .. "): kept for restoring")
            if not idOk then
                return "identity_conflict", curExe, state, err
            end
            return "not_running", curExe, state, err
        end
    end
    return nil
end

local function KeelHost(args)
    return installx.ProcessExecute("\"" .. _dirCompany .. "\\TaijiHost6\\TaijiHost.exe\" " .. args)
end

-- Stops the processes running the executable at `path`, and only those: never one of the same
-- name started from another directory.
local function StopProcessAtPath(path)
    if not installx.ProcessStopAtPath then
        installx.LogPrint("WARNING: ProcessStopAtPath unavailable, not stopping " .. tostring(path))
        return false
    end
    local stopped, err = installx.ProcessStopAtPath(path)
    if not stopped then
        installx.LogPrint("WARNING: cannot stop " .. tostring(path) .. " (error " .. tostring(err) .. ")")
    end
    return stopped, err
end

-- Stops the owned host service (either "KeelHost" or legacy "HostVM") using its registered
-- executable when present, without touching foreign services or HostVM5.
local function StopOwnedHostService(svcName)
    if not ServiceBelongsToInstallRoot(svcName) then
        return nil
    end
    local regExe = ServiceExecutable(svcName)
    if regExe and installx.FilePathExists(regExe) then
        if IsUnderDir(regExe, _dirCompany .. "\\HostVM") then
            installx.ProcessExecute("\"" .. regExe .. "\" --stop " .. svcName)
        end
        installx.ProcessExecute("\"" .. regExe .. "\" service stop " .. svcName)
    else
        -- A state that cannot be read may be running: asking a stopped service to stop is harmless.
        local state = QueryServiceState(svcName)
        if state ~= nil and state ~= "stopped" then
            installx.ProcessExecute("net.exe stop " .. svcName, true, 60)
        end
    end
    return regExe
end

-- Pauses this root's host service (KeelHost, or legacy HostVM) when it is running, and otherwise
-- ends a stray host process at its registered path. `selected`: the host is being upgraded, and
-- PostSetup configures and starts it again (HandOverSelectedService); until then, and on every exit
-- path that does not get there, RestorePausedServices restores it. Returns true or false, errMsg.
local function PauseHostService(selected, _hostServiceName)
    _hostServiceName = _hostServiceName or ActiveHostServiceName()
    if not ServiceBelongsToInstallRoot(_hostServiceName) then
        return true
    end
    -- Read before stopping: only a host service that was running is stopped and restored.
    local hostExe = ServiceExecutable(_hostServiceName)
    local readable, prevState = ReadPausableServiceState(_hostServiceName)
    if not readable then
        return false, prevState
    end
    if IsRunningState(prevState) then
        local expectedDirs = {_dirCompany .. "\\HostVM", _dirCompany .. "\\KeelHost", _dirCompany .. "\\TaijiHost6"}
        return PauseService({
            name = _hostServiceName,
            exe = hostExe,
            expectedDirs = expectedDirs,
            useHostExe = true,
            prevState = prevState,
            selected = selected,
        }, function()
            local stoppedExe = StopOwnedHostService(_hostServiceName) or hostExe
            if stoppedExe then
                StopProcessAtPath(stoppedExe)
            end
        end)
    end
    -- Not running: nothing to restore. A host being upgraded is still asked to stop, as before
    -- (harmless when stopped, and it ends one the service control manager does not report).
    local stoppedExe = (selected and StopOwnedHostService(_hostServiceName)) or hostExe
    if stoppedExe then
        StopProcessAtPath(stoppedExe)
    end
    return true
end

-- Stops what holds files of the selected components open. Nothing of a component that is not
-- selected is stopped, except what loads the WinPy313 or identification files being replaced:
-- KeelHost (or legacy HostVM), coexisting HostVM5, and the data collector's / pySim's Python
-- launchers. A service registered to another directory is left alone, and so are its processes.
-- Every running service stopped here, a selected component's own included, is recorded BEFORE its
-- stop is requested, and RestorePausedServices() restores it on every exit path, including one
-- whose stop completes late, unless PostSetup has set it up again. A service whose state cannot be
-- read stops the setup. Returns true or false, errMsg.
function StopSelectedComponents()
    _hostServiceName = ActiveHostServiceName()
    if #_pausedServices > 0 then
        -- Left by an earlier attempt: never start over services still waiting to be restored.
        local restored, restoreErr = RestorePausedServices()
        if not restored then
            return false, restoreErr
        end
    end
    _pausedServices = {}
    if ComponentSelected("TaijiMPC.TaijiMPC6") then
        installx.LogPrint("Stop TaiJiMPC6 client: " .. _dirExeFullPath)
        StopProcessAtPath(_dirExeFullPath)
    end

    local hostFilesChange = ComponentSelected("Common.WinPy313") or ComponentSelected("Common.Ident")
    local upgrading = ComponentSelected("TaijiMPC.KeelHost")
    if upgrading or hostFilesChange then
        for _, name in ipairs({"HostVM", "KeelHost"}) do
            if name ~= _hostServiceName then
                local paused, pauseErr = PauseHostService(upgrading, name)
                if not paused then return false, pauseErr end
            end
        end
    end
    if upgrading then
        local paused, pauseErr = PauseHostService(true)
        if not paused then
            return false, pauseErr
        end
        installx.LogPrint("Stop KeelHost process under " .. _dirCompany)
        StopProcessAtPath(_dirCompany .. "\\TaijiHost6\\TaijiHost.exe")
        if installx.FilePathExists(_dirCompany .. "\\HostVM\\HostVM.exe") then
            StopProcessAtPath(_dirCompany .. "\\HostVM\\HostVM.exe")
        end
    elseif hostFilesChange and _installed["TaijiMPC.KeelHost"] then
        local paused, pauseErr = PauseHostService(false)
        if not paused then
            return false, pauseErr
        end
    end
    if ComponentSelected("Common.Ident") then
        StopProcessAtPath(_dirCompany .. "\\Common\\Ident32\\TaijiIdent32.exe")
    end

    local pythonChanges = ComponentSelected("Common.WinPy313")
    -- When upgrading an already-installed shared WinPy313, pause a coexisting HostVM5 service
    -- under the same install root if it is running so its loaded .pyd/.dll files do not trigger
    -- sharing violations during extraction; RestorePausedServices() restarts it on EVERY exit
    -- path (success, prepare/unzip/postsetup failure, or cancel) without modifying its config.
    if pythonChanges and _installed["Common.WinPy313"] then
        for _, name in ipairs({"HostVM5", "TaijiHost5"}) do
            local hostvm5Exe = ServiceExecutable(name)
            local ours = name == "TaijiHost5" and SamePath(hostvm5Exe, _dirCompany .. "\\TaijiHost5\\TaijiHost.exe")
                or name == "HostVM5" and (SamePath(hostvm5Exe, _dirCompany .. "\\HostVM5\\HostVM.exe")
                    or SamePath(hostvm5Exe, _dirCompany .. "\\HostVM5\\KeelHost.exe"))
            if ours then
                local readable, prevState = ReadPausableServiceState(name)
                if not readable then
                    return false, prevState
                end
                if IsRunningState(prevState) then
                    installx.LogPrint("Pause coexisting HostVM5 service (state=" .. tostring(prevState) .. ") during WinPy313 upgrade ...")
                    local paused, pauseErr = PauseService({
                        name = name,
                        exe = hostvm5Exe,
                        expectedDirs = {_dirCompany .. "\\" .. name},
                        useHostExe = false,
                        prevState = prevState,
                    }, function()
                        installx.ProcessExecute("net.exe stop " .. name, true, 60)
                        StopProcessAtPath(hostvm5Exe)
                    end)
                    if not paused then
                        return false, pauseErr
                    end
                end
            end
        end
    end
    for _, item in ipairs(_order) do
        local service = SERVICES[item.key]
        if service then
            local selected = ComponentSelected(item.key)
            -- Installed and not upgraded, but its Python launchers hold the WinPy313 being replaced.
            local paused = not selected and pythonChanges and _installed[item.key] and service.python ~= nil
            -- The service is this installation's when it runs from the component's directory here.
            local serviceDir = _dirCompany .. "\\" .. service.dir
            local owned, svcExe = ComponentServiceOwned(service)
            local exists = ServiceExists(service.name)
            if (selected or (paused and svcExe and IsUnderDir(svcExe, serviceDir))) and service.name == "TaiJiDataCollector" then
                local state = DataCollectorRegistration(_dirCompany)
                if state == "conflict" then return false, ServiceConflictMessage(service.name, svcExe) end
                exists = state ~= "absent"
            end
            if selected and exists and not owned then
                -- StartSetup and PrepareInstall refused this (CheckComponentServiceOwners): the
                -- service changed while the ones before it were stopping. Nothing of it is stopped,
                -- nothing is extracted, and FailPrepare restores what was stopped before it.
                local msg = ServiceConflictMessage(service.name, svcExe)
                installx.LogPrint("ERROR: " .. msg)
                return false, msg
            elseif paused and service.servicePython and exists and not owned then
                installx.LogPrint("Skip service " .. service.name .. " of another installation (" .. tostring(svcExe) .. ")")
            elseif selected and exists then
                -- Recorded when running, like a paused service, until PostSetup starts it again.
                local readable, prevState = ReadPausableServiceState(service.name)
                if not readable then
                    return false, prevState
                end
                local function stop()
                    installx.LogPrint("Stop service " .. service.name .. " ...")
                    installx.ProcessExecute("net.exe stop " .. service.name, true, 60)
                    if service.exe then StopProcessAtPath(_dirCompany .. "\\" .. service.exe) end
                end
                if IsRunningState(prevState) then
                    local stopped, stopErr = PauseService({
                        name = service.name,
                        exe = svcExe,
                        expectedDirs = {serviceDir},
                        useHostExe = false,
                        prevState = prevState,
                        selected = true,
                    }, stop)
                    if not stopped then
                        return false, stopErr
                    end
                elseif service.name ~= "TaiJiDataCollector" then
                    stop()
                end
            elseif paused and service.servicePython and exists then
                local readable, prevState = ReadPausableServiceState(service.name)
                if not readable then
                    return false, prevState
                end
                if IsRunningState(prevState) then
                    installx.LogPrint("Pause service " .. service.name .. " (state=" .. tostring(prevState) .. ") ...")
                    local stopped, pauseErr = PauseService({
                        name = service.name,
                        exe = svcExe,
                        expectedDirs = {serviceDir},
                        useHostExe = false,
                        prevState = prevState,
                    }, function()
                        installx.ProcessExecute("net.exe stop " .. service.name, true, 60)
                        if service.exe then StopProcessAtPath(_dirCompany .. "\\" .. service.exe) end
                    end)
                    if not stopped then
                        return false, pauseErr
                    end
                end
            end
            -- Only this installation's launchers, by their full paths.
            if selected or paused then
                for _, exe in ipairs(service.python or {}) do
                    StopProcessAtPath(_dirCompany .. "\\" .. exe)
                end
            end
        end
    end
    return true
end

-- nil while `entry` still is the service that was paused (same executable, under the expected
-- directories), otherwise the SERVICE_IDENTITY_CHANGED message. Read again after every wait: the
-- ImagePath may change while the state is polled.
local function PausedServiceIdentityError(entry)
    local idOk, curExe = VerifyPausedServiceIdentity(entry)
    if idOk then
        return nil
    end
    local msg = string.format(_strResource.SERVICE_IDENTITY_CHANGED, entry.name, tostring(curExe))
    installx.LogPrint("ERROR: " .. msg)
    return msg
end

-- Restores one paused service: nil once it is confirmed running and still is the service that was
-- paused, otherwise the message (the entry then stays recorded).
local function RestorePausedService(entry)
    if entry.held then
        installx.LogPrint("Paused service " .. entry.name .. " left as found, not started: " .. entry.held)
        return entry.held
    end
    local idErr = PausedServiceIdentityError(entry)
    if idErr then
        return idErr
    end
    local state, err = PollServiceState(entry.name, STOPPING)
    if state == "stopped" then
        -- Waiting out a late stop takes up to 10 s: the service is started by its name only if it
        -- still is the one paused.
        idErr = PausedServiceIdentityError(entry)
        if idErr then
            return idErr
        end
        if not entry.stopConfirmed then
            installx.LogPrint("Paused service " .. entry.name .. " stopped late")
            entry.stopConfirmed = true
        end
        installx.LogPrint("Restart paused service " .. entry.name .. " ...")
        if entry.useHostExe and entry.exe and installx.FilePathExists(entry.exe) then
            installx.ProcessExecute("\"" .. entry.exe .. "\" service start " .. entry.name)
        else
            installx.ProcessExecute("net.exe start " .. entry.name, true, 60)
        end
        state, err = PollServiceState(entry.name, STARTING)
    elseif STARTING[state] then
        state, err = PollServiceState(entry.name, STARTING)
    end
    local msg
    if state == "stop_pending" then
        msg = string.format(_strResource.SERVICE_STOP_UNCONFIRMED, entry.name)
    elseif state == "unknown" then
        msg = string.format(_strResource.SERVICE_QUERY_FAILED, entry.name, tostring(err))
    elseif state ~= "running" then
        msg = string.format(_strResource.SERVICE_RESTART_FAILED, entry.name)
    end
    if msg then
        installx.LogPrint("ERROR: " .. msg .. " (state=" .. DescribeServiceState(state, err) .. ")")
        return msg
    end
    -- Running: the entry is only dropped while the service still is the one paused.
    return PausedServiceIdentityError(entry)
end

-- Restores all services paused by StopSelectedComponents() (idempotent), whether or not their stop
-- was confirmed. For every pending entry:
--   0. Reports one PostSetup left as it found it (HoldSelectedService) and does not start it;
--   1. Re-verifies executable path & install-root identity (refuses to start if tampered);
--   2. Reads the state again, waiting while it is "stop_pending": a stop that completed late is
--      restored like any other, and a service running again needs nothing;
--   3. Verifies the identity again, then starts a stopped one via SCM (or owned host executable)
--      and polls ServiceState until a terminal state;
--   4. Removes the entry from _pausedServices ONLY when confirmed in "running" state (never
--      accepts "start_pending" or "continue_pending" as restored) AND its identity verified once
--      more. One still stopping, one whose state cannot be read, one that does not start and one
--      whose ImagePath changed at any of these points stay recorded, each with its error.
-- Returns (true) when all paused services are confirmed running, or (false, errMsg) while
-- keeping any failed entries in _pausedServices.
function RestorePausedServices()
    if #_pausedServices == 0 then
        return true
    end
    local remaining = {}
    local errs = {}
    for _, entry in ipairs(_pausedServices) do
        local msg = RestorePausedService(entry)
        if msg then
            table.insert(remaining, entry)
            table.insert(errs, msg)
        end
    end
    _pausedServices = remaining
    if #errs > 0 then
        return false, table.concat(errs, _strResource.HINT_SEP)
    end
    return true
end

-- Called by the native framework when preparation, extraction, or cancellation aborts installation
-- before PostSetup completes.
function OnInstallAborted()
    installx.LogPrint("OnInstallAborted: restoring paused services ...")
    local callOk, restoredOk, err = xpcall(RestorePausedServices, function(e)
        installx.LogPrint("ERROR: OnInstallAborted raised Lua error: " .. tostring(e))
        return e
    end)
    if not callOk then
        return false, tostring(restoredOk)
    end
    if not restoredOk and err then
        ErrorHint(err)
    end
    return restoredOk, err
end

-- A selected component's service: registered by its install_*.bat on a fresh install, started
-- again on an upgrade (the scripts refuse to register a service that exists). A service of that
-- name that is not this installation's (its ImagePath read again here, outside the component's
-- directory or unreadable) is never started: that would run the other installation's copy while
-- this one's is not registered. Returns true, or false and the conflict. A service this setup
-- stopped and starts again here is no longer restored from _pausedServices once its start is
-- confirmed (HandOverSelectedService); one that did not start, or one in conflict, stays recorded:
-- RestorePausedServices starts it again or refuses to (its ImagePath changed), and reports it.
local function SetupComponentService(key, waitSec)
    local service = SERVICES[key]
    if not ComponentSelected(key) then
        return true
    end
    local commandOk
    if service.name == "TaiJiDataCollector" then
        local state = DataCollectorState(_dirCompany)
        if state == "absent" then
            commandOk = RunDataCollectorBatch(_dirCompany, false)
        elseif state == "stopped" then
            -- The state below decides, not the exit code: net.exe also reports failure when NSSM is
            -- already waiting to start an unconfigured collector again. nil: not run, or timed out.
            local exit, _, _, _, timeout = installx.ProcessCaptureOutput("net.exe start TaiJiDataCollector", waitSec)
            commandOk = exit ~= nil and not timeout
        elseif state == "running" then
            commandOk = true
        else
            return false, ServiceConflictMessage(service.name, ServiceExecutable(service.name))
        end
        if not commandOk or PollServiceState(service.name, STARTING) ~= "running"
            or DataCollectorState(_dirCompany) ~= "running" then
            return false, string.format(_strResource.SERVICE_RESTART_FAILED, service.name)
        end
    elseif ServiceExists(service.name) then
        local conflict = ComponentServiceConflict(service)
        if conflict then
            installx.LogPrint("ERROR: not starting " .. service.name .. ": " .. conflict)
            return false, conflict
        end
        commandOk = installx.ProcessExecute("net.exe start " .. service.name, true, waitSec)
    else
        commandOk = RunBatchFile(_dirCompany .. "\\" .. service.install, waitSec)
    end
    HandOverSelectedService(service.name, commandOk)
    return true
end

----------------------------------------------------------------------------------------------------
-- Directory security
--
-- The components run as SYSTEM (the KeelHost/HostVM, TaiJiDataSvc, TaiJiDataCollector and
-- TaiJiOPCSim services, and the WinPy313 and Common\Ident32 code they load), elevated
-- (Uninstall\UnInstall.exe, the installers in Common\) or for every user at logon (TaiJiMPC6\).
-- Below C:\ every user may create folders and files, inherited by every new folder, so any user
-- could otherwise add a KeelHost module, a keelhost.d fragment, a Python module or a DLL next to
-- one of them and have it run with those rights. installx.FilePathSecure creates a directory as
-- needed, refuses a junction on the way or inside, a directory another user owns and, in an
-- existing directory, any file or directory another user owns (one planted while it had C:\'s
-- DACL), and gives the tree Administrators as owner and a protected DACL: SYSTEM and Administrators
-- full control, Users read & execute, or no access in the private subdirectories, which Users can
-- read at no point.
--
-- Only the directories of the components we build are secured. The third-party ones (vendor) keep the
-- permissions they inherit from the install root, by the owner's decision (2026-12-25): their programs
-- write next to themselves when run without elevation. TaiJiDataSvc\data alone gives Users no access.
-- So the root is never secured either, not even one this run creates (PrepareInstallRoot); other
-- products live there too (KeelBase's C:\TaijiControl\KeelBase keeps Users out of its Data\). A
-- directory another user creates there first is refused by FilePathSecure.

local _projectsSecured = false  -- KeelHost's projects directories are secured in this run

-- "C:\\a\\TaijiHost6\\..\\b" -> "C:\\a\\b".
local function CollapsePath(path)
    local parts = {}
    for part in path:gmatch("[^\\]+") do
        if part == ".." then
            if #parts > 1 then table.remove(parts) end
        elseif part ~= "." then
            table.insert(parts, part)
        end
    end
    return table.concat(parts, "\\")
end

local function IsBelow(path, dir)
    local prefix = dir:lower() .. "\\"
    return #path > #prefix and path:sub(1, #prefix):lower() == prefix
end

-- The same directory, one inside the other, or the other way round.
local function Overlaps(a, b)
    return a:lower() == b:lower() or IsBelow(a, b) or IsBelow(b, a)
end

-- The directory of a component (present or not) that path is, holds or lies in; nil for none.
-- Also includes the legacy HostVM\ directory so its DACL (and hostvm.d\'s) is never weakened.
local function OverlappingComponentDir(path)
    for _, group in ipairs(COMPONENTS) do
        for _, item in ipairs(group.items) do
            for _, dir in ipairs(item.dirs or {}) do
                local componentDir = _dirCompany .. "\\" .. dir
                if Overlaps(path, componentDir) then return componentDir end
            end
        end
    end
    for _, name in ipairs({"HostVM", "KeelHost", "HostVM5", "TaijiHost5"}) do
        local legacyDir = _dirCompany .. "\\" .. name
        if Overlaps(path, legacyDir) then return legacyDir end
    end
    return nil
end

-- Other products under the root whose installers secure their own install path and keep
-- directories in it without any access for Users (KeelBaseSetup's Data\), by the key that records
-- the path (InstallPath).
local SECURED_PRODUCT_KEYS = {"Software\\TaijiControl\\KeelBase"}

-- The recorded install path of such a product that path is, holds or lies in; nil for none.
local function OverlappingProductDir(path)
    for _, key in ipairs(SECURED_PRODUCT_KEYS) do
        local dir = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, key, "InstallPath")
        if type(dir) == "string" and IsLocalAbsolutePath((dir:gsub("/", "\\"))) then
            dir = CollapsePath((dir:gsub("/", "\\")))
            if Overlaps(path, dir) then return dir end
        end
    end
    return nil
end

-- The active main host config (and its parent directory) to read projects_dir / metadb_path from:
-- KeelHost\keelhost.xml once present, else legacy HostVM\keelhost.xml or HostVM\hostvm.xml.
local function ResolveHostConfigPath()
    local candidates = {
        {_dirCompany .. "\\TaijiHost6\\keelhost.xml", _dirCompany .. "\\TaijiHost6"},
        {_dirCompany .. "\\HostVM\\keelhost.xml",   _dirCompany .. "\\HostVM"},
        {_dirCompany .. "\\HostVM\\hostvm.xml",     _dirCompany .. "\\HostVM"},
    }
    for _, entry in ipairs(candidates) do
        if installx.FilePathExists(entry[1]) then
            return entry[1], entry[2]
        end
    end
    return nil, nil
end

-- KeelHost loads its projects, Python code among them, from projects_dir and keeps their list in
-- metadb_path, as SYSTEM, and creates them on its first start. keelhost.xml names them relative to
-- KeelHost\ (or legacy HostVM\), where the service runs. Returns the directories below the install
-- root. Left out, and logged: one elsewhere, which belongs to the site; one that is, holds or lies
-- in a component's directory, which is secured with that component (securing it again would undo
-- keelhost.d\'s DACL) or, a third-party one, never; the default TaiJiMPC_Projects or one in it,
-- which stays open to Users (OpenProjectsDirectory); and one that overlaps another product's
-- install path, which that product's installer secures (giving Users read there would undo
-- KeelBase's Data\ DACL).
function HostProjectDirs()
    local config, hostDir = ResolveHostConfigPath()
    if config == nil then
        return {}
    end
    local dirs, seen = {}, {}
    for _, name in ipairs({"projects_dir", "metadb_path"}) do
        local value = installx.HostVMInfoAttribute(config, name)
        if type(value) == "string" and value ~= "" then
            local path = value:gsub("/", "\\")
            if path:match("^\\") or (path:match("^%a:") and not IsLocalAbsolutePath(path)) then
                path = nil  -- UNC, or relative to a drive's root or current directory: not below the root
            elseif not IsLocalAbsolutePath(path) then
                path = hostDir .. "\\" .. path
            end
            if path then
                path = CollapsePath(path)
                if name == "metadb_path" then path = path:match("^(.*)\\[^\\]+$") end
            end
            local componentDir = path and OverlappingComponentDir(path)
            local productDir = path and OverlappingProductDir(path)
            if path == nil or not IsBelow(path, _dirCompany) then
                installx.LogPrint("KeelHost " .. name .. " " .. value .. " is outside " .. _dirCompany .. ", not secured")
            elseif componentDir then
                installx.LogPrint("KeelHost " .. name .. " " .. value .. " overlaps component directory " .. componentDir .. ", not secured as projects")
            elseif Overlaps(path, _dirCompany .. "\\TaiJiMPC_Projects")
                or Overlaps(path, _dirCompany .. "\\TaiJiOPCSim") then
                installx.LogPrint("KeelHost " .. name .. " " .. value .. " is open to Users, not secured")
            elseif productDir then
                installx.LogPrint("KeelHost " .. name .. " " .. value .. " overlaps " .. productDir .. ", which its own setup secures; not secured")
            elseif not seen[path:lower()] then
                seen[path:lower()] = true
                table.insert(dirs, path)
            end
        elseif value == nil then
            installx.LogPrint("Cannot read " .. name .. " from " .. config)
        end
    end
    return dirs
end

-- Users may read the projects, as before (decided on PR #20); none of them overlaps a
-- component's directory or another product's install path (HostProjectDirs).
-- Returns true, or false, the path FilePathSecure refused and the Win32 error.
function SecureHostProjects()
    for _, dir in ipairs(HostProjectDirs()) do
        installx.LogPrint("Secure " .. dir .. " ...")
        local secured, problem, code = installx.FilePathSecure(dir, true)
        if not secured then
            return false, problem, code
        end
    end
    _projectsSecured = true
    return true
end

-- Secures only the directories of our own components selected for this run (unselected installed
-- components are left untouched so upgrading one component never scans tens of thousands of
-- unrelated files). When KeelHost is selected on a legacy HostVM site, also audits/locks HostVM\
-- before migration and secures KeelHost's projects directories when config already exists; else
-- PostSetup secures projects once it has created keelhost.xml.
-- Returns true, or false, the path FilePathSecure refused and the Win32 error.
function SecureInstallDirectories()
    _projectsSecured = false
    local rootOk, rootProblem, rootCode = PrepareInstallRoot(_dirCompany)
    if not rootOk then
        return false, rootProblem, rootCode
    end
    -- Each directory once (two items fill Common\), with the private subdirectories of every item.
    local dirs, private, createPrivate = {}, {}, {}
    local function addDir(dir, privNames, shouldCreateMissing)
        local key = dir:lower()
        if private[key] == nil then
            private[key] = {}
            createPrivate[key] = shouldCreateMissing ~= false
            table.insert(dirs, dir)
        end
        for _, name in ipairs(privNames or {}) do
            table.insert(private[key], name)
        end
    end
    for _, item in ipairs(_order) do
        if ComponentSelected(item.key) and not item.vendor then
            if item.key == "TaijiMPC.KeelHost" then
                addDir("TaijiHost6", {"keelhost.d"}, true)
                if installx.FilePathExists(_dirCompany .. "\\KeelHost\\KeelHost.exe") then
                    addDir("KeelHost", {"keelhost.d", "hostvm.d"}, false)
                end
                -- Always audit and lock down legacy HostVM\ (and its hostvm.d / keelhost.d) before
                -- stopping services or copying any config/fragments/scripts into SYSTEM's KeelHost\.
                -- Never create missing subdirs inside the legacy directory.
                if IsLegacyHostVMSite() and installx.FilePathExists(_dirCompany .. "\\HostVM") then
                    addDir("HostVM", {"hostvm.d", "keelhost.d"}, false)
                end
            else
                for _, dir in ipairs(item.dirs or {}) do
                    addDir(dir, (item.privateSubdirs or {})[dir], true)
                end
            end
        end
    end
    for _, dir in ipairs(dirs) do
        local path = _dirCompany .. "\\" .. dir
        local names = private[dir:lower()]
        installx.LogPrint("Secure " .. path .. (#names > 0 and (", no access for Users to " .. table.concat(names, ", ")) or "") .. " ...")
        local secured, problem, code = installx.FilePathSecure(path, true, names)
        if not secured then
            return false, problem, code
        end
        -- One that exists got its DACL in that call; one that does not is created now, without
        -- access for Users, before the archive fills it (only for active component dirs).
        if createPrivate[dir:lower()] then
            for _, name in ipairs(names) do
                local sub = path .. "\\" .. name
                if not installx.FilePathExists(sub) then
                    secured, problem, code = installx.FilePathSecure(sub, false)
                    if not secured then
                        return false, problem, code
                    end
                end
            end
        end
    end
    if ComponentSelected("TaijiMPC.KeelHost") and ResolveHostConfigPath() ~= nil then
        local secured, problem, code = SecureHostProjects()
        if not secured then
            return false, problem, code
        end
    end
    for _, item in ipairs(_order) do
        if item.vendor and ComponentSelected(item.key) then
            local ok, problem, code
            if item.key == "DataService.Svr" then
                ok, problem, code = PrepareDataServiceDirectory(_dirCompany)
            else
                ok, problem, code = PrepareVendorDirectories(_dirCompany, item.dirs)
            end
            if not ok then return false, problem, code end
        end
    end
    return true
end

-- The old tree remains a rollback copy. Both roots must have passed FilePathSecure.
-- Copy only missing site files, never overlay a newer installation or import old binaries.
local function CopyHostSite(src, dst)
    local files = installx.FilePathListFiles(src)
    local dirs = installx.FilePathListDirs(src)
    if not files or not dirs then return false end
    for _, name in ipairs(files) do
        local lower = name:lower()
        local target = dst .. "\\" .. name
        -- A site module can consist of a manifest, DLL, Python extensions and helper scripts.
        local obsolete = lower == "keelhost.exe" or lower == "hostvm.exe" or lower == "hostctrl.exe"
            or lower == "install.bat" or lower == "uninstall.bat" or lower == "console.bat"
            or lower == "keelhost.default.xml" or lower == "hostvm.default.xml"
        if not obsolete and not installx.FilePathExists(target) then
            if not installx.FilePathCopy(src .. "\\" .. name, target, true) then return false end
        end
    end
    for _, name in ipairs(dirs) do
        local target = dst .. "\\" .. name
        if not installx.FilePathExists(target) and not installx.FilePathMkdir(target) then return false end
        if not CopyHostSite(src .. "\\" .. name, target) then return false end
    end
    return true
end

local _lastFailMessage = nil
local _setupFailedNotified = false

local function FailSetup(message)
    _lastFailMessage = tostring(message)
    installx.DuiTextColor("errortiplab", 0xFFFF0000)
    ErrorHint(message)
    SetAttribute("errortiplab", "tooltip", tostring(message))
    -- The installation starts from the component page: say it there too, in red, where the
    -- user can correct the selection. The next change on the page puts the hint back.
    if installx.DuiTabSelect("installlayout") == 2 then
        installx.DuiText("comphintlab", tostring(message))
        SetAttribute("comphintlab", "tooltip", tostring(message))
        installx.DuiTextColor("comphintlab", 0xFFFF0000)
    end
    -- A silent install has nobody to correct the selection and would wait forever.
    if installx.SysGetArg("s") and installx.SetupFailed then
        _setupFailedNotified = true
        installx.SetupFailed(message)
    end
end

-- Heavy pre-extraction steps (directory ACL check/hardening, service/process stop, and queuing the
-- unzip jobs). Runs on the background prepare worker thread when installx.RunAsyncPrepare is
-- available, so the UI thread switches to the progress page and repaints immediately.
function PrepareInstall()
    local plan = _pendingPlan or ComponentPlan()
    _pendingPlan = nil

    -- A failure restores what StopSelectedComponents paused (or an earlier attempt left paused)
    -- and says when it cannot.
    local function FailPrepare(message)
        local restoredOk, restoreErr = RestorePausedServices()
        local msg = tostring(message)
        if not restoredOk and restoreErr and restoreErr ~= msg then
            msg = msg .. _strResource.HINT_SEP .. restoreErr
        end
        FailSetup(msg)
        return false
    end

    -- The service owners StartSetup checked are read again before anything is secured, stopped or
    -- extracted: on the worker thread this runs later, and a service taken over meanwhile must
    -- fail the preparation before any service of this installation is stopped for it.
    local hostOwnerOk, hostOwnerError = CheckHostServiceOwner()
    if not hostOwnerOk then
        return FailPrepare(hostOwnerError)
    end
    local servicesOk, serviceConflict = CheckComponentServiceOwners()
    if not servicesOk then
        return FailPrepare(serviceConflict)
    end

    local secured, problem, code = SecureInstallDirectories()
    if not secured then
        FailSetup(string.format(_strResource.UNSAFE_PATH, tostring(problem), tostring(code)))
        return false
    end
    -- Selected or not: an earlier version hardened every one it installed.
    RestoreVendorDirectories(_dirCompany)
    OpenProjectsDirectory(_dirCompany, ComponentSelected("TaijiMPC.KeelHost") or ComponentSelected("TaijiMPC.TaijiMPC6"))
    OpenOpcSimDirectory(_dirCompany)

    installx.DuiProgress("installprogress", 4, _strResource.STOPPING_SERVICES)
    local stopOk, stopErr = StopSelectedComponents()
    if not stopOk then
        return FailPrepare(stopErr)
    end

    local old, new = _dirCompany .. "\\KeelHost", _dirCompany .. "\\TaijiHost6"
    if ComponentSelected("TaijiMPC.KeelHost") and installx.FilePathExists(old .. "\\KeelHost.exe")
        and not installx.FilePathExists(new .. "\\TaijiHost.exe") then
        if not CopyHostSite(old, new) then return FailPrepare(_strResource.KEELHOST_CONFIG_FAILED .. old) end
    end

    local resourceIDs = {}
    _unzipTotal, _unzipDone, _lastPercent = 0, 0, 0
    for _, item in ipairs(plan) do
        installx.LogPrint("Install component " .. item.key .. " (resource " .. item.res .. ", " .. FormatSize(item.info.size) .. ")")
        table.insert(resourceIDs, item.res)
        _unzipTotal = _unzipTotal + item.info.size
    end
    for _, item in ipairs(_order) do
        if item.info and not _selected[item.key] then
            installx.LogPrint("Skip component " .. item.key .. (_installed[item.key] and " (installed, kept as is)" or ""))
        end
    end
    if #resourceIDs == 0 then
        return FailPrepare(_strResource.EXTRACT_START_FAILED)
    end
    local config = "TaiJiDataClient\\config.ini"
    local preserve = ComponentSelected("DataService.Client") and installx.FilePathExists(_dirCompany .. "\\" .. config)
    local unzipOk = installx.FilePathUnzip(resourceIDs, _dirCompany, preserve and {config} or nil)
    if not unzipOk then
        return FailPrepare(_strResource.EXTRACT_START_FAILED)
    end
    return true
end

function StartSetup()

	installx.LogPrint("Require Admin Promote ...")
    isAdmin = installx.RunAsAdmin()

    if _argError then
        return FailSetup(_argError)
    end
    -- The page keeps the selection consistent; this also covers any path the page did not see.
    ReconcileComponentDependencies()
    local plan, optional = ComponentPlan(), 0
    for _, item in ipairs(plan) do
        if not item.required then optional = optional + 1 end
    end
    if optional == 0 then
        return FailSetup(_strResource.NOTHING_SELECTED)
    end

    if ComponentSelected("TaijiMPC.KeelHost") and not ComponentSelected("Common.WinPy313")
        and not WinPyHasPyKeelHost() then
        return FailSetup(_strResource.WINPY_NEEDS_PYKEELHOST)
    end

    local ownerOk, ownerError = CheckHostServiceOwner()
    if not ownerOk then
        return FailSetup(ownerError)
    end
    local servicesOk, serviceConflict = CheckComponentServiceOwners()
    if not servicesOk then
        return FailSetup(serviceConflict)
    end

	installx.LogPrint("CheckDiskSpace ...")
    local spaceOk, spaceError = CheckDiskSpace()
    if not spaceOk then
        return FailSetup(spaceError)
    end

    -- Switch to the progress page immediately before running directory security checks and service
    -- stops so the UI repaints right away and never hangs/blacks out on click.
    if installx.DuiTabSelect("installlayout") > 0 then
        ShowMainPage()
    end
    CustomLayeroutHide()
    installx.DuiVisible("custombtn", false)
    installx.DuiVisible("errortiplab", false)

    installx.DuiEnable("closebtn", false)
    installx.DuiVisible("nextbtn", false)
    installx.DuiVisible("starinstallbtn", false)
    installx.DuiVisible("sureportlayout", false)
    installx.DuiVisible("installprogress", true)
    installx.DuiProgress("installprogress", 2, _strResource.PREPARING)

    _lastFailMessage = nil
    _setupFailedNotified = false
    local function RunPrepareSync()
        local callOk, prepOk = xpcall(PrepareInstall, function(err)
            installx.LogPrint("ERROR: PrepareInstall raised Lua error: " .. tostring(err))
            return err
        end)
        if not callOk or not prepOk then
            local restoredOk, restoreErr = RestorePausedServices()
            if not callOk then
                local msg = _strResource.INSTALL_FAILED .. ": " .. tostring(prepOk)
                if not restoredOk and restoreErr then
                    msg = msg .. _strResource.HINT_SEP .. restoreErr
                end
                FailSetup(msg)
            elseif not restoredOk and restoreErr then
                FailSetup(restoreErr)
            end
            if not _setupFailedNotified and installx.SetupFailed then
                _setupFailedNotified = true
                installx.SetupFailed(_lastFailMessage or (callOk and "in PrepareInstall" or tostring(prepOk)))
            end
            installx.DuiEnable("closebtn", true)
            return false
        end
        return true
    end

    _pendingPlan = plan
    if installx.RunAsyncPrepare then
        if not installx.RunAsyncPrepare("PrepareInstall") then
            RunPrepareSync()
        end
    else
        RunPrepareSync()
    end
end

-- Moves a legacy file or directory inside `parentDir` to a non-conflicting backup name
-- (`legacy-backup-<baseName>[-N]`) so KeelHost never refuses to start and no user file is lost.
local function MoveToLegacyBackup(path, parentDir, baseName)
    if not installx.FilePathExists(path) then
        return true
    end
    local candidate = parentDir .. "\\legacy-backup-" .. baseName
    if installx.FilePathExists(candidate) then
        local idx = 1
        while installx.FilePathExists(candidate .. "-" .. idx) do
            idx = idx + 1
        end
        candidate = candidate .. "-" .. idx
    end
    if installx.FilePathMove then
        local ok, moveErr = installx.FilePathMove(path, candidate)
        if ok then
            installx.LogPrint("Backed up legacy entry: " .. path .. " -> " .. candidate)
            return true
        end
        installx.LogPrint("Failed to move legacy entry " .. path .. " -> " .. candidate .. ": ", moveErr)
        return false
    end
    -- Fallback for minimal environments without FilePathMove: copy file (if not dir) then delete.
    installx.FilePathCopy(path, candidate, true)
    return installx.FilePathDelete(path) == true
end

-- Backs up the legacy site's metadb (subvm.db) before migrating from HostVM\ to KeelHost\.
local function BackupLegacyMetadb(legacyConfigPath)
    local metadb = installx.HostVMInfoAttribute(legacyConfigPath, "metadb_path")
    if type(metadb) ~= "string" or metadb == "" then
        return true
    end
    local path = metadb:gsub("/", "\\")
    if path:match("^\\") or (path:match("^%a:") and not IsLocalAbsolutePath(path)) then
        return true
    elseif not IsLocalAbsolutePath(path) then
        path = _dirCompany .. "\\HostVM\\" .. path
    end
    path = CollapsePath(path)
    if not installx.FilePathExists(path) then
        return true
    end
    local backupPath = path .. ".pre-keelhost.bak"
    if installx.FilePathExists(backupPath) then
        installx.LogPrint("Keep existing metadb backup: " .. backupPath)
        return true
    end
    local ok, copyErr = installx.FilePathCopy(path, backupPath, true)
    if not ok and copyErr ~= 80 and copyErr ~= 183 then
        ErrorHint(_strResource.KEELHOST_CONFIG_FAILED .. backupPath)
        return false
    end
    installx.LogPrint("Backed up legacy metadb: " .. path .. " -> " .. backupPath)
    return true
end

-- True when a migrated config attribute has a relative path rooted inside HostVM\ (not absolute
-- and not starting with ".."), which would change meaning once the config moves to KeelHost\.
-- Strips leading "./" and all trailing "/" or "\" before checking host-owned default directories
-- such as "modules/" so new KeelHost never loads stale modules from ../HostVM/modules/.
local function NeedsHostDirRelativeRewrite(attr, value)
    if type(value) ~= "string" or value == "" then return false end
    local val = value:gsub("\\", "/")
    if val:match("^%a:/") or val:match("^/") or val:match("^%a:") then return false end
    if val == ".." or val:match("^%.%./") then return false end
    local cleaned = val:gsub("^%./+", ""):gsub("/+$", "")
    if attr == "module_dir" and (cleaned == "" or cleaned:lower() == "modules") then return false end
    return true
end

local function RewriteRelativeToLegacyHostDir(value)
    local val = value:gsub("\\", "/")
    local cleaned = val:gsub("^%./+", ""):gsub("/+$", "")
    if cleaned == "" or cleaned == "." then
        return "../HostVM"
    end
    return "../HostVM/" .. cleaned
end

local function EscapeLuaPattern(text)
    return tostring(text):gsub("([%^%$%(%)%%%.%[%]%*%+%-%?])", "%%%1")
end

local function AddMigrationNotice(message)
    for _, existing in ipairs(_migrationNotices) do
        if existing == message then return end
    end
    table.insert(_migrationNotices, message)
end

-- Rewrites active (non-commented) <hostvm_info> relative path attributes from `sourceConfig` and
-- atomically writes the validated XML to `siteConfig` (validating on a staging temp file via
-- XmlLite before atomically replacing `siteConfig`). Returns (ok, didWriteSiteConfig).
local function RewriteMigratedRelativePaths(sourceConfig, siteConfig)
    local rewrites = {}
    for _, attr in ipairs({"projects_dir", "metadb_path", "module_dir"}) do
        local value = installx.HostVMInfoAttribute(sourceConfig, attr)
        if NeedsHostDirRelativeRewrite(attr, value) then
            local newVal = RewriteRelativeToLegacyHostDir(value)
            table.insert(rewrites, {attr = attr, old = value, new = newVal})
            if attr == "module_dir" then
                installx.LogPrint("WARNING: migrated keelhost.xml has custom relative module_dir="
                                  .. value .. " -> " .. newVal .. " (points to legacy HostVM plugins)")
            end
        end
    end
    local logPath = installx.HostVMInfoAttribute(sourceConfig, "log_path", "logcollector_info")
    if NeedsHostDirRelativeRewrite("log_path", logPath)
       and logPath:gsub("\\", "/"):gsub("^%./+", ""):gsub("/+$", ""):lower() ~= "log" then
        installx.LogPrint("Note: migrated keelhost.xml has relative logcollector_info/@log_path=" .. logPath
                          .. " (will now resolve under KeelHost\\)")
    end
    if #rewrites == 0 then
        return true, false
    end
    if not installx.FileReadText or not installx.FileWriteText then
        ErrorHint(string.format(_strResource.RELATIVE_PATH_MIGRATE_FAILED, rewrites[1].attr, rewrites[1].old))
        return false, false
    end
    local content = installx.FileReadText(sourceConfig)
    if type(content) ~= "string" then
        ErrorHint(string.format(_strResource.RELATIVE_PATH_MIGRATE_FAILED, rewrites[1].attr, rewrites[1].old))
        return false, false
    end
    -- Protect XML comments so a commented-out <hostvm_info> is never rewritten.
    local comments = {}
    local masked = content:gsub("<!%-%-.-%-%->", function(c)
        table.insert(comments, c)
        return "\1COMMENT_" .. #comments .. "\2"
    end)
    local updated, tagMatched = masked:gsub("(<hostvm_info%s[^>]*>)", function(tag)
        for _, rw in ipairs(rewrites) do
            local patDouble = "(" .. rw.attr .. '%s*=%s*")' .. EscapeLuaPattern(rw.old) .. '(")'
            local patSingle = "(" .. rw.attr .. "%s*=%s*')" .. EscapeLuaPattern(rw.old) .. "(')"
            local replaced, n = tag:gsub(patDouble, "%1" .. rw.new:gsub("%%", "%%%%") .. "%2", 1)
            if n == 0 then
                replaced = tag:gsub(patSingle, "%1" .. rw.new:gsub("%%", "%%%%") .. "%2", 1)
            end
            tag = replaced
        end
        return tag
    end, 1)
    if tagMatched == 0 then
        ErrorHint(string.format(_strResource.RELATIVE_PATH_MIGRATE_FAILED, rewrites[1].attr, rewrites[1].old))
        return false, false
    end
    updated = updated:gsub("\1COMMENT_(%d+)\2", function(idx) return comments[tonumber(idx)] end)
    local stageConfig = siteConfig .. ".migrating.tmp"
    if not installx.FileWriteText(stageConfig, updated) then
        ErrorHint(string.format(_strResource.RELATIVE_PATH_MIGRATE_FAILED, rewrites[1].attr, rewrites[1].old))
        return false, false
    end
    if installx.HostVMSubvmNames(stageConfig, false) == nil then
        installx.FilePathDelete(stageConfig)
        ErrorHint(string.format(_strResource.RELATIVE_PATH_MIGRATE_FAILED, rewrites[1].attr, rewrites[1].old))
        return false, false
    end
    for _, rw in ipairs(rewrites) do
        local verified = installx.HostVMInfoAttribute(stageConfig, rw.attr)
        if verified ~= rw.new then
            installx.FilePathDelete(stageConfig)
            ErrorHint(string.format(_strResource.RELATIVE_PATH_MIGRATE_FAILED, rw.attr, rw.old))
            return false, false
        end
    end
    if not installx.FileWriteText(siteConfig, updated) then
        installx.FilePathDelete(stageConfig)
        ErrorHint(string.format(_strResource.RELATIVE_PATH_MIGRATE_FAILED, rewrites[1].attr, rewrites[1].old))
        return false, false
    end
    installx.FilePathDelete(stageConfig)
    for _, rw in ipairs(rewrites) do
        installx.LogPrint("Rewrote migrated " .. rw.attr .. ": " .. rw.old .. " -> " .. rw.new)
    end
    return true, true
end

local function IsForbiddenLegacyScriptName(name)
    local low = tostring(name or ""):lower()
    return low:find("hostvm", 1, true) ~= nil or low:find("hostctrl", 1, true) ~= nil
end

-- True when Python source text depends on `pyhostvm` (static imports / code references or
-- dynamic `import_module("pyhostvm...")` / `__import__("pyhostvm...")`).
-- Strips a leading UTF-8 BOM, performs a single-pass lexical scan covering `#` comments, single/
-- double-quoted strings, and triple-quoted strings (with backslash escape handling), detects
-- dynamic imports while scanning string literals, masks all comments and string contents to spaces,
-- and conservatively matches standalone identifier `pyhostvm` in the masked code stream.
function ScriptImportsPyHostVM(body)
    if type(body) ~= "string" then
        return false
    end
    body = body:gsub("^\239\187\191", "")
    if not body:lower():find("pyhostvm", 1, true) then
        return false
    end

    local code = {}
    local i, n = 1, #body
    local mode = "code"
    local delim = nil
    local strBuf = nil

    local function codeEndsWithDynImport()
        local tail = table.concat(code, "", math.max(1, #code - 64), #code)
        return tail:match("import_module%s*%(%s*[rRuUbBfF]?[rRuUbBfF]?$") ~= nil
            or tail:match("__import__%s*%(%s*[rRuUbBfF]?[rRuUbBfF]?$") ~= nil
    end

    while i <= n do
        local ch = body:sub(i, i)
        if mode == "code" then
            if ch == "#" then
                mode = "comment"
                table.insert(code, " ")
                i = i + 1
            elseif ch == "'" or ch == '"' then
                local c3 = body:sub(i, i + 2)
                if c3 == "'''" or c3 == '"""' then
                    delim = c3
                    i = i + 3
                else
                    delim = ch
                    i = i + 1
                end
                mode = "str"
                strBuf = codeEndsWithDynImport() and {} or nil
                table.insert(code, " ")
            else
                table.insert(code, ch)
                i = i + 1
            end
        elseif mode == "comment" then
            if ch == "\n" or ch == "\r" then
                mode = "code"
                table.insert(code, ch)
            else
                table.insert(code, " ")
            end
            i = i + 1
        else
            if ch == "\\" and i < n then
                if strBuf then
                    table.insert(strBuf, ch)
                    table.insert(strBuf, body:sub(i + 1, i + 1))
                end
                i = i + 2
            elseif #delim == 3 and body:sub(i, i + 2) == delim then
                if strBuf then
                    local s = table.concat(strBuf)
                    if s == "pyhostvm" or s:sub(1, 9) == "pyhostvm." then
                        return true
                    end
                end
                mode, delim, strBuf = "code", nil, nil
                i = i + 3
            elseif #delim == 1 and ch == delim then
                if strBuf then
                    local s = table.concat(strBuf)
                    if s == "pyhostvm" or s:sub(1, 9) == "pyhostvm." then
                        return true
                    end
                end
                mode, delim, strBuf = "code", nil, nil
                i = i + 1
            elseif #delim == 1 and (ch == "\n" or ch == "\r") then
                mode, delim, strBuf = "code", nil, nil
                table.insert(code, ch)
                i = i + 1
            else
                if strBuf then table.insert(strBuf, ch) end
                if ch == "\n" or ch == "\r" then table.insert(code, ch) end
                i = i + 1
            end
        end
    end

    local maskedCode = table.concat(code)
    return maskedCode:find("%f[%w_]pyhostvm%f[^%w_]") ~= nil
end

local function RecordPyHostVMReferenceIfAny(dst)
    if not installx.FileReadText then return end
    local body = installx.FileReadText(dst)
    if ScriptImportsPyHostVM(body) then
        local leaf = dst:match("([^\\]+)$") or dst
        local already = false
        for _, item in ipairs(_pyhostvmMigratedScripts) do
            if item:lower() == leaf:lower() then already = true break end
        end
        if not already then
            table.insert(_pyhostvmMigratedScripts, leaf)
        end
        installx.LogPrint("WARNING: migrated script " .. dst
                          .. " still imports 'pyhostvm'; update it to 'pykeelhost' (see UPGRADING.md)")
        local notice = string.format(_strResource.MIGRATION_NOTICE_PYHOSTVM, table.concat(_pyhostvmMigratedScripts, ", "))
        local prefix = _strResource.MIGRATION_NOTICE_PYHOSTVM:match("^(.-)%%s") or ""
        local replaced = false
        for idx, existing in ipairs(_migrationNotices) do
            if prefix ~= "" and existing:sub(1, #prefix) == prefix then
                _migrationNotices[idx] = notice
                replaced = true
                break
            end
        end
        if not replaced then
            AddMigrationNotice(notice)
        end
    end
end

-- Copies sibling *.py / *.ptl helper modules (e.g. py_file_monitor.py, mcp_launcher.py) from a
-- legacy HostVM directory into the matching KeelHost directory without overwriting files shipped
-- by KeelHost.7z or copying forbidden legacy names. HostVM\ was already secured by R1-01.
local function MigrateCompanionScriptsFromDir(srcDir, dstDir)
    if not installx.FilePathExists(srcDir) then
        return true
    end
    local files = installx.FilePathListFiles(srcDir)
    if files == nil then
        return true
    end
    table.sort(files)
    for _, name in ipairs(files) do
        local low = name:lower()
        if (low:match("%.py$") or low:match("%.ptl$")) and not IsForbiddenLegacyScriptName(name) then
            local dst = dstDir .. "\\" .. name
            if not installx.FilePathExists(dst) then
                local src = srcDir .. "\\" .. name
                if not installx.FilePathExists(dstDir) then
                    installx.FilePathMkdir(dstDir)
                end
                local ok, copyErr = installx.FilePathCopy(src, dst, true)
                if not ok and copyErr ~= 80 and copyErr ~= 183 then
                    if installx.FilePathExists(dst) then installx.FilePathDelete(dst) end
                    ErrorHint(_strResource.KEELHOST_CONFIG_FAILED .. dst)
                    return false
                end
                if ok then
                    installx.LogPrint("Migrated legacy companion script: " .. src .. " -> " .. dst)
                    RecordPyHostVMReferenceIfAny(dst)
                end
            end
        end
    end
    return true
end

-- Copies relative vmtype="py" scripts referenced by a migrated XML (main config or fragment) from
-- HostVM\ into KeelHost\ when KeelHost\ does not already ship that script, plus sibling helper
-- modules (*.py / *.ptl) from HostVM\ (since zvm_py puts the host exe directory first on sys.path).
-- Records prominent migration notices if any migrated script still imports pyhostvm or is missing.
function MigratePyScriptsForXml(xmlPath, isFragment)
    local migratedAnyDir = false
    if installx.HostVMPyVmPaths then
        local vmpaths = installx.HostVMPyVmPaths(xmlPath, isFragment == true)
        if vmpaths ~= nil then
            local missingScripts = {}
            for _, raw in ipairs(vmpaths) do
                if type(raw) == "string" and raw ~= "" then
                    local rel = raw:gsub("/", "\\"):gsub("^%.\\", "")
                    local isAbs = IsLocalAbsolutePath(rel) or rel:match("^\\") or rel:match("^%a:")
                    local isParentRel = (rel == ".." or rel:match("^%.%.\\"))
                    if not isAbs and not isParentRel then
                        -- Reject embedded ".." traversal segments.
                        local unsafe = false
                        for seg in rel:gmatch("[^\\]+") do
                            if seg == ".." then unsafe = true break end
                        end
                        if not unsafe then
                            local src = _dirCompany .. "\\HostVM\\" .. rel
                            local dst = _dirCompany .. "\\TaijiHost6\\" .. rel
                            if not installx.FilePathExists(dst) then
                                if installx.FilePathExists(src) then
                                    local parent = dst:match("^(.*)\\[^\\]+$")
                                    if parent and not installx.FilePathExists(parent) then
                                        installx.FilePathMkdir(parent)
                                    end
                                    local ok, copyErr = installx.FilePathCopy(src, dst, true)
                                    if not ok and copyErr ~= 80 and copyErr ~= 183 then
                                        if installx.FilePathExists(dst) then installx.FilePathDelete(dst) end
                                        ErrorHint(_strResource.KEELHOST_CONFIG_FAILED .. dst)
                                        return false
                                    end
                                    installx.LogPrint("Migrated legacy py script: " .. src .. " -> " .. dst)
                                    RecordPyHostVMReferenceIfAny(dst)
                                else
                                    installx.LogPrint("WARNING: migrated XML " .. xmlPath
                                                      .. " references py script not found in HostVM\\ or KeelHost\\: " .. rel)
                                    table.insert(missingScripts, rel)
                                end
                            else
                                RecordPyHostVMReferenceIfAny(dst)
                            end
                            -- Migrate sibling helper modules in the script's own subdirectory (if nested).
                            local relSub = rel:match("^(.*)\\[^\\]+$")
                            if relSub and relSub ~= "" then
                                if not MigrateCompanionScriptsFromDir(_dirCompany .. "\\HostVM\\" .. relSub,
                                                                      _dirCompany .. "\\TaijiHost6\\" .. relSub) then
                                    return false
                                end
                            end
                            migratedAnyDir = true
                        end
                    end
                end
            end
            if #missingScripts > 0 then
                for _, ms in ipairs(missingScripts) do
                    local low = ms:lower()
                    local dup = false
                    for _, existing in ipairs(_missingPyScripts) do
                        if existing:lower() == low then dup = true break end
                    end
                    if not dup then
                        table.insert(_missingPyScripts, ms)
                    end
                end
                AddMigrationNotice(string.format(_strResource.MIGRATION_NOTICE_MISSING_SCRIPT,
                                                 table.concat(missingScripts, ", ")))
            end
        end
    end
    if migratedAnyDir then
        -- zvm_py puts the host executable directory (HostVM\ -> KeelHost\) first on sys.path, so
        -- sibling helper modules (e.g. py_file_monitor.py, mcp_launcher.py) in HostVM\ root must
        -- accompany migrated py entrypoints.
        if not MigrateCompanionScriptsFromDir(_dirCompany .. "\\HostVM", _dirCompany .. "\\TaijiHost6") then
            return false
        end
    end
    return true
end

-- The package ships KeelHost\keelhost.default.xml but never keelhost.xml: once keelhost.xml exists
-- it belongs to the site (ports, thread counts, projects_dir), so an upgrade must keep it.
-- When upgrading a legacy HostVM site, creates .keelhost-migration.pending before touching
-- keelhost.xml, backs up subvm.db, atomically migrates & rewrites HostVM\keelhost.xml (preferred)
-- or HostVM\hostvm.xml into KeelHost\keelhost.xml, and migrates relative py scripts + sibling
-- helper modules. If a prior run crashed mid-migration, .keelhost-migration.pending causes retry
-- to finish rewriting and script migration instead of silently keeping an incomplete config.
-- Any stray KeelHost\hostvm.xml is backed up and moved out of the way so TaijiHost.exe starts.
-- Returns false when a site cannot get a valid KeelHost\keelhost.xml, after showing the error.
function InstallHostConfig()
    local keelhostDir = _dirCompany .. "\\TaijiHost6"
    local fragmentDir = keelhostDir .. "\\keelhost.d"
    local migrationPending = fragmentDir .. "\\.keelhost-migration.pending"
    local defaultConfig = keelhostDir .. "\\keelhost.default.xml"
    local siteConfig = keelhostDir .. "\\keelhost.xml"
    local legacyKeelHostConfig = _dirCompany .. "\\HostVM\\keelhost.xml"
    local legacyHostVMConfig = _dirCompany .. "\\HostVM\\hostvm.xml"
    local strayHostVMConfig = keelhostDir .. "\\hostvm.xml"

    local resumingMigration = installx.FilePathExists(migrationPending)
    local siteExists = installx.FilePathExists(siteConfig)
    local hasLegacyMain = installx.FilePathExists(legacyKeelHostConfig) or installx.FilePathExists(legacyHostVMConfig)

    -- R3-02: On resume with .keelhost-migration.pending, validate that any existing keelhost.xml
    -- is complete and parseable via XmlLite; if truncated or malformed, remove it and re-migrate
    -- cleanly from HostVM\ instead of accepting a broken config.
    if siteExists and resumingMigration then
        if installx.HostVMSubvmNames(siteConfig, false) == nil then
            installx.LogPrint("Resuming migration found unreadable/truncated " .. siteConfig .. "; re-migrating from legacy HostVM")
            if not installx.FilePathDelete(siteConfig) then
                ErrorHint(_strResource.KEELHOST_CONFIG_FAILED .. siteConfig)
                return false
            end
            siteExists = false
        end
    end

    if siteExists and not resumingMigration then
        installx.LogPrint("Keep existing KeelHost config: " .. siteConfig)
    elseif siteExists and resumingMigration then
        -- Resume interrupted legacy migration: ensure relative paths were rewritten (only when
        -- legacy HostVM main config exists) and py scripts + companion helpers were migrated.
        if hasLegacyMain then
            local ok = RewriteMigratedRelativePaths(siteConfig, siteConfig)
            if not ok then
                return false
            end
        end
        if not MigratePyScriptsForXml(siteConfig, false) then
            return false
        end
        if not MigrateCompanionScriptsFromDir(_dirCompany .. "\\HostVM", keelhostDir) then
            return false
        end
    else
        local source, label, fromLegacyHostVM = nil, nil, false
        if installx.FilePathExists(legacyKeelHostConfig) then
            source, label, fromLegacyHostVM = legacyKeelHostConfig, "legacy HostVM\\keelhost.xml", true
        elseif installx.FilePathExists(legacyHostVMConfig) then
            source, label, fromLegacyHostVM = legacyHostVMConfig, "legacy HostVM\\hostvm.xml", true
        elseif installx.FilePathExists(strayHostVMConfig) then
            source, label = strayHostVMConfig, "KeelHost\\hostvm.xml"
        else
            source, label = defaultConfig, defaultConfig
        end
        if fromLegacyHostVM then
            if not installx.FilePathExists(fragmentDir) then
                installx.FilePathMkdir(fragmentDir)
            end
            if not resumingMigration and not installx.FilePathCreateDirectory(migrationPending) then
                ErrorHint(_strResource.KEELHOST_CONFIG_FAILED .. migrationPending)
                return false
            end
            if not BackupLegacyMetadb(source) then
                return false
            end
            local ok, wrote = RewriteMigratedRelativePaths(source, siteConfig)
            if not ok then
                return false
            end
            if not wrote then
                -- R3-02: Even when no relative-path rewrite is needed, validate the legacy XML via
                -- XmlLite and write siteConfig atomically via FileWriteText (never non-atomic copy).
                if installx.HostVMSubvmNames(source, false) == nil then
                    ErrorHint(_strResource.KEELHOST_CONFIG_FAILED .. source)
                    return false
                end
                local rawContent = installx.FileReadText and installx.FileReadText(source) or nil
                if type(rawContent) == "string" and installx.FileWriteText then
                    if not installx.FileWriteText(siteConfig, rawContent) then
                        ErrorHint(_strResource.KEELHOST_CONFIG_FAILED .. siteConfig)
                        return false
                    end
                    if installx.HostVMSubvmNames(siteConfig, false) == nil then
                        installx.FilePathDelete(siteConfig)
                        ErrorHint(_strResource.KEELHOST_CONFIG_FAILED .. siteConfig)
                        return false
                    end
                else
                    if not installx.FilePathCopy(source, siteConfig, true) then
                        ErrorHint(_strResource.KEELHOST_CONFIG_FAILED .. siteConfig)
                        return false
                    end
                end
            end
            installx.LogPrint("Created KeelHost config " .. siteConfig .. " from " .. label)
            if not MigratePyScriptsForXml(siteConfig, false) then
                return false
            end
            if not MigrateCompanionScriptsFromDir(_dirCompany .. "\\HostVM", keelhostDir) then
                return false
            end
        else
            -- CopyFile bFailIfExists also protects a config created after the existence check.
            if not installx.FilePathCopy(source, siteConfig, true) then
                ErrorHint(_strResource.KEELHOST_CONFIG_FAILED .. siteConfig)
                return false
            end
            installx.LogPrint("Created KeelHost config " .. siteConfig .. " from " .. label)
        end
    end

    -- TaijiHost.exe refuses to start if hostvm.xml exists in its directory.
    if installx.FilePathExists(strayHostVMConfig) then
        if not MoveToLegacyBackup(strayHostVMConfig, keelhostDir, "hostvm.xml") then
            ErrorHint(_strResource.KEELHOST_STALE_FAILED .. strayHostVMConfig)
            return false
        end
    end
    return true
end

-- Encodes a Unicode code point as UTF-8 bytes without requiring Lua 5.3's utf8 library.
local function EncodeUtf8Codepoint(cp)
    if type(cp) ~= "number" or cp < 1 or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then
        return nil
    end
    if cp < 0x80 then
        return string.char(cp)
    elseif cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 0x40),
                           0x80 + (cp % 0x40))
    elseif cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 0x1000),
                           0x80 + (math.floor(cp / 0x40) % 0x40),
                           0x80 + (cp % 0x40))
    else
        return string.char(0xF0 + math.floor(cp / 0x40000),
                           0x80 + (math.floor(cp / 0x1000) % 0x40),
                           0x80 + (math.floor(cp / 0x40) % 0x40),
                           0x80 + (cp % 0x40))
    end
end

-- The XML 1.0 Char production: what may appear in a document, literally or as &#...;.
local function IsXmlChar(cp)
    return cp == 0x9 or cp == 0xA or cp == 0xD or (cp >= 0x20 and cp <= 0xD7FF)
        or (cp >= 0xE000 and cp <= 0xFFFD) or (cp >= 0x10000 and cp <= 0x10FFFF)
end

-- KeelHost reads module.xml with Expat and fragments with zxml (also Expat), both as UTF-8: a byte
-- sequence that is not UTF-8, or a character XML does not allow, makes the document unreadable.
local function ValidateXmlCharacters(text)
    if not text:find("[\0-\8\11\12\14-\31\128-\255]") then
        return true
    end
    local i, n = 1, #text
    while i <= n do
        local b = text:byte(i)
        local cp, len
        if b < 0x80 then
            cp, len = b, 1
        elseif b >= 0xC2 and b <= 0xDF then
            cp, len = b - 0xC0, 2
        elseif b >= 0xE0 and b <= 0xEF then
            cp, len = b - 0xE0, 3
        elseif b >= 0xF0 and b <= 0xF4 then
            cp, len = b - 0xF0, 4
        else
            return false, "invalid UTF-8 at byte " .. i
        end
        if i + len - 1 > n then
            return false, "truncated UTF-8 at byte " .. i
        end
        for k = 1, len - 1 do
            local c = text:byte(i + k)
            if c < 0x80 or c > 0xBF then
                return false, "invalid UTF-8 at byte " .. i
            end
            cp = cp * 0x40 + (c - 0x80)
        end
        if (len == 3 and cp < 0x800) or (len == 4 and (cp < 0x10000 or cp > 0x10FFFF))
           or (cp >= 0xD800 and cp <= 0xDFFF) then
            return false, "invalid UTF-8 at byte " .. i
        end
        if not IsXmlChar(cp) then
            return false, string.format("character U+%04X at byte %d is not allowed in XML", cp, i)
        end
        i = i + len
    end
    return true
end

local XML_NAMED_ENTITIES = {
    amp = "&",
    lt = "<",
    gt = ">",
    quot = '"',
    apos = "'",
}

-- Marks a parse result the installer cannot settle while KeelHost (Expat) could: a DTD, or an
-- entity only a DTD could declare. Callers treat it as any parse failure: the scan is incomplete,
-- the fragment is left as it is.
local XML_INDETERMINATE = "indeterminate: "

-- Decodes the references in `raw`, an attribute value (`isAttribute`) or character data, in one pass
-- (so "&amp;gt;" gives "&gt;"), as Expat does: the five predefined entities, &#N; and &#xH; for an
-- XML character. In an attribute value a literal tab, CR, LF or CR LF first becomes one space
-- (attribute-value normalization, XML 1.0 3.3.3). Returns the text, or nil and why: a reference to
-- any other entity (one a DTD would have to declare) is indeterminate, anything else malformed.
local function DecodeXmlReferences(raw, isAttribute)
    if isAttribute and raw:find("[\t\r\n]") then
        raw = raw:gsub("\r\n", " "):gsub("[\t\r\n]", " ")
    end
    if not raw:find("&", 1, true) then
        return raw
    end
    local out, pos = {}, 1
    while true do
        local amp = raw:find("&", pos, true)
        if not amp then
            table.insert(out, raw:sub(pos))
            break
        end
        table.insert(out, raw:sub(pos, amp - 1))
        local semi = raw:find(";", amp + 1, true)
        if not semi then
            return nil, "'&' without a reference"
        end
        local ref = raw:sub(amp + 1, semi - 1)
        local named = XML_NAMED_ENTITIES[ref]
        if named then
            table.insert(out, named)
        else
            local hex = ref:match("^#x(%x+)$")
            local dec = ref:match("^#(%d+)$")
            local digits = hex or dec
            if digits then
                digits = digits:gsub("^0+", "")
                local cp = (#digits <= 7) and tonumber(digits ~= "" and digits or "0", hex and 16 or 10) or nil
                if cp == nil or not IsXmlChar(cp) then
                    return nil, "character reference &" .. ref .. "; is not an XML character"
                end
                table.insert(out, EncodeUtf8Codepoint(cp))
            elseif ref:match("^[A-Za-z_:][A-Za-z0-9_:%.%-]*$") then
                return nil, XML_INDETERMINATE .. "reference to entity &" .. ref
                            .. "; that only a DTD could declare"
            else
                return nil, "malformed reference &" .. ref .. ";"
            end
        end
        pos = semi + 1
    end
    return table.concat(out)
end

-- Names are read as ASCII XML names: a non-ASCII element or attribute name makes the document
-- unreadable here (indeterminate) rather than risk accepting one Expat refuses.
local function IsXmlNameStartByte(b)
    return (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or b == 95 or b == 58
end

local function IsXmlNameCharByte(b)
    return IsXmlNameStartByte(b) or (b >= 48 and b <= 57) or b == 45 or b == 46
end

local function IsXmlSpaceByte(b)
    return b == 32 or b == 9 or b == 10 or b == 13
end

-- What follows "<?xml" up to "?>" of the XML declaration, read strictly as XML 1.0 XMLDecl:
--   S 'version' Eq ('"' '1.' [0-9]+ '"' | "'" ... "'")
--   (S 'encoding' Eq quoted EncName ([A-Za-z] [A-Za-z0-9._-]*))?
--   (S 'standalone' Eq quoted ('yes' | 'no'))?  S?
-- in this order, Eq being S? '=' S?, with matching quotes, a blank before each pseudo-attribute and
-- nothing else. KeelHost's Expat refuses "<?xml?>" and other malformed declarations before it reads
-- anything of the document. Returns true; nil and why when it is not such a declaration; nil and
-- an "indeterminate: " reason for an encoding other than UTF-8 or US-ASCII (KeelHost reads the
-- file as UTF-8 whatever it declares; what the author meant is not evaluated here).
local function ParseXmlDeclaration(decl)
    local pos, len = 1, #decl
    local function skipSpaces()
        local start = pos
        while pos <= len and IsXmlSpaceByte(decl:byte(pos)) do
            pos = pos + 1
        end
        return pos > start
    end
    -- `name` Eq and a quoted value at pos: the value, or nil.
    local function pseudoAttribute(name)
        if decl:sub(pos, pos + #name - 1) ~= name then
            return nil
        end
        pos = pos + #name
        skipSpaces()
        if decl:sub(pos, pos) ~= "=" then
            return nil
        end
        pos = pos + 1
        skipSpaces()
        local quote = decl:sub(pos, pos)
        if quote ~= '"' and quote ~= "'" then
            return nil
        end
        local close = decl:find(quote, pos + 1, true)
        if not close then
            return nil
        end
        local value = decl:sub(pos + 1, close - 1)
        pos = close + 1
        return value
    end
    if not skipSpaces() then
        return nil, "XML declaration without version"
    end
    local version = pseudoAttribute("version")
    if version == nil then
        return nil, "XML declaration does not start with version=\"1.x\""
    end
    if not version:match("^1%.[0-9]+$") then
        return nil, "XML declaration version \"" .. version .. "\" is not 1.x"
    end
    local spaced = skipSpaces()
    local encoding
    if spaced and decl:sub(pos, pos + 7) == "encoding" then
        encoding = pseudoAttribute("encoding")
        if encoding == nil or not encoding:match("^[A-Za-z][A-Za-z0-9._%-]*$") then
            return nil, "XML declaration encoding \"" .. tostring(encoding) .. "\" is not an encoding name"
        end
        spaced = skipSpaces()
    end
    if spaced and decl:sub(pos, pos + 9) == "standalone" then
        local standalone = pseudoAttribute("standalone")
        if standalone ~= "yes" and standalone ~= "no" then
            return nil, "XML declaration standalone \"" .. tostring(standalone) .. "\" is not yes or no"
        end
        skipSpaces()
    end
    if pos <= len then
        return nil, "unexpected \"" .. decl:sub(pos, pos + 19) .. "\" in the XML declaration"
    end
    if encoding and encoding:lower() ~= "utf-8" and encoding:lower() ~= "us-ascii" then
        return nil, XML_INDETERMINATE .. "encoding \"" .. encoding .. "\" is not evaluated (only UTF-8 and US-ASCII are)"
    end
    return true
end

-- Character-by-character XML element scanner, as strict as the Expat KeelHost reads these files
-- with wherever that changes what an element says: UTF-8 and XML characters only, an optional
-- leading UTF-8 BOM and XML declaration (ParseXmlDeclaration; at the very start, nowhere else),
-- comments (no "--" inside), processing instructions, CDATA
-- and character data only inside the root element, references checked as Expat checks them,
-- single- and double-quoted attribute values (a '>' in one does not end the tag) with entities
-- decoded and whitespace normalized, matching close tags, one root element. A <!DOCTYPE> is not
-- evaluated: its internal subset may declare entities (&kind;) that Expat expands, so the result is
-- indeterminate.
-- Returns (elements, nil) where each entry is {tag = name, depth = 0-based, attrs = {k = v}},
-- or (nil, errorReason) on malformed XML, errorReason starting with "indeterminate: " for what
-- this parser does not evaluate.
function ParseXmlElements(xml)
    if type(xml) ~= "string" then
        return nil, "xml input is not a string"
    end
    local text = xml:gsub("^\239\187\191", "")
    local charsOk, charsErr = ValidateXmlCharacters(text)
    if not charsOk then
        return nil, charsErr
    end
    local n = #text
    local i = 1
    local stack = {}
    local elements = {}
    local sawRoot = false

    local function skipSpaces()
        local skipped = false
        while i <= n and IsXmlSpaceByte(text:byte(i)) do
            skipped = true
            i = i + 1
        end
        return skipped
    end

    local function readName()
        if i > n or not IsXmlNameStartByte(text:byte(i)) then
            return nil
        end
        local startPos = i
        i = i + 1
        while i <= n and IsXmlNameCharByte(text:byte(i)) do
            i = i + 1
        end
        return text:sub(startPos, i - 1)
    end

    local function checkCharacterData(segment)
        if segment == "" then
            return true
        end
        if #stack == 0 then
            if segment:find("[^ \t\r\n]") then
                return false, "text outside the root element"
            end
            return true
        end
        if segment:find("]]>", 1, true) then
            return false, "']]>' in character data"
        end
        local decoded, refErr = DecodeXmlReferences(segment, false)
        if decoded == nil then
            return false, refErr
        end
        return true
    end

    while i <= n do
        local lt = text:find("<", i, true)
        local dataOk, dataErr = checkCharacterData(text:sub(i, (lt or (n + 1)) - 1))
        if not dataOk then
            return nil, dataErr
        end
        if not lt then
            break
        end
        i = lt
        if text:sub(i, i + 3) == "<!--" then
            local dashes = text:find("--", i + 4, true)
            if not dashes then
                return nil, "unterminated XML comment"
            end
            if text:sub(dashes + 2, dashes + 2) ~= ">" then
                return nil, "'--' inside an XML comment"
            end
            i = dashes + 3
        elseif text:sub(i, i + 8) == "<![CDATA[" then
            if #stack == 0 then
                return nil, "CDATA section outside the root element"
            end
            local closePos = text:find("]]>", i + 9, true)
            if not closePos then
                return nil, "unterminated CDATA section"
            end
            i = closePos + 3
        elseif text:sub(i, i + 1) == "<?" then
            local closePos = text:find("?>", i + 2, true)
            if not closePos then
                return nil, "unterminated processing instruction"
            end
            local target = text:sub(i + 2, closePos - 1):match("^([A-Za-z_:][A-Za-z0-9_:%.%-]*)")
            if not target then
                return nil, "invalid processing instruction target"
            end
            if target:lower() == "xml" and (target ~= "xml" or i ~= 1) then
                return nil, "XML declaration not at the start of the document"
            end
            local afterTarget = i + 2 + #target
            if afterTarget < closePos and not IsXmlSpaceByte(text:byte(afterTarget)) then
                return nil, "processing instruction target " .. target .. " not followed by a blank"
            end
            if target == "xml" then
                local declOk, declErr = ParseXmlDeclaration(text:sub(afterTarget, closePos - 1))
                if not declOk then
                    return nil, declErr
                end
            end
            i = closePos + 2
        elseif text:sub(i, i + 8) == "<!DOCTYPE" then
            return nil, XML_INDETERMINATE .. "<!DOCTYPE> is not evaluated (its internal subset may declare"
                        .. " entities that KeelHost's Expat expands)"
        elseif text:sub(i, i + 1) == "<!" then
            return nil, "unexpected markup declaration " .. text:sub(i, i + 9)
        elseif text:sub(i, i + 1) == "</" then
            i = i + 2
            local closeTag = readName()
            if not closeTag then
                return nil, "invalid closing tag name"
            end
            skipSpaces()
            if i > n or text:sub(i, i) ~= ">" then
                return nil, "unterminated closing tag </" .. closeTag .. ">"
            end
            i = i + 1
            local openTag = table.remove(stack)
            if openTag ~= closeTag then
                return nil, "mismatched closing tag </" .. closeTag .. "> (expected </" .. tostring(openTag) .. ">)"
            end
        else
            i = i + 1
            local tagName = readName()
            if not tagName then
                return nil, "invalid opening tag name"
            end
            local attrs = {}
            local selfClosing = false
            local closed = false
            while i <= n do
                local hadSpace = skipSpaces()
                if i > n then
                    break
                end
                local ch = text:sub(i, i)
                if ch == ">" then
                    i = i + 1
                    closed = true
                    break
                elseif ch == "/" and text:sub(i, i + 1) == "/>" then
                    i = i + 2
                    selfClosing = true
                    closed = true
                    break
                end
                if not hadSpace then
                    return nil, "missing whitespace before attribute in <" .. tagName .. ">"
                end
                local attrName = readName()
                if not attrName then
                    return nil, "invalid attribute name in <" .. tagName .. ">"
                end
                skipSpaces()
                if i > n or text:sub(i, i) ~= "=" then
                    return nil, "expected '=' after attribute " .. attrName .. " in <" .. tagName .. ">"
                end
                i = i + 1
                skipSpaces()
                if i > n then
                    return nil, "unterminated attribute value for " .. attrName .. " in <" .. tagName .. ">"
                end
                local quote = text:sub(i, i)
                if quote ~= '"' and quote ~= "'" then
                    return nil, "unquoted attribute value for " .. attrName .. " in <" .. tagName .. ">"
                end
                i = i + 1
                local valStart = i
                local foundQuote = false
                while i <= n do
                    local vc = text:sub(i, i)
                    if vc == quote then
                        foundQuote = true
                        break
                    elseif vc == "<" then
                        return nil, "illegal '<' inside attribute " .. attrName .. " in <" .. tagName .. ">"
                    end
                    i = i + 1
                end
                if not foundQuote then
                    return nil, "unterminated quoted attribute " .. attrName .. " in <" .. tagName .. ">"
                end
                if attrs[attrName] ~= nil then
                    return nil, "duplicate attribute " .. attrName .. " in <" .. tagName .. ">"
                end
                local value, refErr = DecodeXmlReferences(text:sub(valStart, i - 1), true)
                if value == nil then
                    return nil, tostring(refErr) .. " in attribute " .. attrName .. " of <" .. tagName .. ">"
                end
                attrs[attrName] = value
                i = i + 1
            end
            if not closed then
                return nil, "unterminated start tag <" .. tagName .. ">"
            end
            local depth = #stack
            if depth == 0 then
                if sawRoot then
                    return nil, "multiple root elements"
                end
                sawRoot = true
            end
            table.insert(elements, {tag = tagName, depth = depth, attrs = attrs})
            if not selfClosing then
                table.insert(stack, tagName)
            end
        end
    end

    if #stack > 0 then
        return nil, "unclosed element <" .. stack[#stack] .. ">"
    end
    if not sawRoot then
        return nil, "missing root element"
    end
    return elements, nil
end

-- "2.26.45.0" as hostvm/module_registry.cpp parseHostVersion() reads it (the form HOSTVM_VERSION and
-- `TaijiHost.exe version` use): exactly four '.'-separated fields of one to three digits, each at
-- most 255, packed a byte each (3.26.12.2 is 0x031A0C02). As std::getline splits, a single trailing
-- '.' ends the last field instead of starting an empty one. Returns the packed number, or nil.
function ParseHostVersion(text)
    if type(text) ~= "string" or text == "" then
        return nil
    end
    local fields = {}
    local pos, n = 1, #text
    while pos <= n do
        local dot = text:find(".", pos, true)
        table.insert(fields, text:sub(pos, (dot or (n + 1)) - 1))
        if not dot then break end
        pos = dot + 1
    end
    if #fields ~= 4 then
        return nil
    end
    local value = 0
    for _, field in ipairs(fields) do
        if field == "" or #field > 3 or field:find("[^0-9]") then
            return nil
        end
        local number = tonumber(field)
        if number > 255 then
            return nil
        end
        value = value * 256 + number
    end
    return value
end

local function FormatHostVersion(value)
    return string.format("%d.%d.%d.%d", (value >> 24) & 0xFF, (value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF)
end

-- isReservedWindowsDeviceName() of hostvm/worker_launcher.cpp.
local function IsReservedWindowsDeviceName(name)
    local base = name:match("^([^%.]*)") or name
    base = base:gsub(" +$", "")
    local lower = base:lower()
    if #base == 3 and (lower == "con" or lower == "prn" or lower == "aux" or lower == "nul") then
        return true
    end
    if #base >= 4 then
        local prefix = lower:sub(1, 3)
        if prefix == "com" or prefix == "lpt" then
            local suffix = base:sub(4)
            if suffix:match("^[1-9]$") or suffix == "\194\185" or suffix == "\194\178" or suffix == "\194\179" then
                return true
            end
        end
    end
    return false
end

-- validateWorkerLauncherRelativePath() of hostvm/worker_launcher.cpp: a relative .exe path within
-- the module, every component a valid Windows file name. (The document is UTF-8 without NUL
-- already: ParseXmlElements checked it.)
local function IsValidWorkerLauncherPath(relPath)
    if relPath == "" or relPath:find("^[/\\]") or relPath:find("[/\\]$") or relPath:find(":", 1, true) then
        return false
    end
    local segments = {}
    for segment in (relPath .. "/"):gmatch("([^/\\]*)[/\\]") do
        if segment == "" or segment == "." or segment == ".." or segment:find("[ %.]$")
           or segment:find("[\0-\31<>:\"|%?%*]") or IsReservedWindowsDeviceName(segment) then
            return false
        end
        table.insert(segments, segment)
    end
    local file = segments[#segments]
    local dot = file and file:match("^.*()%.")
    return dot ~= nil and dot > 1 and file:sub(dot):lower() == ".exe"
end

-- Parses a KeelHost module.xml as hostvm/module_registry.cpp parseModuleManifestDetailed() does,
-- with every check that makes KeelHost leave a module out: root <module> with a name, a min_host
-- that is a version (packed; 0 when absent or empty), a <library windows="..."> that is a plain
-- file name (the last one wins), at most one <worker_launcher windows="..."> naming a relative .exe
-- path, and the direct-child <vmtype name="..."/> declarations.
-- Returns ({name, version, minHost, vmtypes = {...}, library, workerLauncher}, nil) or (nil, reason).
function ParseModuleManifest(xml)
    local elements, err = ParseXmlElements(xml)
    if not elements then
        return nil, err
    end
    local root = elements[1]
    if not root or root.tag ~= "module" then
        return nil, "the root element is <" .. tostring(root and root.tag) .. ">, not <module>"
    end
    local modName = root.attrs.name
    if type(modName) ~= "string" or modName == "" then
        return nil, "<module> has no name"
    end
    local minHost = 0
    local minHostText = root.attrs.min_host
    if minHostText ~= nil and minHostText ~= "" then
        minHost = ParseHostVersion(minHostText)
        if minHost == nil then
            return nil, "min_host \"" .. minHostText .. "\" is not a version like 2.26.45.0"
        end
    end
    local library, launcher, launcherSeen = nil, nil, false
    local vmtypes, seen = {}, {}
    for idx = 2, #elements do
        local el = elements[idx]
        if el.depth == 1 then
            if el.tag == "library" then
                if el.attrs.windows ~= nil then
                    library = el.attrs.windows
                end
            elseif el.tag == "worker_launcher" then
                if launcherSeen then
                    return nil, "duplicate <worker_launcher> element"
                end
                launcherSeen = true
                if el.attrs.windows == nil or el.attrs.windows == "" then
                    return nil, "<worker_launcher> requires a non-empty windows attribute"
                end
                launcher = el.attrs.windows
            elseif el.tag == "vmtype" then
                local vt = el.attrs.name
                if type(vt) == "string" and vt ~= "" and not seen[vt] then
                    seen[vt] = true
                    table.insert(vmtypes, vt)
                end
            end
        end
    end
    if library == nil or library == "" then
        return nil, "no <library windows=...> for this platform"
    end
    if library == "." or library == ".." or library:find("[/\\]") then
        return nil, "the library \"" .. library .. "\" is not a plain file name"
    end
    if launcher ~= nil and not IsValidWorkerLauncherPath(launcher) then
        return nil, "the worker launcher must be a relative .exe path within the module"
    end
    return {name = modName, version = root.attrs.version, minHost = minHost, vmtypes = vmtypes,
            library = library, workerLauncher = launcher}, nil
end

-- Extracts all active <vmtype name="..." /> names from a KeelHost module.xml manifest.
function ExtractModuleManifestVmTypes(xml)
    local elements = ParseXmlElements(xml)
    if not elements or not elements[1] or elements[1].tag ~= "module" then
        return {}
    end
    local out, seen = {}, {}
    for idx = 2, #elements do
        local el = elements[idx]
        if el.depth == 1 and el.tag == "vmtype" then
            local name = el.attrs.name
            if type(name) == "string" and name ~= "" and not seen[name] then
                seen[name] = true
                table.insert(out, name)
            end
        end
    end
    return out
end

-- Extracts all active direct-child <subvm_info ... vmtype="..." ...> values from a fragment XML
-- (or main config XML). Returns (vmtypesList, nil) on valid XML, or (nil, errorReason) on malformed
-- or indeterminate XML (see ParseXmlElements).
function ExtractFragmentVmTypes(xml)
    local elements, err = ParseXmlElements(xml)
    if not elements then
        return nil, err
    end
    local root = elements[1]
    if not root or (root.tag ~= "hostvm_fragment" and root.tag ~= "hostvm_server" and root.tag ~= "hostvm") then
        return nil, "unexpected root element <" .. tostring(root and root.tag) .. ">"
    end
    local out, seen = {}, {}
    for idx = 2, #elements do
        local el = elements[idx]
        if el.depth == 1 and el.tag == "subvm_info" then
            local vt = el.attrs.vmtype
            if type(vt) == "string" and vt ~= "" and not seen[vt] then
                seen[vt] = true
                table.insert(out, vt)
            end
        end
    end
    return out, nil
end

-- A module path as KeelHost resolves it: absolute, or relative to TaijiHost.exe's directory (the
-- daemon's working directory). nil for what this installer cannot resolve the same way (a path
-- relative to a drive's current directory or to the root of the current drive, a share).
local function ResolveUnderHostDir(hostDir, rawPath)
    if type(rawPath) ~= "string" or rawPath == "" then return nil end
    local p = rawPath:gsub("/", "\\")
    if p:match("^\\") or (p:match("^%a:") and not IsLocalAbsolutePath(p)) then
        return nil
    elseif not IsLocalAbsolutePath(p) then
        p = hostDir .. "\\" .. p
    end
    return CollapsePath(p)
end

-- Tokenizes a Windows command line (following CommandLineToArgvW quote and backslash rules).
-- Returns (argv, nil, raw) or (nil, errorReason) on an unterminated quote; raw[k] is the text
-- argv[k] was read from, quotes and backslashes as written.
local function SplitWindowsCommandLine(cmdLine)
    if type(cmdLine) ~= "string" then
        return nil, "command line is not a string"
    end
    local args, raw = {}, {}
    local i, n = 1, #cmdLine
    while i <= n do
        while i <= n and (cmdLine:sub(i, i) == " " or cmdLine:sub(i, i) == "\t") do
            i = i + 1
        end
        if i > n then break end
        local tokenStart = i
        local buf = {}
        local inQuote = false
        while i <= n do
            local ch = cmdLine:sub(i, i)
            if not inQuote and (ch == " " or ch == "\t") then
                break
            elseif ch == "\\" then
                local bsCount = 0
                while i <= n and cmdLine:sub(i, i) == "\\" do
                    bsCount = bsCount + 1
                    i = i + 1
                end
                if i <= n and cmdLine:sub(i, i) == '"' then
                    if bsCount >= 2 then
                        table.insert(buf, string.rep("\\", math.floor(bsCount / 2)))
                    end
                    if bsCount % 2 == 1 then
                        table.insert(buf, '"')
                    else
                        inQuote = not inQuote
                    end
                    i = i + 1
                else
                    table.insert(buf, string.rep("\\", bsCount))
                end
            elseif ch == '"' then
                if inQuote and i < n and cmdLine:sub(i + 1, i + 1) == '"' then
                    table.insert(buf, '"')
                    i = i + 2
                else
                    inQuote = not inQuote
                    i = i + 1
                end
            else
                table.insert(buf, ch)
                i = i + 1
            end
        end
        if inQuote then
            return nil, "unterminated quote in command line"
        end
        table.insert(args, table.concat(buf))
        table.insert(raw, cmdLine:sub(tokenStart, i - 1))
    end
    return args, nil, raw
end

-- Quotes one argument so that SplitWindowsCommandLine (CommandLineToArgvW, the CRT) gives it back
-- unchanged: a path with blanks, a trailing backslash ("D:\Mods\" becomes "D:\Mods\\") or a quote.
function QuoteWindowsArgument(arg)
    arg = tostring(arg)
    if arg ~= "" and not arg:find('[ \t"]') then
        return arg
    end
    local out, backslashes = {'"'}, 0
    for ch in arg:gmatch(".") do
        if ch == "\\" then
            backslashes = backslashes + 1
        elseif ch == '"' then
            table.insert(out, string.rep("\\", backslashes * 2 + 1) .. '"')
            backslashes = 0
        else
            if backslashes > 0 then
                table.insert(out, string.rep("\\", backslashes))
                backslashes = 0
            end
            table.insert(out, ch)
        end
    end
    table.insert(out, string.rep("\\", backslashes * 2) .. '"')
    return table.concat(out)
end

-- The `--module-dir <dir>` / `--module-dir=<dir>` values of a service ImagePath, in command-line
-- order (KeelHost hostvm/hostvm_service.cpp takeModuleDirArguments() puts each in front of the
-- ones before it, so the last one is searched first). Empty values, which add no directory, are
-- left out. Returns (dirs, nil, fragments) or (nil, errorReason); fragments[k] is dirs[k] as the
-- ImagePath writes it ("--module-dir " and the value's text, or the whole --module-dir=... text),
-- quotes, backslashes and %VAR% untouched.
function ExtractServiceModuleArgs(imagePath)
    if type(imagePath) ~= "string" or imagePath:match("^%s*$") then
        return nil, "empty service ImagePath"
    end
    local trimmed = imagePath:match("^%s*(.-)%s*$")
    local argTokens, err, rawTokens
    local startIndex = 2
    if trimmed:sub(1, 1) == '"' then
        argTokens, err, rawTokens = SplitWindowsCommandLine(trimmed)
        if not argTokens then return nil, err end
    else
        local exe, rest = trimmed:match("^(.-%.[eE][xX][eE])(%s+.*)$")
        if exe and rest then
            argTokens, err, rawTokens = SplitWindowsCommandLine(rest)
            if not argTokens then return nil, err end
            startIndex = 1
        else
            argTokens, err, rawTokens = SplitWindowsCommandLine(trimmed)
            if not argTokens then return nil, err end
        end
    end

    local dirs, fragments = {}, {}
    local idx = startIndex
    while idx <= #argTokens do
        local tok = argTokens[idx]
        if tok == "--module-dir" then
            if idx + 1 > #argTokens then
                return nil, "dangling --module-dir without value in service ImagePath"
            end
            if argTokens[idx + 1] ~= "" then
                table.insert(dirs, argTokens[idx + 1])
                table.insert(fragments, "--module-dir " .. rawTokens[idx + 1])
            end
            idx = idx + 2
        elseif tok:sub(1, 13) == "--module-dir=" then
            if tok:sub(14) ~= "" then
                table.insert(dirs, tok:sub(14))
                table.insert(fragments, rawTokens[idx])
            end
            idx = idx + 1
        else
            idx = idx + 1
        end
    end
    return dirs, nil, fragments
end

-- The command line of the host service: TaijiHost.exe, the --module-dir arguments in their order
-- and `daemon <name>` (UPGRADING.md C.3). With `fragments` (from ExtractServiceModuleArgs) the
-- arguments are written exactly as the old command line wrote them, so that the service control
-- manager, which expands %VAR% in the ImagePath when it starts the service, gets the same text to
-- expand as before; otherwise each of `moduleArgs` is quoted as needed.
function HostServiceCommandLine(exe, svcName, moduleArgs, fragments)
    local parts = {'"' .. exe .. '"'}
    if fragments then
        for _, fragment in ipairs(fragments) do
            table.insert(parts, fragment)
        end
    else
        for _, dir in ipairs(moduleArgs or {}) do
            table.insert(parts, "--module-dir")
            table.insert(parts, QuoteWindowsArgument(dir))
        end
    end
    table.insert(parts, "daemon")
    table.insert(parts, svcName)
    return table.concat(parts, " ")
end

-- Checks a host service command line before anything is written: true, or false and why it
-- cannot be written as it is meant. It must be text the service control manager stores as it is
-- (valid UTF-8, no control character), start with `exe` (no %, which the service control manager
-- would expand), hold nothing but --module-dir arguments that read back as exactly `moduleArgs`,
-- and end with `daemon <svcName>`.
function CheckHostBinPath(binPath, exe, svcName, moduleArgs)
    if type(binPath) ~= "string" or binPath == "" then
        return false, "empty command line"
    end
    if binPath:find("[\0-\31\127]") then
        return false, "control character in " .. binPath
    end
    if utf8 and utf8.len and not utf8.len(binPath) then
        return false, "invalid UTF-8 in " .. binPath
    end
    if exe:find("%", 1, true) then
        return false, "the service control manager would expand % in " .. exe
    end
    local tokens, err = SplitWindowsCommandLine(binPath)
    if not tokens then
        return false, tostring(err) .. " in " .. binPath
    end
    if #tokens < 3 or tokens[1] ~= exe or tokens[#tokens - 1] ~= "daemon" or tokens[#tokens] ~= svcName then
        return false, binPath .. " is not \"" .. exe .. "\" ... daemon " .. svcName
    end
    local dirs, i = {}, 2
    while i <= #tokens - 2 do
        local tok = tokens[i]
        if tok == "--module-dir" and i + 1 <= #tokens - 2 and tokens[i + 1] ~= "" then
            table.insert(dirs, tokens[i + 1])
            i = i + 2
        elseif tok:sub(1, 13) == "--module-dir=" and #tok > 13 then
            table.insert(dirs, tok:sub(14))
            i = i + 1
        else
            return false, "unexpected argument \"" .. tok .. "\" in " .. binPath
        end
    end
    local same = #dirs == #(moduleArgs or {})
    for k = 1, same and #dirs or 0 do
        same = dirs[k] == moduleArgs[k]
        if not same then break end
    end
    if not same then
        return false, binPath .. " does not read back as --module-dir " .. table.concat(moduleArgs or {}, ", ")
    end
    return true
end

local MODULE_PATH_VAR = "KEELHOST_MODULE_PATH"
local SYSTEM_ENVIRONMENT_KEY = "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment"

-- installx.RegQueryValue under HKLM: "ok", value, kind; "missing", nil, "key"|"value" when it is not
-- there; "error", nil, description when it cannot be read (it may be there).
local function ReadMachineRegistry(path, name)
    local value, kind, stage = installx.RegQueryValue(HRootKey.HKEY_LOCAL_MACHINE, path, name)
    if value ~= nil then
        return "ok", value, kind
    end
    if kind == 2 then
        return "missing", nil, stage
    end
    return "error", nil, "error " .. tostring(kind) .. " reading the " .. tostring(stage)
end

-- What the host service is started with, as the service control manager starts it: the
-- --module-dir arguments of its ImagePath, and KEELHOST_MODULE_PATH from its own Environment
-- (REG_MULTI_SZ under its key, which wins) or else from the system environment. The installer's
-- own environment is not the service's: it is compared separately (CollectInstalledHostVmTypes).
-- A value this installer cannot settle (unreadable, %VAR% the service control manager would
-- expand in its own environment, an unexpected type, set twice) is recorded as an error, and kept
-- in scope.errors.
-- How each value was read is kept as well (scope.imageState, serviceEnvState, systemEnvState):
-- "unregistered", "absent", "present <type> <value>" (the ImagePath: "present <type>", its text
-- being scope.imagePath), or "error <what>" (the read error with its stage and Win32 error, a type
-- the value cannot have, KEELHOST_MODULE_PATH set more than once), so that a value that cannot be
-- read or settled never reads like one that is not there (HostModuleScopeSnapshot).
local function ReadHostServiceModuleScope(svcName, recordError)
    local scope = {name = svcName, exists = false, readable = true, moduleArgs = {}, errors = {},
                   imageState = "unregistered", serviceEnvState = "unregistered", systemEnvState = "absent"}
    local report = recordError
    recordError = function(msg)
        table.insert(scope.errors, msg)
        report(msg)
    end
    local svcKey = "SYSTEM\\CurrentControlSet\\Services\\" .. svcName
    local status, imagePath, info = ReadMachineRegistry(svcKey, "ImagePath")
    if status == "missing" and info == "key" then
        -- Not registered yet: `TaijiHost.exe service install` registers it without --module-dir.
        scope.envSource = "system"
    else
        scope.exists = true
        if status ~= "ok" or type(imagePath) ~= "string" or imagePath:match("^%s*$") then
            scope.readable = false
            local why = status == "ok" and "empty" or status == "missing" and "no ImagePath value" or tostring(info)
            scope.imageState = "error " .. why
            recordError("cannot read ImagePath for service " .. svcName .. " (" .. why .. ")")
        else
            scope.imagePath, scope.imageKind = imagePath, info
            scope.imageState = "present " .. tostring(info)
            local args, parseErr = ExtractServiceModuleArgs(imagePath)
            if not args then
                scope.readable = false
                recordError("cannot parse --module-dir from service " .. svcName .. " ImagePath: " .. tostring(parseErr))
            else
                scope.moduleArgs = args
                for _, dir in ipairs(args) do
                    if dir:find("%", 1, true) then
                        recordError("--module-dir \"" .. dir .. "\" of service " .. svcName
                                    .. " holds %VAR%, which the service control manager expands in its own environment")
                    end
                end
            end
        end
        local envStatus, env, envKind = ReadMachineRegistry(svcKey, "Environment")
        scope.serviceEnvState = "absent"
        if envStatus == "ok" then
            if envKind ~= "multi_sz" or type(env) ~= "table" then
                scope.serviceEnvState = "error type " .. tostring(envKind)
                recordError("Environment of service " .. svcName .. " is " .. tostring(envKind) .. ", not REG_MULTI_SZ")
            else
                scope.environment = env
                local found, count, values = nil, 0, {}
                for _, entry in ipairs(env) do
                    local name, value = tostring(entry):match("^([^=]+)=(.*)$")
                    if name and name:lower() == MODULE_PATH_VAR:lower() then
                        found, count = value, count + 1
                        table.insert(values, value)
                    end
                end
                if count > 1 then
                    scope.serviceEnvState = "error " .. MODULE_PATH_VAR .. " set " .. count .. " times: "
                                            .. table.concat(values, "\1")
                    recordError("Environment of service " .. svcName .. " sets " .. MODULE_PATH_VAR .. " " .. count .. " times")
                elseif found ~= nil then
                    scope.serviceEnvState = "present multi_sz " .. found
                    if found:find("%", 1, true) then
                        recordError(MODULE_PATH_VAR .. " in the Environment of service " .. svcName
                                    .. " holds %VAR%: cannot tell what the service gets")
                    end
                    scope.serviceEnvValue = found
                end
            end
        elseif envStatus == "error" then
            scope.serviceEnvState = "error " .. tostring(envKind)
            recordError("cannot read the Environment of service " .. svcName .. " (" .. tostring(envKind) .. ")")
        end
    end
    local sysStatus, sysValue, sysKind = ReadMachineRegistry(SYSTEM_ENVIRONMENT_KEY, MODULE_PATH_VAR)
    if sysStatus == "ok" then
        if (sysKind ~= "sz" and sysKind ~= "expand_sz") or type(sysValue) ~= "string" then
            scope.systemEnvState = "error type " .. tostring(sysKind)
            recordError("system " .. MODULE_PATH_VAR .. " is " .. tostring(sysKind) .. ", not a string")
        else
            scope.systemEnvState = "present " .. sysKind .. " " .. sysValue
            if sysKind == "expand_sz" and sysValue:find("%", 1, true) then
                recordError("system " .. MODULE_PATH_VAR .. " is REG_EXPAND_SZ with %VAR% (" .. sysValue
                            .. "): cannot tell what the service gets")
            end
            scope.systemEnvValue = sysValue
        end
    elseif sysStatus == "error" then
        scope.systemEnvState = "error " .. tostring(sysKind)
        recordError("cannot read the system " .. MODULE_PATH_VAR .. " (" .. tostring(sysKind) .. ")")
    end
    if scope.serviceEnvValue ~= nil then
        scope.envValue, scope.envSource = scope.serviceEnvValue, "service Environment"
    else
        scope.envValue, scope.envSource = scope.systemEnvValue, "system environment"
    end
    return scope
end

-- keelhost.xml as a module scan reads it (installx.FileReadText: the text, or nil and the error):
-- "present <text>", "absent" (not there), or "error <Win32 error>".
local function SiteConfigState(text, readErr)
    if type(text) == "string" then
        return "present " .. text
    end
    if readErr == 2 or readErr == 3 then
        return "absent"
    end
    return "error " .. tostring(readErr)
end

-- What a module scan read of the host service, from ReadHostServiceModuleScope: whether it is
-- registered, its ImagePath (the executable and the --module-dir arguments) and the type it is
-- stored as, and KEELHOST_MODULE_PATH from its own Environment and from the system environment,
-- each as it was read: absent, present (its type and value), or not settled (the read error with
-- its stage and Win32 error, a type it cannot have, the variable set twice, %VAR%), with every
-- error the reading recorded; and keelhost.xml as the scan read it (SiteConfigState, in
-- scope.siteConfigState: its <env_var>, <hostvm_info module_dir> and <module_info> decide as well).
-- `key` tells two apart, so that a value that cannot be read or settled never compares equal to
-- one that is not there; `unsettled`: something could not be read or settled (a scan reading this
-- decides on nothing); `exe` is the executable (nil when not registered or not readable).
local function HostModuleScopeSnapshot(svcName, scope)
    local function text(value)
        return value == nil and "\1" or tostring(value)
    end
    local errors = scope.errors or {}
    local site = scope.siteConfigState
    local siteText = site == nil and "not read" or site:sub(1, 8) == "present " and ("present, " .. (#site - 8) .. " bytes")
                     or site
    return {
        name = svcName,
        exists = scope.exists,
        imagePath = scope.imagePath,
        imageKind = scope.imageKind,
        exe = scope.exists and ImagePathExecutable(scope.imagePath) or nil,
        unsettled = #errors > 0 or (site ~= nil and site:sub(1, 6) == "error "),
        states = "ImagePath " .. text(scope.imageState) .. ", service Environment " .. text(scope.serviceEnvState)
                 .. ", system " .. MODULE_PATH_VAR .. " " .. text(scope.systemEnvState) .. ", keelhost.xml " .. siteText,
        key = table.concat({tostring(svcName):lower(), tostring(scope.exists), text(scope.imagePath),
                            text(scope.imageKind), text(scope.imageState), text(scope.serviceEnvState),
                            text(scope.systemEnvState), text(scope.serviceEnvValue), text(scope.systemEnvValue),
                            table.concat(errors, "\1"), text(site)}, "\0"),
    }
end

-- The host service `svcName` as a module scan reads it now (ReadHostServiceModuleScope, nothing
-- recorded), with the keelhost.xml of `keelhostDir` when given: HostModuleScopeSnapshot.
local function ReadHostModuleScopeNow(svcName, keelhostDir)
    local scope = ReadHostServiceModuleScope(svcName, function() end)
    if keelhostDir then
        scope.siteConfigState = SiteConfigState(installx.FileReadText(keelhostDir .. "\\keelhost.xml"))
    end
    return HostModuleScopeSnapshot(svcName, scope)
end

-- KEELHOST_MODULE_PATH as the daemon reads it in loadModuleRegistry(): the environment it was
-- started with, each --module-dir put in front (takeModuleDirArguments), then replaced by a global
-- <env_var name="KEELHOST_MODULE_PATH"> of keelhost.xml when there is one (onDaemonStart() applies
-- those before it loads the module registry; an empty value removes the variable).
local function EffectiveModulePath(baseEnv, moduleArgs, siteEnv)
    if siteEnv ~= nil then
        return siteEnv
    end
    local value = baseEnv or ""
    for _, dir in ipairs(moduleArgs or {}) do
        value = (value ~= "") and (dir .. ";" .. value) or dir
    end
    return value
end

-- The entries of a KEELHOST_MODULE_PATH value as moduleSearchPath() splits it (empty ones skipped),
-- lower-cased and joined, to compare two values.
local function ModulePathKey(value)
    local entries = {}
    for entry in (tostring(value or "") .. ";"):gmatch("([^;]*);") do
        if entry ~= "" then table.insert(entries, entry:lower()) end
    end
    return table.concat(entries, ";")
end

-- hostvm/module_registry.cpp moduleSearchPath(): each entry of the KEELHOST_MODULE_PATH value, then
-- <hostvm_info module_dir>, then KeelHost\modules; relative ones under TaijiHost.exe's directory, a
-- directory listed twice kept once. KeelHost takes every entry literally (no %VAR% expansion, no
-- trimming): an entry with leading or trailing blanks, or one it would resolve differently from
-- this installer, is recorded as an error.
local function ModuleSearchDirs(keelhostDir, envValue, configDir, recordError)
    local dirs, seen = {}, {}
    local function add(raw, explicit, origin)
        if raw:match("^%s") or raw:match("%s$") then
            recordError("module search path entry \"" .. raw .. "\" (" .. origin .. ") has leading or trailing blanks")
            return
        end
        local resolved = ResolveUnderHostDir(keelhostDir, raw)
        if not resolved then
            recordError("unresolvable module search path: " .. raw .. " (" .. origin .. ")")
            return
        end
        if not seen[resolved:lower()] then
            seen[resolved:lower()] = true
            table.insert(dirs, {path = resolved, explicit = explicit, origin = origin})
        end
    end
    for entry in (tostring(envValue or "") .. ";"):gmatch("([^;]*);") do
        if entry ~= "" then add(entry, true, MODULE_PATH_VAR) end
    end
    if type(configDir) == "string" and configDir ~= "" then
        add(configDir, true, "<hostvm_info module_dir>")
    end
    add(keelhostDir .. "\\modules", false, "default")
    return dirs
end

-- Reads the module.xml of `dir`: the manifest; or nil, "missing" when there is none (the file is
-- not there: ERROR_FILE_NOT_FOUND or ERROR_PATH_NOT_FOUND); or nil, "error", why when it cannot be
-- read or KeelHost would refuse it. Read directly: an attribute query that fails is no proof that
-- the file is not there.
local function LoadModuleManifest(dir)
    local manifestPath = dir .. "\\module.xml"
    local xml, readErr = installx.FileReadText(manifestPath)
    if type(xml) ~= "string" then
        if readErr == 2 or readErr == 3 then
            return nil, "missing", manifestPath
        end
        return nil, "error", "cannot read module manifest " .. manifestPath .. " (error " .. tostring(readErr) .. ")"
    end
    local manifest, parseErr = ParseModuleManifest(xml)
    if not manifest then
        return nil, "error", "cannot parse module manifest " .. manifestPath .. ": " .. tostring(parseErr)
    end
    return manifest
end

-- The UTF-16 code units of UTF-8 text, as Windows holds a file name: a code point above U+FFFF
-- becomes its surrogate pair. A byte that does not start a sequence counts as one unit of its own.
local function Utf16CodeUnits(text)
    local units, i, n = {}, 1, #text
    while i <= n do
        local b = text:byte(i)
        local len = (b >= 0xF0 and b < 0xF8 and 4) or (b >= 0xE0 and b < 0xF0 and 3) or (b >= 0xC0 and b < 0xE0 and 2) or 1
        local cp = (len == 1) and b or (b & (0xFF >> (len + 1)))
        for k = 1, len - 1 do
            cp = (cp << 6) | ((text:byte(i + k) or 0x80) & 0x3F)
        end
        if cp >= 0x10000 then
            cp = cp - 0x10000
            units[#units + 1] = 0xD800 + (cp >> 10)
            units[#units + 1] = 0xDC00 + (cp & 0x3FF)
        else
            units[#units + 1] = cp
        end
        i = i + len
    end
    return units
end

-- True when name `a` comes before `b` in the order KeelHost's ModuleRegistry::scan() sorts the
-- subdirectories of a module directory (std::sort of std::filesystem::path, which on Windows
-- compares the UTF-16 code units of the names): U+10000 (D800 DC00) comes before U+E000, though
-- its UTF-8 bytes (F0 ...) sort after EE ... . Case matters, as there.
function Utf16Less(a, b)
    if a == b then
        return false
    end
    local ua, ub = Utf16CodeUnits(a), Utf16CodeUnits(b)
    for k = 1, math.min(#ua, #ub) do
        if ua[k] ~= ub[k] then
            return ua[k] < ub[k]
        end
    end
    return #ua < #ub
end

-- One evaluation of KeelHost's ModuleRegistry (hostvm/module_registry.cpp: addBuiltin lua,
-- applyOverrides, scan) for one module search path, with the host version KeelHost compares
-- min_host with. A manifest that cannot be read or validated is recorded as an error instead of
-- being guessed at; every other rule is KeelHost's:
--   * a module that needs a newer host is left out without taking its name: a compatible copy
--     further down the search path (KeelHost\modules) still provides its vmtypes;
--   * a <module_info path> whose module needs a newer host, or names another module, blocks that
--     module name (blockIdentity): no other copy takes over and its vmtypes are blocked;
--   * enable="0" drops a module, built in or not; a pinned module keeps the others of its name out;
--   * the first module of a name wins, and a vmtype belongs to the first module providing it.
local function EvaluateModuleRegistry(keelhostDir, overrides, searchDirs, hostVersion, recordError)
    local reg = {
        modules = {lua = {name = "lua", builtin = true, vmtypes = {"lua"}}},
        provider = {lua = "lua"},
        pinned = {}, disabled = {}, disabledVmtypes = {},
        blockedModules = {}, blockedVmtypes = {},
        incompatible = {}, manifestsSeen = 0,
    }

    local function blockVmtypeIfUnclaimed(vt, owner, reason)
        if vt == "" or reg.disabledVmtypes[vt] then return end
        local prov = reg.provider[vt]
        if prov ~= nil then
            local mod = reg.modules[prov]
            if mod and (not mod.builtin or prov ~= owner) then
                return
            end
            reg.provider[vt] = nil
        end
        reg.blockedVmtypes[vt] = reason
    end

    local function blockIdentity(name, vmtypes, reason)
        local all = {}
        for _, vt in ipairs(vmtypes) do table.insert(all, vt) end
        if name ~= "" and not reg.disabled[name] then
            local existing = reg.modules[name]
            if existing and not existing.builtin then
                return
            end
            if existing and existing.builtin then
                for _, vt in ipairs(existing.vmtypes) do
                    reg.provider[vt] = nil
                    table.insert(all, vt)
                end
                reg.modules[name] = nil
            end
            reg.blockedModules[name] = reason
        end
        for _, vt in ipairs(all) do
            blockVmtypeIfUnclaimed(vt, name, reason)
        end
    end

    -- ModuleRegistry::addPlugin(): true when the module of `dir` was registered.
    local function addPlugin(dir, manifest, expectedName)
        local name = manifest.name
        if expectedName ~= nil then
            if name ~= expectedName then
                local msg = "<module_info name=\"" .. expectedName .. "\"> left out: " .. dir .. " holds module " .. name
                blockIdentity(expectedName, {}, msg)
                installx.LogPrint("WARNING: " .. msg)
                return false
            end
        else
            if reg.disabled[name] then
                for _, vt in ipairs(manifest.vmtypes) do reg.disabledVmtypes[vt] = name end
                return false
            end
            if reg.pinned[name] then return false end
            local blockedReason = reg.blockedModules[name]
            if blockedReason then
                for _, vt in ipairs(manifest.vmtypes) do blockVmtypeIfUnclaimed(vt, name, blockedReason) end
                return false
            end
            for _, vt in ipairs(manifest.vmtypes) do
                if reg.blockedVmtypes[vt] then return false end
            end
        end
        if manifest.minHost > hostVersion then
            local msg = "module " .. name .. " in " .. dir .. " needs a newer host (min_host "
                        .. FormatHostVersion(manifest.minHost) .. ", KeelHost " .. FormatHostVersion(hostVersion) .. ")"
            table.insert(reg.incompatible, msg)
            if expectedName ~= nil then
                blockIdentity(expectedName, manifest.vmtypes, msg)
            end
            return false
        end
        local existing = reg.modules[name]
        if existing and not existing.builtin then
            return false
        end
        for _, vt in ipairs(manifest.vmtypes) do
            local owner = reg.provider[vt]
            if owner ~= nil and owner ~= name then
                return false
            end
        end
        if existing then
            for _, vt in ipairs(existing.vmtypes) do reg.provider[vt] = nil end
            reg.modules[name] = nil
        end
        reg.modules[name] = {name = name, builtin = false, vmtypes = manifest.vmtypes, dir = dir}
        for _, vt in ipairs(manifest.vmtypes) do reg.provider[vt] = name end
        return true
    end

    -- ModuleRegistry::applyOverrides(), in document order.
    for _, ov in ipairs(overrides) do
        local name = ov.name
        if type(name) == "string" and name ~= "" then
            if not ov.enable then
                local existing = reg.modules[name]
                if existing then
                    for _, vt in ipairs(existing.vmtypes) do
                        reg.provider[vt] = nil
                        reg.disabledVmtypes[vt] = name
                    end
                    reg.modules[name] = nil
                end
                reg.pinned[name] = nil
                reg.blockedModules[name] = nil
                reg.disabled[name] = true
            elseif not reg.disabled[name] and type(ov.path) == "string" and ov.path ~= "" then
                local resolved = ResolveUnderHostDir(keelhostDir, ov.path)
                if not resolved then
                    recordError("unresolvable <module_info path=\"" .. ov.path .. "\"> for module " .. name)
                else
                    local manifest, status, why = LoadModuleManifest(resolved)
                    if not manifest then
                        recordError(status == "missing"
                                    and ("missing pinned manifest " .. why .. " for module " .. name)
                                    or ("pinned module " .. name .. ": " .. why))
                    else
                        reg.manifestsSeen = reg.manifestsSeen + 1
                        if addPlugin(resolved, manifest, name) then
                            reg.pinned[name] = true
                        end
                    end
                end
            end
        end
    end

    -- ModuleRegistry::scan(): <dir>\<subdirectory>\module.xml, subdirectories in name order
    -- (UTF-16 code units, Utf16Less).
    for _, entry in ipairs(searchDirs) do
        local dir = entry.path
        local kind, probeErr = installx.FilePathProbe(dir)
        if kind == "dir" then
            local subdirs, listErr = installx.FilePathListDirs(dir)
            if type(subdirs) ~= "table" then
                recordError("cannot enumerate module directory " .. dir .. " (error " .. tostring(listErr) .. ")")
            else
                table.sort(subdirs, Utf16Less)
                for _, sub in ipairs(subdirs) do
                    local subDir = dir .. "\\" .. sub
                    local manifest, status, why = LoadModuleManifest(subDir)
                    if manifest then
                        reg.manifestsSeen = reg.manifestsSeen + 1
                        addPlugin(subDir, manifest, nil)
                    elseif status == "error" then
                        recordError(why)
                    end
                end
            end
        elseif kind == nil then
            recordError("cannot query module search directory " .. dir .. " (error " .. tostring(probeErr) .. ")")
        elseif kind == false then
            if entry.explicit then
                recordError("inaccessible module search directory: " .. dir .. " (" .. entry.origin .. ", error "
                            .. tostring(probeErr) .. ")")
            end
        else
            recordError("module search path " .. dir .. " is not a directory")
        end
    end

    local provided = {}
    for vt in pairs(reg.provider) do provided[vt] = true end
    local blocked = {}
    for vt, reason in pairs(reg.blockedVmtypes) do
        if not provided[vt] then blocked[vt] = reason end
    end
    return {provided = provided, blocked = blocked, incompatible = reg.incompatible,
            manifestsSeen = reg.manifestsSeen}
end

-- The host version KeelHost compares min_host with: what `TaijiHost.exe version` of the TaijiHost.exe
-- this setup put in place prints (HOSTVM_VERSION, e.g. "3.26.12.2"; the executable carries no
-- version resource). Returns the packed version and its text, or nil and why. Only output read
-- to its end is taken: output cut off at the size limit (truncated), a failed pipe read
-- (readError), or a pipe still open when the time was up (timedOut, held by something the program
-- started) may hold part of a version, so the version is then unknown.
function BundledHostVersion(keelhostDir)
    local exe = keelhostDir .. "\\TaijiHost.exe"
    local kind, probeErr = installx.FilePathProbe(exe)
    if kind ~= "file" then
        return nil, "cannot find " .. exe .. " (" .. tostring(kind) .. ", error " .. tostring(probeErr) .. ")"
    end
    local exitCode, output, truncated, readError, timedOut =
        installx.ProcessCaptureOutput('"' .. exe .. '" version', 30)
    if exitCode == nil then
        return nil, "cannot run \"" .. exe .. "\" version (error " .. tostring(output) .. ")"
    end
    if truncated ~= false or timedOut ~= false or readError ~= 0 then
        return nil, "\"" .. exe .. "\" version printed output that may be incomplete (truncated "
                    .. tostring(truncated) .. ", read error " .. tostring(readError) .. ", timed out "
                    .. tostring(timedOut) .. ")"
    end
    local line = tostring(output or ""):match("^%s*(.-)%s*$")
    local value = (exitCode == 0) and ParseHostVersion(line) or nil
    if value == nil then
        return nil, "\"" .. exe .. "\" version exited " .. tostring(exitCode) .. " printing \"" .. line
                    .. "\", not a version like 3.26.12.2"
    end
    return value, line
end

-- The --module-dir arguments of the host service the last scan relied on ({name, args, imagePath,
-- imageKind}: imagePath is the ImagePath they were read from, nil when the service was not
-- registered), so that PostSetup gives the service exactly these when it points it at
-- TaijiHost.exe, and nothing when the ImagePath changed since; nil when the scan could not read them,
-- and when the service ran an executable PostSetup may not configure (VerifiedHostExecutable).
local _hostServiceModuleScope = nil
-- What the host service was started with when the last module scan read it
-- (HostModuleScopeSnapshot), whether or not the scan could settle it: ConfirmHostModuleScan
-- compares it with the service before PostSetup starts the service. nil when no scan read it.
local _hostModuleScanSnapshot = nil
-- The registration of the host service a module scan of this run found last ({name, verified,
-- readable, imagePath, imageKind}; readable false when its ImagePath could not be read or parsed;
-- imageKind the registry type the ImagePath was stored as): a service registered again because that
-- one went inherits its --module-dir arguments, with the meaning that type gave them. Only those of
-- an executable PostSetup may configure (VerifiedHostExecutable, `verified`) are kept: of any other
-- one, and of one that cannot be read, nothing but the executable (`exe`) is kept, and nothing is
-- inherited. Unlike _hostServiceModuleScope it is kept when a later scan finds the service no
-- longer registered. nil when no scan of this run found it registered.
local _hostInheritedModuleScope = nil
-- What ConfirmHostModuleScan last accepted the host service as ({name, exists, exe, imagePath,
-- imageKind, key, keelhostDir}: HostModuleScopeSnapshot as read then; exe the executable verified
-- before anything was read again, nil when not registered): PostSetup reads the service once more
-- after every confirmation and goes only by a registration that reads exactly so. nil until a
-- confirmation accepts the service, and when there was no scan to confirm.
local _hostConfirmedRegistration = nil

-- `exe`, the executable of the host service `svcName` found registered, when PostSetup may
-- configure and start the service running it: TaijiHost.exe, or the legacy HostVM.exe of the legacy
-- HostVM service, and the executable StopSelectedComponents paused the service running, when it
-- paused it. nil otherwise, also for no executable (an ImagePath that cannot be read).
local function VerifiedHostExecutable(svcName, exe, keelhostExe)
    local legacy = tostring(svcName):lower() == LEGACY_HOSTVM_SERVICE:lower()
                   and SamePath(exe, _dirCompany .. "\\HostVM\\HostVM.exe")
    if not legacy and not SamePath(exe, keelhostExe) then
        return nil
    end
    for _, entry in ipairs(_pausedServices) do
        if tostring(entry.name):lower() == tostring(svcName):lower() and not SamePath(entry.exe, exe) then
            return nil
        end
    end
    return exe
end

-- Scans installed KeelHost modules the way the TaijiHost.exe this setup installs would see them when
-- the service control manager starts the host service: hostvm/hostvm_service.cpp
-- (takeModuleDirArguments, onDaemonStart, loadModuleRegistry) and hostvm/module_registry.cpp
-- (moduleSearchPath, applyOverrides, scan, addPlugin) with the host version of that TaijiHost.exe.
--   1. Built-in "lua" module.
--   2. keelhost.xml: <module_info name enable path> in document order, <hostvm_info module_dir>,
--      and a global <env_var name="KEELHOST_MODULE_PATH"> (which replaces the service's value).
--   3. Module search path: KEELHOST_MODULE_PATH as the service gets it (its own Environment, else
--      the system environment) with its ImagePath's --module-dir in front -> <hostvm_info
--      module_dir> -> KeelHost\modules.
-- The installer's own KEELHOST_MODULE_PATH is not the service's. When it differs, the scan warns and
-- also evaluates the search path with it, and a vmtype counts as provided when either evaluation
-- provides it: a fragment the service can use is never disabled because of the installer's
-- environment, nor one the installer's environment provides.
-- Returns (vmtypesSet, scanComplete, scanStatus, scanErrors, details):
--   - "complete" (scanComplete == true) only when everything above was read and settled and at
--     least one module manifest was inspected;
--   - "partial_failure" when anything could not be read or settled (an unreadable registry value,
--     path or manifest, a manifest KeelHost would refuse, an undeterminable host version, ...);
--   - "unavailable" when no manifest exists or the APIs are missing.
--   details: {hostVersion, blocked = {vmtype = reason}, incompatible = {...}, envMismatch}.
-- Callers fail safe and keep fragments untouched whenever scanComplete is false.
-- `expectExe`: the scan is repeated for PostSetup (ReconcileHostFragments), which configures and
-- starts the service only while it runs that executable (ConfirmHostModuleScan). A registered
-- service whose ImagePath runs another one, or cannot be read, is not that service: the scan stops
-- there with status "identity_conflict" (details.imagePath: the ImagePath read), and nothing it read
-- is kept: what the last scan read stays what PostSetup compares with and writes from.
-- Whatever the scan is for, the --module-dir arguments it reads are kept for PostSetup to write
-- (_hostServiceModuleScope, _hostInheritedModuleScope) only when the service runs an executable
-- PostSetup may configure (VerifiedHostExecutable): those of any other one never reach a command
-- line this setup writes, also once its registration is gone.
function CollectInstalledHostVmTypes(keelhostDir, expectExe)
    local scanErrors, recorded = {}, {}
    local details = {blocked = {}, incompatible = {}}
    -- Both evaluations of the search path (see below) may meet the same problem: recorded once.
    local function recordError(msg)
        if not recorded[msg] then
            recorded[msg] = true
            table.insert(scanErrors, msg)
        end
    end

    if not installx.FileReadText or not installx.FilePathListDirs or not installx.FilePathProbe
       or not installx.RegQueryValue or not installx.ProcessCaptureOutput then
        _hostServiceModuleScope, _hostModuleScanSnapshot = nil, nil
        return {lua = true}, false, "unavailable", scanErrors, details
    end

    local hostVersion, hostVersionText = BundledHostVersion(keelhostDir)
    if hostVersion == nil then
        recordError("cannot determine the KeelHost host version: " .. tostring(hostVersionText))
        hostVersion = 0xFFFFFFFF
    else
        details.hostVersion = hostVersionText
    end

    -- keelhost.xml, read directly: not there means no overrides; any other read error is an error.
    local siteConfig = keelhostDir .. "\\keelhost.xml"
    local configModuleDir, siteEnv = nil, nil
    local overrides = {}
    local siteXml, readErr = installx.FileReadText(siteConfig)
    if type(siteXml) ~= "string" then
        if readErr ~= 2 and readErr ~= 3 then
            recordError("cannot read " .. siteConfig .. " (error " .. tostring(readErr) .. ")")
        end
    else
        local elements, parseErr = ParseXmlElements(siteXml)
        if not elements then
            recordError("cannot parse " .. siteConfig .. ": " .. tostring(parseErr))
        else
            local root = elements[1]
            if not root or (root.tag ~= "hostvm_server" and root.tag ~= "hostvm") then
                recordError("unexpected root element in " .. siteConfig .. ": <" .. tostring(root and root.tag) .. ">")
            else
                local infoCount, envCount = 0, 0
                for idx = 2, #elements do
                    local el = elements[idx]
                    if el.depth == 1 then
                        if el.tag == "hostvm_info" then
                            infoCount = infoCount + 1
                            configModuleDir = el.attrs.module_dir
                        elseif el.tag == "module_info" then
                            local enableText = el.attrs.enable
                            local enable = true
                            if enableText ~= nil then
                                local number = enableText:match("^%d+$") and tonumber(enableText) or nil
                                if number == nil or number > 255 then
                                    recordError("<module_info name=\"" .. tostring(el.attrs.name) .. "\" enable=\""
                                                .. enableText .. "\"> is not a number 0-255")
                                else
                                    enable = number ~= 0
                                end
                            end
                            table.insert(overrides, {name = el.attrs.name, enable = enable, path = el.attrs.path})
                        elseif el.tag == "env_var" and type(el.attrs.name) == "string"
                               and el.attrs.name:lower() == MODULE_PATH_VAR:lower() then
                            envCount = envCount + 1
                            siteEnv = el.attrs.value or ""
                        end
                    end
                end
                if infoCount > 1 then
                    recordError(siteConfig .. " has " .. infoCount .. " <hostvm_info> elements")
                end
                if envCount > 1 then
                    recordError(siteConfig .. " sets " .. MODULE_PATH_VAR .. " " .. envCount .. " times")
                end
            end
        end
    end

    local svcName = _hostServiceName or ActiveHostServiceName()
    local scope = ReadHostServiceModuleScope(svcName, recordError)
    if expectExe ~= nil and scope.exists and not SamePath(ImagePathExecutable(scope.imagePath), expectExe) then
        details.imagePath = scope.imagePath
        return {lua = true}, false, "identity_conflict", scanErrors, details
    end
    scope.siteConfigState = SiteConfigState(siteXml, readErr)
    _hostModuleScanSnapshot = HostModuleScopeSnapshot(svcName, scope)
    _hostModuleScanSnapshot.keelhostDir = keelhostDir
    local verifiedExe = scope.exists
                        and VerifiedHostExecutable(svcName, ImagePathExecutable(scope.imagePath), keelhostDir .. "\\TaijiHost.exe")
                        or nil
    _hostServiceModuleScope = nil
    if scope.readable and verifiedExe then
        _hostServiceModuleScope = {name = svcName, args = scope.moduleArgs, imagePath = scope.imagePath,
                                   imageKind = scope.imageKind}
    end
    if scope.exists and verifiedExe then
        _hostInheritedModuleScope = {name = svcName, verified = true, readable = scope.readable,
                                     imagePath = scope.imagePath, imageKind = scope.imageKind}
    elseif scope.exists then
        _hostInheritedModuleScope = {name = svcName, verified = false, readable = scope.readable,
                                     exe = ImagePathExecutable(scope.imagePath)}
    end

    -- The replacement service is not registered yet. Scan the old --module-dir arguments
    -- now, before deciding whether any active site fragment can be disabled.
    if not scope.exists and not _hostInheritedModuleScope then
        for _, old in ipairs({"KeelHost", "HostVM"}) do
            if ServiceBelongsToInstallRoot(old) then
                local prior = ReadHostServiceModuleScope(old, recordError)
                scope.moduleArgs = prior.moduleArgs
                scope.envValue, scope.envSource = prior.envValue, prior.envSource
                _hostInheritedModuleScope = {name = svcName, previous = old, verified = true,
                    readable = prior.readable, imagePath = prior.imagePath, imageKind = prior.imageKind,
                    environment = prior.environment, environmentState = prior.serviceEnvState}
                break
            end
        end
    end

    local function evaluate(baseEnv)
        local value = EffectiveModulePath(baseEnv, scope.moduleArgs, siteEnv)
        return EvaluateModuleRegistry(keelhostDir, overrides,
                                      ModuleSearchDirs(keelhostDir, value, configModuleDir, recordError),
                                      hostVersion, recordError)
    end

    local result = evaluate(scope.envValue)
    local vmtypes, manifestsSeen = {}, result.manifestsSeen
    for vt in pairs(result.provided) do vmtypes[vt] = true end
    for vt, reason in pairs(result.blocked) do details.blocked[vt] = reason end
    for _, msg in ipairs(result.incompatible) do table.insert(details.incompatible, msg) end

    local procEnv = os and os.getenv and os.getenv(MODULE_PATH_VAR) or nil
    if siteEnv == nil and ModulePathKey(procEnv) ~= ModulePathKey(scope.envValue) then
        details.envMismatch = {process = procEnv or "", service = scope.envValue or "", source = scope.envSource}
        installx.LogPrint("WARNING: this installer's " .. MODULE_PATH_VAR .. " (\"" .. tostring(procEnv or "")
                          .. "\") differs from the one service " .. svcName .. " is started with (\""
                          .. tostring(scope.envValue or "") .. "\", " .. tostring(scope.envSource)
                          .. "); modules found under either are kept usable and no fragment is disabled for a"
                          .. " vmtype either provides")
        local alt = evaluate(procEnv)
        for vt in pairs(alt.provided) do
            if not vmtypes[vt] then
                vmtypes[vt] = true
                installx.LogPrint("WARNING: vmtype " .. vt .. " is provided only through this installer's "
                                  .. MODULE_PATH_VAR .. "; the service does not see it")
            end
        end
        for vt, reason in pairs(alt.blocked) do
            if not vmtypes[vt] then details.blocked[vt] = reason end
        end
        if alt.manifestsSeen > manifestsSeen then manifestsSeen = alt.manifestsSeen end
    end
    for vt in pairs(vmtypes) do details.blocked[vt] = nil end
    for _, msg in ipairs(details.incompatible) do
        installx.LogPrint("WARNING: " .. msg .. "; left out as KeelHost leaves it out")
    end

    if #scanErrors > 0 then
        return vmtypes, false, "partial_failure", scanErrors, details
    end
    if manifestsSeen == 0 then
        return vmtypes, false, "unavailable", scanErrors, details
    end
    return vmtypes, true, "complete", scanErrors, details
end

-- What a fragment declares against what the scan found. Returns (missing, status):
--   status "ok": missing lists the vmtypes no installed module provides (empty when all are);
--   status "indeterminate": the fragment cannot be read or parsed (or uses a DTD/entity this
--     installer does not evaluate), or names a vmtype whose module KeelHost blocks because of a
--     configuration error (a pinned module that needs a newer host): missing is empty and the
--     fragment is left as it is.
local function FindMissingFragmentVmTypes(xmlPath, installedVmTypes, scanComplete, blockedVmTypes)
    if not scanComplete or not installx.FileReadText then
        return {}, "indeterminate"
    end
    local xml, readErr = installx.FileReadText(xmlPath)
    if type(xml) ~= "string" then
        installx.LogPrint("WARNING: cannot read fragment " .. xmlPath .. " (error " .. tostring(readErr)
                          .. "); leaving fragment untouched")
        return {}, "indeterminate"
    end
    local declared, parseErr = ExtractFragmentVmTypes(xml)
    if declared == nil then
        installx.LogPrint("WARNING: cannot parse fragment " .. xmlPath .. ": " .. tostring(parseErr)
                          .. "; leaving fragment untouched")
        return {}, "indeterminate"
    end
    local missing = {}
    for _, vt in ipairs(declared) do
        if not installedVmTypes[vt] then
            local blockedReason = blockedVmTypes and blockedVmTypes[vt]
            if blockedReason then
                installx.LogPrint("WARNING: fragment " .. xmlPath .. " uses vmtype " .. vt
                                  .. ", which KeelHost blocks (" .. tostring(blockedReason)
                                  .. "); leaving fragment untouched")
                return {}, "indeterminate"
            end
            table.insert(missing, vt)
        end
    end
    return missing, "ok"
end

-- Picks a non-conflicting `<name>.disabled[-N]` path inside `directory` for disabling an active
-- fragment in place without overwriting an earlier backup.
local function NextDisabledFragmentPath(directory, name)
    local base = directory .. "\\" .. name .. ".disabled"
    if not installx.FilePathExists(base) then
        return base
    end
    local idx = 1
    while installx.FilePathExists(base .. "-" .. idx) do
        idx = idx + 1
    end
    return base .. "-" .. idx
end

local function DisableActiveFragmentFile(directory, name)
    local src = directory .. "\\" .. name
    local dst = NextDisabledFragmentPath(directory, name)
    if installx.FilePathMove then
        local ok, moveErr = installx.FilePathMove(src, dst)
        if ok then
            return true, dst
        end
        installx.LogPrint("Failed to disable fragment " .. src .. " -> " .. dst .. ": ", moveErr)
        return false, dst
    end
    local ok = installx.FilePathCopy(src, dst, true)
    if not ok then return false, dst end
    if not installx.FilePathDelete(src) then return false, src end
    return true, dst
end

local function RecordUniqueName(list, name)
    local low = name:lower()
    for _, existing in ipairs(list) do
        if existing:lower() == low then return end
    end
    table.insert(list, name)
end

-- Migrates *.xml fragments from `srcDir` into `dstDir` without overwriting files already in `dstDir`.
-- Fragments declaring a vmtype not provided by any installed KeelHost module are backed up as
-- `<name>.disabled` instead of activated so KeelHost never enters a crash-loop.
-- `record(name, state, disabledPath, created, src)`, when given, is told every fragment migrated or
-- disabled (InstallHostFragments' round). Returns migrated count (or nil and offending path on error).
local function MigrateFragmentsFromDir(srcDir, dstDir, installedVmTypes, hasManifests, disabledNames, blockedVmTypes, record)
    if not installx.FilePathExists(srcDir) then
        return 0
    end
    local srcFiles, err = installx.FilePathListFiles(srcDir)
    if srcFiles == nil then
        installx.LogPrint("Cannot enumerate legacy fragments in " .. srcDir .. ": ", err)
        return nil, srcDir
    end
    table.sort(srcFiles)
    local migrated = 0
    for _, name in ipairs(srcFiles) do
        if name:lower():match("%.xml$") then
            local src = srcDir .. "\\" .. name
            local dst = dstDir .. "\\" .. name
            local missing = FindMissingFragmentVmTypes(src, installedVmTypes, hasManifests, blockedVmTypes)
            if #missing > 0 then
                if not installx.FilePathExists(dst) then
                    local disabledDst = dstDir .. "\\" .. name .. ".disabled"
                    local created = false
                    if not installx.FilePathExists(disabledDst) then
                        local ok, copyErr = installx.FilePathCopy(src, disabledDst, true)
                        if not ok and copyErr ~= 80 and copyErr ~= 183 then
                            if installx.FilePathExists(disabledDst) then installx.FilePathDelete(disabledDst) end
                            installx.LogPrint("Failed to back up disabled fragment " .. src .. " -> " .. disabledDst .. ": ", copyErr)
                            return nil, disabledDst
                        end
                        created = ok and true or false
                    end
                    installx.LogPrint("WARNING: disabled legacy fragment " .. name .. " -> " .. name
                                      .. ".disabled (missing module for vmtype: " .. table.concat(missing, ", ") .. ")")
                    if disabledNames then RecordUniqueName(disabledNames, name) end
                    if record then record(name, "disabled", disabledDst, created, src) end
                end
            elseif not installx.FilePathExists(dst) then
                local ok, copyErr = installx.FilePathCopy(src, dst, true)
                if not ok and copyErr ~= 80 and copyErr ~= 183 then
                    if installx.FilePathExists(dst) then installx.FilePathDelete(dst) end
                    installx.LogPrint("Failed to migrate fragment " .. src .. " -> " .. dst .. ": ", copyErr)
                    return nil, dst
                end
                if ok then
                    migrated = migrated + 1
                    installx.LogPrint("Migrated legacy fragment: " .. src .. " -> " .. dst)
                    if record then record(name, "active") end
                end
            end
        end
    end
    return migrated
end

-- The fragments the last InstallHostFragments decided on: {keelhostDir, directory, candidates =
-- {{name, state, active, disabled, created, src}}, notice}; nil before it ran.
local _hostFragmentRound = nil

-- Moves the fragment file `from` to `to`, never over an existing file. Returns true once moved.
local function MoveFragmentFile(from, to)
    if from == nil or not installx.FilePathExists(from) or installx.FilePathExists(to) then
        return false
    end
    if installx.FilePathMove then
        local ok = installx.FilePathMove(from, to)
        return ok and true or false
    end
    if not installx.FilePathCopy(from, to, true) then
        return false
    end
    return installx.FilePathDelete(from) and true or false
end

-- Templates never overwrite site XML. On legacy HostVM upgrades (when KeelHost\keelhost.d\ has no
-- .xml files yet, or when resuming an interrupted migration marked by .keelhost-migration.pending),
-- atomically migrates *.xml fragments from HostVM\keelhost.d\ and HostVM\hostvm.d\ plus any
-- relative vmtype="py" scripts they reference into KeelHost\. Any legacy fragment whose vmtype is
-- not provided by an installed module in KeelHost\modules\ (or built-in lua) is backed up as
-- `<name>.disabled` instead of activated. Any stray KeelHost\hostvm.d\ is migrated and moved to a
-- backup name so TaijiHost.exe never refuses to start. Pending markers prevent partial migrations or
-- template copies from being accepted as complete site config.
-- Every fragment migrated, kept or disabled on the way is recorded in _hostFragmentRound, with the
-- disabled-fragments notice: when the host service turns out to be started with other module search
-- arguments than the scan read, ReconcileHostFragments decides on exactly those again.
function InstallHostFragments()
    local keelhostDir = _dirCompany .. "\\TaijiHost6"
    local directory = keelhostDir .. "\\keelhost.d"
    local pending = directory .. "\\.keelhost-fragments.pending"
    local legacyPending = directory .. "\\.hostvm-fragments.pending"
    local migrationPending = directory .. "\\.keelhost-migration.pending"
    local function failed(path)
        ErrorHint(_strResource.KEELHOST_CONFIG_FAILED .. path)
        return false
    end
    if installx.FilePathExists(pending) then
        installx.LogPrint("Incomplete KeelHost initialization. Recover generated XML before removing " .. pending)
        return failed(pending)
    end
    if installx.FilePathExists(legacyPending) then
        installx.LogPrint("Incomplete KeelHost initialization. Recover generated XML before removing " .. legacyPending)
        return failed(legacyPending)
    end

    local installedVmTypes, hasModuleManifests, scanStatus, scanErrors, scanDetails = CollectInstalledHostVmTypes(keelhostDir)
    local blockedVmTypes = scanDetails and scanDetails.blocked or {}
    if not hasModuleManifests and scanErrors and #scanErrors > 0 then
        installx.LogPrint("WARNING: KeelHost module scan incomplete (" .. tostring(scanStatus)
                          .. "); keeping existing/migrated fragments untouched to avoid disabling working extensions. Details: "
                          .. table.concat(scanErrors, "; "))
    end
    local disabledNames = {}
    local round = {keelhostDir = keelhostDir, directory = directory, candidates = {}}
    _hostFragmentRound = round
    -- `state` "active" (migrated or kept in place) or "disabled" (at `disabledPath`; `created`: by
    -- this round, from `src` or by moving the active file there).
    local function record(name, state, disabledPath, created, src)
        table.insert(round.candidates, {name = name, state = state, active = directory .. "\\" .. name,
                                        disabled = disabledPath, created = created, src = src})
    end
    local noticeEmitted = false
    local function emitDisabledNotice()
        if noticeEmitted then return end
        noticeEmitted = true
        if #disabledNames > 0 then
            for _, name in ipairs(disabledNames) do
                RecordUniqueName(_disabledFragmentNames, name)
            end
            round.notice = string.format(_strResource.MIGRATION_NOTICE_DISABLED_FRAGMENTS, table.concat(disabledNames, ", "))
            AddMigrationNotice(round.notice)
        end
    end
    local function finishSuccess()
        emitDisabledNotice()
        return true
    end

    -- Migrate and back up any stray KeelHost\hostvm.d\ (TaijiHost.exe refuses to start with it).
    local strayDir = keelhostDir .. "\\hostvm.d"
    if installx.FilePathExists(strayDir) then
        local moved, badPath = MigrateFragmentsFromDir(strayDir, directory, installedVmTypes,
                                                       hasModuleManifests, disabledNames, blockedVmTypes, record)
        if moved == nil then return failed(badPath) end
        if not MoveToLegacyBackup(strayDir, keelhostDir, "hostvm.d") then
            ErrorHint(_strResource.KEELHOST_STALE_FAILED .. strayDir)
            return false
        end
    end

    local files, errorCode = installx.FilePathListFiles(directory)
    if files == nil then
        installx.LogPrint("Cannot enumerate KeelHost fragments: ", errorCode)
        return failed(directory)
    end
    local hasExistingXml = false
    for _, name in ipairs(files) do
        if name:lower():match("%.xml$") then
            hasExistingXml = true
            break
        end
    end
    local resumingMigration = installx.FilePathExists(migrationPending)
    if hasExistingXml and not resumingMigration then
        installx.LogPrint("Keep existing KeelHost fragments: " .. directory)
        -- On an already-upgraded machine re-running the installer, disable leftover active .xml
        -- fragments that were migrated from legacy HostVM\ and reference a missing module, while
        -- leaving manually created custom fragments (absent from legacy HostVM\) untouched. The
        -- leftover ones are this round's to decide on (recorded), also when the scan cannot settle
        -- them now (FindMissingFragmentVmTypes then finds nothing missing).
        local legacyFragmentNames = {}
        for _, legacyDir in ipairs({_dirCompany .. "\\HostVM\\keelhost.d", _dirCompany .. "\\HostVM\\hostvm.d"}) do
            if installx.FilePathExists(legacyDir) then
                local srcFiles, listErr = installx.FilePathListFiles(legacyDir)
                if type(srcFiles) == "table" then
                    for _, lname in ipairs(srcFiles) do
                        if lname:lower():match("%.xml$") then
                            legacyFragmentNames[lname:lower()] = true
                        end
                    end
                else
                    installx.LogPrint("WARNING: cannot enumerate legacy fragments in " .. legacyDir
                                      .. " (error " .. tostring(listErr) .. "); preserving existing fragments")
                end
            end
        end
        table.sort(files)
        for _, name in ipairs(files) do
            if name:lower():match("%.xml$") then
                local path = directory .. "\\" .. name
                local missing = FindMissingFragmentVmTypes(path, installedVmTypes, hasModuleManifests, blockedVmTypes)
                if legacyFragmentNames[name:lower()] then
                    if #missing > 0 then
                        local ok, disabledPath = DisableActiveFragmentFile(directory, name)
                        if not ok then
                            return failed(disabledPath)
                        end
                        installx.LogPrint("WARNING: disabled leftover migrated fragment " .. path .. " -> "
                                          .. disabledPath .. " (missing module for vmtype: "
                                          .. table.concat(missing, ", ") .. ")")
                        RecordUniqueName(disabledNames, name)
                        record(name, "disabled", disabledPath, true)
                    else
                        record(name, "active")
                    end
                elseif #missing > 0 then
                    installx.LogPrint("WARNING: existing KeelHost fragment " .. path
                                      .. " references vmtype not found in KeelHost\\modules\\: "
                                      .. table.concat(missing, ", ") .. " (left untouched)")
                end
            end
        end
        return finishSuccess()
    end

    -- Collect legacy fragments to migrate (HostVM\keelhost.d\ wins over HostVM\hostvm.d\).
    local legacySources, seenNames = {}, {}
    for _, legacyDir in ipairs({_dirCompany .. "\\HostVM\\keelhost.d", _dirCompany .. "\\HostVM\\hostvm.d"}) do
        if installx.FilePathExists(legacyDir) then
            local srcFiles, err = installx.FilePathListFiles(legacyDir)
            if srcFiles == nil then
                installx.LogPrint("Cannot enumerate legacy fragments in " .. legacyDir .. ": ", err)
                return failed(legacyDir)
            end
            table.sort(srcFiles)
            for _, name in ipairs(srcFiles) do
                if name:lower():match("%.xml$") and not seenNames[name:lower()] then
                    seenNames[name:lower()] = true
                    table.insert(legacySources, {name = name, src = legacyDir .. "\\" .. name, dst = directory .. "\\" .. name})
                end
            end
        end
    end

    if #legacySources > 0 or resumingMigration then
        if not resumingMigration and not installx.FilePathCreateDirectory(migrationPending) then
            return failed(migrationPending)
        end
        local migrated, disabled = 0, 0
        for _, entry in ipairs(legacySources) do
            if installx.FilePathExists(entry.dst) then
                -- An interrupted run already put this fragment in place, and the site may have
                -- edited it since: what the active copy says now decides, not the legacy source.
                -- It is disabled only when it names a vmtype no module provides; one that is valid
                -- or cannot be settled stays as it is.
                local missing = FindMissingFragmentVmTypes(entry.dst, installedVmTypes, hasModuleManifests, blockedVmTypes)
                if #missing > 0 then
                    local ok, disabledPath = DisableActiveFragmentFile(directory, entry.name)
                    if not ok then
                        installx.LogPrint("Legacy fragment disable interrupted at " .. entry.dst .. "; retry will resume")
                        return failed(disabledPath)
                    end
                    disabled = disabled + 1
                    installx.LogPrint("WARNING: disabled legacy fragment " .. entry.dst .. " -> " .. disabledPath
                                      .. " (missing module for vmtype: " .. table.concat(missing, ", ") .. ")")
                    RecordUniqueName(disabledNames, entry.name)
                    record(entry.name, "disabled", disabledPath, true)
                else
                    installx.LogPrint("Keep already migrated fragment: " .. entry.dst)
                    if not MigratePyScriptsForXml(entry.dst, true) then
                        return false
                    end
                    record(entry.name, "active")
                end
            else
                local missing = FindMissingFragmentVmTypes(entry.src, installedVmTypes, hasModuleManifests, blockedVmTypes)
                if #missing > 0 then
                    local disabledDst = directory .. "\\" .. entry.name .. ".disabled"
                    local created = false
                    if not installx.FilePathExists(disabledDst) then
                        local ok, copyErr = installx.FilePathCopy(entry.src, disabledDst, true)
                        if not ok and copyErr ~= 80 and copyErr ~= 183 then
                            if installx.FilePathExists(disabledDst) then installx.FilePathDelete(disabledDst) end
                            installx.LogPrint("Legacy fragment backup interrupted at " .. disabledDst .. "; retry will resume")
                            return failed(disabledDst)
                        end
                        created = ok and true or false
                    end
                    disabled = disabled + 1
                    installx.LogPrint("WARNING: disabled legacy fragment " .. entry.name .. " -> " .. entry.name
                                      .. ".disabled (missing module for vmtype: " .. table.concat(missing, ", ") .. ")")
                    RecordUniqueName(disabledNames, entry.name)
                    record(entry.name, "disabled", disabledDst, created, entry.src)
                else
                    local ok, copyErr = installx.FilePathCopy(entry.src, entry.dst, true)
                    if not ok and copyErr ~= 80 and copyErr ~= 183 then
                        if installx.FilePathExists(entry.dst) then installx.FilePathDelete(entry.dst) end
                        -- Retain migrationPending so a retry resumes and copies the remaining fragments.
                        installx.LogPrint("Legacy fragment migration interrupted at " .. entry.dst .. "; retry will resume")
                        return failed(entry.dst)
                    end
                    if ok then
                        migrated = migrated + 1
                        installx.LogPrint("Migrated legacy fragment: " .. entry.src .. " -> " .. entry.dst)
                        record(entry.name, "active")
                    end
                    if not MigratePyScriptsForXml(entry.dst, true) then
                        return false
                    end
                end
            end
        end
        if not MigrateCompanionScriptsFromDir(_dirCompany .. "\\HostVM", keelhostDir) then
            return false
        end
        if not installx.FilePathDelete(migrationPending) then
            return failed(migrationPending)
        end
        if #legacySources > 0 or hasExistingXml then
            installx.LogPrint("Completed legacy fragment migration into " .. directory .. " (" .. migrated
                              .. " copied, " .. disabled .. " disabled)")
            return finishSuccess()
        end
    end

    local siteNames = installx.HostVMSubvmNames(keelhostDir .. "\\keelhost.xml", false)
    if siteNames == nil then return failed("keelhost.xml") end
    local existing = {}
    for _, name in ipairs(siteNames) do existing[name] = true end
    table.sort(files)
    local selected, templateCount, planned = {}, 0, {}
    for _, name in ipairs(files) do
        if name:lower():match("^1%d%d%-.*%.xml%.template$") then
            templateCount = templateCount + 1
            local names = installx.HostVMSubvmNames(directory .. "\\" .. name, true)
            if names == nil or #names == 0 then return failed(name) end
            local overlaps = 0
            for _, vmname in ipairs(names) do
                if existing[vmname] then overlaps = overlaps + 1 end
            end
            if overlaps == #names then
                installx.LogPrint("Keep main-config declarations; skip template " .. name)
            elseif overlaps > 0 then
                -- Never drop the non-overlapping services or rewrite an operator's template.
                installx.LogPrint("Template partially conflicts with keelhost.xml: " .. name)
                return failed(name)
            else
                for _, vmname in ipairs(names) do
                    if planned[vmname] then return failed(name) end
                    planned[vmname] = true
                end
                table.insert(selected, name)
            end
        end
    end
    if templateCount == 0 then return failed(directory) end
    if #selected == 0 then return finishSuccess() end
    if not installx.FilePathCreateDirectory(pending) then return failed(pending) end
    local created = {}
    for _, name in ipairs(selected) do
        local destination = directory .. "\\" .. name:sub(1, -10)
        local ok, copyError = installx.FilePathCopy(directory .. "\\" .. name, destination, true)
        if not ok then
            -- CopyFile can leave a partial destination. Do not delete a concurrent writer's
            -- existing file when bFailIfExists reports ERROR_FILE_EXISTS/ALREADY_EXISTS.
            if copyError ~= 80 and copyError ~= 183 then
                table.insert(created, destination)
            end
            local clean = copyError ~= 80 and copyError ~= 183
            for _, path in ipairs(created) do
                if installx.FilePathExists(path) and not installx.FilePathDelete(path) then
                    clean = false
                    installx.LogPrint("KeelHost rollback could not delete " .. path)
                end
            end
            -- A raced-in XML is not ours to delete, but it must not make a retry
            -- accept this interrupted initialization as a complete site configuration.
            local remaining = installx.FilePathListFiles(directory)
            if remaining == nil then
                clean = false
            else
                for _, filename in ipairs(remaining) do
                    if filename:lower():match("%.xml$") then clean = false end
                end
            end
            if clean and not installx.FilePathDelete(pending) then
                installx.LogPrint("KeelHost rollback marker retained: " .. pending)
            end
            return failed(destination)
        end
        table.insert(created, destination)
    end
    if not installx.FilePathDelete(pending) then return failed(pending) end
    return finishSuccess()
end

-- The host service is started with other module search arguments than the scan of
-- InstallHostFragments read (ConfirmHostModuleScan): the modules are scanned again, and every
-- fragment that round decided on gets the state the new scan calls for. One the round disabled is
-- put back in place when the new scan finds its modules, or cannot settle it; one it left active is
-- disabled when the new scan finds a vmtype of it missing. Fragments the round did not decide on
-- (custom ones, ones disabled by an earlier setup) stay as they are. The disabled fragments of the
-- finish page follow. Returns true, or false and the path that could not be put back or disabled:
-- the fragments would no longer match the service's module search path, so setup fails.
-- `expectExe`: the executable the service may run (ConfirmHostModuleScan). A scan that finds it
-- registered to another one, or with an ImagePath that cannot be read, changes nothing, neither a
-- fragment nor what the last scan read (CollectInstalledHostVmTypes), and returns false, nil and
-- {imagePath = the ImagePath read}.
function ReconcileHostFragments(expectExe)
    local round = _hostFragmentRound
    if round == nil then
        return true
    end
    local vmtypes, complete, status, scanErrors, details = CollectInstalledHostVmTypes(round.keelhostDir, expectExe)
    if status == "identity_conflict" then
        installx.LogPrint("KeelHost module scan repeated: the ImagePath of the service (" .. tostring(details.imagePath)
                          .. ") does not run " .. tostring(expectExe) .. "; nothing of it kept, no fragment changed")
        return false, nil, {imagePath = details.imagePath}
    end
    local blocked = details and details.blocked or {}
    installx.LogPrint("KeelHost module scan repeated (" .. tostring(status) .. ")"
                      .. ((scanErrors and #scanErrors > 0) and (": " .. table.concat(scanErrors, "; ")) or ""))
    local names = {}
    for _, c in ipairs(round.candidates) do
        -- What the fragment says: its active file, else the copy it was disabled as, else its source.
        local source = c.active
        if c.state == "disabled" then
            source = c.created and c.disabled or c.src
        end
        local missing = FindMissingFragmentVmTypes(source, vmtypes, complete, blocked)
        local want = #missing > 0 and "disabled" or "active"
        if want ~= c.state then
            if want == "active" then
                local restored
                if c.created then
                    restored = MoveFragmentFile(c.disabled, c.active)
                else
                    restored = c.src ~= nil and installx.FilePathExists(c.src) and not installx.FilePathExists(c.active)
                               and installx.FilePathCopy(c.src, c.active, true) and true or false
                end
                if not restored then
                    installx.LogPrint("ERROR: cannot put fragment " .. c.active .. " back in place from "
                                      .. tostring(c.created and c.disabled or c.src))
                    return false, c.active
                end
                installx.LogPrint("Fragment " .. c.active .. " active again: the module search path the service is"
                                  .. " started with provides it (or it cannot be settled)")
                c.state, c.disabled, c.created = "active", nil, nil
                if not MigratePyScriptsForXml(c.active, true) then
                    return false, c.active
                end
            else
                local ok, disabledPath = DisableActiveFragmentFile(round.directory, c.name)
                if not ok then
                    return false, disabledPath
                end
                installx.LogPrint("WARNING: disabled fragment " .. c.active .. " -> " .. disabledPath
                                  .. " (missing module for vmtype: " .. table.concat(missing, ", ") .. ")")
                c.state, c.disabled, c.created = "disabled", disabledPath, true
            end
        end
        if c.state == "disabled" then
            RecordUniqueName(names, c.name)
        end
    end
    if round.notice then
        for index, existing in ipairs(_migrationNotices) do
            if existing == round.notice then
                table.remove(_migrationNotices, index)
                break
            end
        end
        round.notice = nil
    end
    _disabledFragmentNames = {}
    for _, name in ipairs(names) do
        RecordUniqueName(_disabledFragmentNames, name)
    end
    if #names > 0 then
        round.notice = string.format(_strResource.MIGRATION_NOTICE_DISABLED_FRAGMENTS, table.concat(names, ", "))
        AddMigrationNotice(round.notice)
    end
    return true
end

-- The module scan of InstallHostFragments read what the host service `svcName` is started with
-- (_hostModuleScanSnapshot), and the fragments it kept or disabled follow from that. PostSetup reads
-- it again before it configures and starts the service, whether the service runs the legacy
-- HostVM.exe or TaijiHost.exe already:
--   * the same, and settled: nothing to do;
--   * the same executable with other --module-dir arguments, another KEELHOST_MODULE_PATH, or one
--     read in another way (its ImagePath, the environment or keelhost.xml edited since the scan, a
--     value that could be read then and cannot now, set twice now, of another type, or the other
--     way round), or something that cannot be settled now at all: the modules are scanned again
--     and the fragments follow (ReconcileHostFragments), until a scan reads what the service has.
--     A scan that cannot settle it puts back every fragment the round disabled, and the finish
--     page follows;
--   * another executable: refused, the service is not the one scanned (nor is it started: the
--     restore refuses it as changed, RestorePausedServices);
--   * a registration gone since the scan, one the scan read running an executable PostSetup may
--     configure: what the service will be started with is known only once PostSetup has
--     registered it again (with the --module-dir arguments of the one that went,
--     _hostInheritedModuleScope). Nothing is settled before: PostSetup calls this again with
--     `registeredHere` once it has, and the service is compared, and the fragments follow, as
--     above, before it starts.
-- The executable the service may run is fixed before anything is read again, never taken from a
-- read made meanwhile nor from a scan repeated here: keelhostExe once PostSetup has registered the
-- service, and when the scan found it not registered (`service install` registers that); otherwise
-- the one the scan read (the one registered as this is called when the scan could not read it),
-- and only when it is TaijiHost.exe, or the legacy HostVM.exe of the legacy HostVM service, and the
-- one StopSelectedComponents paused (VerifiedHostExecutable). Every read compares the ImagePath
-- with it before anything else, one that compares equal to the scan included, and so does every
-- scan repeated here (ReconcileHostFragments). A service that runs another executable, or whose
-- ImagePath cannot be read, is not this setup's to configure or start: it is left as found at once
-- (HoldSelectedService: the restore does not start it either), nothing read of it is kept, and
-- setup fails. So is one the scan read running no executable it may configure (or none that can be
-- read, then or now): refused before anything is read again, whatever it is by now, also when its
-- registration is gone: nothing the scan read of it is carried over to one registered again.
-- What it accepts the service as is kept (_hostConfirmedRegistration: the executable verified first,
-- and everything read then), for PostSetup to read the service once more against it.
-- `registeredHere`: PostSetup has just registered the service (`service install`, then its
-- --module-dir arguments) and read its command line back. It must still be registered and run
-- keelhostExe; whatever else differs from the last scan (its ImagePath, its Environment, the system
-- environment, keelhost.xml) is scanned again. Otherwise a service that is not registered is taken
-- to be the one `service install` registers, "keelhostExe" daemon <name>.
-- Returns true, nil and whether the service was registered as read last (nil without a scan), or
-- false, the message and, when the service was left as found, true.
function ConfirmHostModuleScan(svcName, keelhostExe, registeredHere)
    _hostConfirmedRegistration = nil
    local snapshot = _hostModuleScanSnapshot
    if snapshot == nil then
        return true
    end
    local allowedExe, scannedText = keelhostExe, keelhostExe
    if not registeredHere and snapshot.exists then
        scannedText = snapshot.imagePath or "(ImagePath unreadable)"
        allowedExe = VerifiedHostExecutable(svcName, snapshot.exe or ServiceExecutable(svcName), keelhostExe)
    end
    local function leftAsFound(image)
        local shown = image or "(ImagePath unreadable)"
        local msg = allowedExe == nil
            and string.format(_strResource.SERVICE_IDENTITY_CHANGED, svcName, tostring(ImagePathExecutable(image) or shown))
            or string.format(_strResource.SERVICE_CHANGED_SINCE_SCAN, svcName, scannedText, shown)
        installx.LogPrint("ERROR: " .. msg)
        HoldSelectedService(svcName, msg)
        return false, msg, nil, true
    end
    -- The service accepted as `now`: kept for PostSetup, which reads it once more against it.
    local function accepted(now)
        _hostConfirmedRegistration = {name = svcName, exists = now.exists, exe = now.exists and allowedExe or nil,
                                      imagePath = now.imagePath, imageKind = now.imageKind, key = now.key,
                                      keelhostDir = snapshot.keelhostDir}
        return true, nil, now.exists
    end
    if allowedExe == nil then
        -- The scan read no executable this setup may configure (nor can one be read now): not the
        -- service scanned for this setup, whatever it is now, also when it is gone.
        local image = snapshot.imagePath
        if image == nil then
            image = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, "SYSTEM\\CurrentControlSet\\Services\\" .. svcName,
                                         "ImagePath")
        end
        return leftAsFound(image)
    end
    local rescanned = false
    for _ = 1, 3 do
        snapshot = _hostModuleScanSnapshot
        if snapshot == nil then
            return true
        end
        local now = ReadHostModuleScopeNow(svcName, snapshot.keelhostDir)
        if not now.exists and (registeredHere or snapshot.exists) then
            if registeredHere then
                local msg = string.format(_strResource.SERVICE_CHANGED_SINCE_SCAN, svcName, keelhostExe, "(not registered)")
                installx.LogPrint("ERROR: " .. msg)
                return false, msg
            end
            installx.LogPrint("WARNING: service " .. svcName .. " is no longer registered (" .. snapshot.states
                              .. " -> " .. now.states .. "): compared with the module scan once registered again")
            return accepted(now)
        end
        if now.exists and not SamePath(now.exe, allowedExe) then
            return leftAsFound(now.imagePath)
        end
        local same = now.key == snapshot.key
        if same and (rescanned or not now.unsettled) then
            return accepted(now)
        end
        if not same then
            installx.LogPrint("WARNING: service " .. svcName .. " is started with other module search arguments than"
                              .. " the module scan read (ImagePath " .. tostring(snapshot.imagePath) .. " -> "
                              .. tostring(now.imagePath) .. "; " .. snapshot.states .. " -> " .. now.states
                              .. "); scanning the modules again")
        else
            installx.LogPrint("WARNING: what service " .. svcName .. " is started with cannot be settled ("
                              .. now.states .. "); scanning the modules again")
        end
        local ok, badPath, conflict = ReconcileHostFragments(allowedExe)
        if conflict then
            return leftAsFound(conflict.imagePath)
        end
        if not ok then
            return false, string.format(_strResource.MODULE_SCOPE_RESCAN_FAILED, svcName, tostring(badPath))
        end
        rescanned = true
    end
    return false, string.format(_strResource.MODULE_ARGS_UNREADABLE, svcName,
                                "its ImagePath, Environment or keelhost.xml kept changing while setup read them")
end

-- Qt6Core.dll imports icuuc.dll, and the TaiJiMPC6\icuuc.dll in the package forwards every export to
-- icu.dll, which Windows only has from Windows 10 1903 on (not on Server 2016/2019). Where it is
-- missing TaiJiMPC.exe cannot start, so Common\icu's matching icu.dll and icuuc.dll go into TaiJiMPC6\.
-- Where Windows has icu.dll the client uses it, so a TaiJiMPC6\icu.dll is removed: icu.dll is not a
-- KnownDLL and a copy next to the exe would shadow the system one. The archive never carries it; it
-- is left by this fallback before an OS upgrade, or was put there by hand for an earlier version.
-- UnInstall.lua removes TaiJiMPC6\ with both. Returns false when a copy or that removal fails, after
-- showing the error.
local CSIDL_SYSTEM = 0x0025  -- not in install_base.lua's CSIDL table
function InstallIcuFallback()
    local systemDir = installx.FilePathGetSpecialLocation(CSIDL_SYSTEM)
    if systemDir ~= nil and installx.FilePathExists(systemDir .. "\\icu.dll") then
        local local_icu = _dirExeHomeDir .. "\\icu.dll"
        if installx.FilePathExists(local_icu) then
            -- FilePathDelete clears the read-only flag those hand-made copies tend to carry.
            if not installx.FilePathDelete(local_icu) then
                ErrorHint(_strResource.ICU_FAILED .. local_icu)
                return false
            end
            installx.LogPrint("Removed " .. local_icu .. ", which shadowed the system icu.dll")
        end
        installx.LogPrint("Use system ICU: " .. systemDir .. "\\icu.dll")
        return true
    end
    for _, name in ipairs({"icu.dll", "icuuc.dll"}) do
        local destination = _dirExeHomeDir .. "\\" .. name
        -- false: overwrite, so icuuc.dll from Win32.7z is replaced by the one that matches icu.dll.
        local ok, copyError = installx.FilePathCopy(_dirCompany .. "\\Common\\icu\\" .. name, destination, false)
        if ok then
            installx.LogPrint("No system icu.dll; deployed " .. destination)
        elseif installx.FilePathExists(destination) then
            -- E.g. a read-only icu.dll copied there by hand for an earlier version, which already worked.
            installx.LogPrint("Keep existing " .. destination .. ", copy failed: " .. tostring(copyError))
        else
            ErrorHint(_strResource.ICU_FAILED .. destination)
            return false
        end
    end
    return true
end

-- Files that earlier host archives carried and the current KeelHost.7z no longer does. Unzipping
-- over an earlier install leaves them behind, and some would be loaded ahead of their replacement:
-- zcepy.dll moved from modules\py\ to KeelHost\, next to zce.dll (ymwang78/KeelHost#81), and the
-- worker loading the py module searches the module's own directory first
-- (LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR), so the old copy, built for another zce.dll, would win.
-- Each file goes only once its replacement is there. Paths are relative to KeelHost\.
local STALE_KEELHOST_FILES = {
    {stale = "modules\\py\\zcepy.dll", replacement = "zcepy.dll"},
}
-- Legacy files/dirs forbidden inside KeelHost\ (TaijiHost.exe refuses to start with hostvm.xml or
-- hostvm.d, and old binaries/scripts must not linger).
local FORBIDDEN_KEELHOST_ENTRIES = {
    "HostVM.exe",
    "hostctrl.exe",
    "hostvm.xml",
    "hostvm.default.xml",
    "hostvm.d",
    "install_python_env.bat",
}
-- Legacy executables in HostVM\ removed after migrating to KeelHost\ so the old host cannot be
-- started alongside KeelHost (site configs/logs in HostVM\ stay intact as passive backup).
local LEGACY_HOSTVM_BINARIES = {
    "HostVM\\HostVM.exe",
    "HostVM\\hostctrl.exe",
}
-- Returns (true, logReason, shortKind, shortDetail) when another un-upgraded product or Python
-- script under _dirCompany still requires the legacy `pyhostvm` package in shared WinPy313.
local function HasLegacyPyHostVMConsumer()
    local legacyMpc5Exe = _dirCompany .. "\\HostVM5\\HostVM.exe"
    if installx.FilePathExists(legacyMpc5Exe) then
        return true, "un-upgraded HostVM5 binary " .. legacyMpc5Exe, "hostvm5", nil
    end
    local hostvm5SvcExe = ServiceExecutable("HostVM5")
    if hostvm5SvcExe ~= nil and SamePath(hostvm5SvcExe, legacyMpc5Exe) then
        return true, "un-upgraded HostVM5 service -> " .. hostvm5SvcExe, "hostvm5", nil
    end
    if #_pyhostvmMigratedScripts > 0 then
        local list = table.concat(_pyhostvmMigratedScripts, ", ")
        return true, "migrated scripts still import pyhostvm (" .. list .. ")", "migrated_scripts", list
    end
    if installx.FileReadText and installx.FilePathListFiles then
        for _, dir in ipairs({_dirCompany .. "\\TaijiHost6", _dirCompany .. "\\TaijiHost5", _dirCompany .. "\\HostVM5"}) do
            if installx.FilePathExists(dir) then
                local files = installx.FilePathListFiles(dir)
                if type(files) == "table" then
                    table.sort(files)
                    for _, name in ipairs(files) do
                        if name:lower():match("%.py$") then
                            local p = dir .. "\\" .. name
                            local body = installx.FileReadText(p)
                            if ScriptImportsPyHostVM(body) then
                                return true, "script " .. p .. " still imports pyhostvm", "script", name
                            end
                        end
                    end
                end
            end
        end
    end
    return false, nil, nil, nil
end

-- Removes legacy pyhostvm package and metadata (pyhostvm/, pyhostvm*.dist-info, pyhostvm*.egg-info,
-- pyhostvm.py, pyhostvm*.pth, pyhostvm*.egg-link) from shared WinPy313 site-packages ONLY when no
-- coexisting un-upgraded product (e.g. legacy HostVM5) or migrated script still needs pyhostvm.
local function CleanupLegacyPyHostVMInSitePackages()
    local sitePkgs = _dirCompany .. "\\WinPy313\\python\\Lib\\site-packages"
    local targets, seen = {}, {}
    local function addTarget(path)
        local key = NormalizePath(path):lower()
        if not seen[key] and installx.FilePathExists(path) then
            seen[key] = true
            table.insert(targets, path)
        end
    end
    addTarget(sitePkgs .. "\\pyhostvm")
    addTarget(sitePkgs .. "\\pyhostvm.py")
    if installx.FilePathListDirs then
        local dirs = installx.FilePathListDirs(sitePkgs)
        if type(dirs) == "table" then
            table.sort(dirs)
            for _, name in ipairs(dirs) do
                local low = name:lower()
                if low == "pyhostvm"
                   or low:match("^pyhostvm[%._%-].*%.dist%-info$")
                   or low:match("^pyhostvm[%._%-].*%.egg%-info$") then
                    addTarget(sitePkgs .. "\\" .. name)
                end
            end
        end
    end
    if installx.FilePathListFiles then
        local files = installx.FilePathListFiles(sitePkgs)
        if type(files) == "table" then
            table.sort(files)
            for _, name in ipairs(files) do
                local low = name:lower()
                if low == "pyhostvm.py"
                   or low:match("^pyhostvm.*%.pth$")
                   or low:match("^pyhostvm.*%.egg%-link$") then
                    addTarget(sitePkgs .. "\\" .. name)
                end
            end
        end
    end
    if #targets == 0 then
        return true
    end
    local keep, logReason, shortKind, shortDetail = HasLegacyPyHostVMConsumer()
    if keep then
        installx.LogPrint("Keep legacy pyhostvm in shared WinPy313 (coexistence): " .. tostring(logReason))
        _keptPyHostVMInfo = {kind = shortKind, detail = shortDetail, logReason = logReason}
        return true
    end
    for _, path in ipairs(targets) do
        if not installx.FilePathDelete(path) then
            return false, _strResource.KEELHOST_STALE_FAILED .. path
        end
        installx.LogPrint("Removed legacy pyhostvm entry from WinPy313: " .. path)
    end
    return true
end

-- Run after KeelHost.7z was unzipped and configs migrated, before the host service starts. Returns
-- false when one of them cannot be deleted, after showing the error. When cleanWinPy is false
-- (Common.WinPy313 was not selected in this run), site-packages cleanup in WinPy313\ is deferred so
-- unselected component directories are never modified.
-- Removes the legacy executables in HostVM\ (LEGACY_HOSTVM_BINARIES) and, when `cleanWinPy` is not
-- false, the legacy pyhostvm in WinPy313 (CleanupLegacyPyHostVMInSitePackages). PostSetup does this
-- only once the host service runs TaijiHost.exe: until then the paused HostVM service may have to
-- be started again from its old command line. Returns true, or false and the message.
function RemoveLegacyHostFiles(cleanWinPy)
    for _, rel in ipairs(LEGACY_HOSTVM_BINARIES) do
        local path = _dirCompany .. "\\" .. rel
        if installx.FilePathExists(path) then
            if not installx.FilePathDelete(path) then
                return false, _strResource.KEELHOST_STALE_FAILED .. path
            end
            installx.LogPrint("Removed legacy executable after migration to KeelHost: " .. path)
        end
    end
    -- Clean legacy pyhostvm in shared WinPy313 only when WinPy313 is part of this run (or called
    -- directly without argument in unit tests) and no coexisting consumer remains.
    if cleanWinPy ~= false then
        return CleanupLegacyPyHostVMInSitePackages()
    end
    return true
end

-- Whether one of the legacy executables RemoveLegacyHostFiles removes (LEGACY_HOSTVM_BINARIES) is
-- still there: the host service set up again is then confirmed running TaijiHost.exe before they go.
local function LegacyHostBinariesPresent()
    for _, rel in ipairs(LEGACY_HOSTVM_BINARIES) do
        if installx.FilePathExists(_dirCompany .. "\\" .. rel) then
            return true
        end
    end
    return false
end

-- `keepLegacy`: leave what RemoveLegacyHostFiles removes for PostSetup to remove later.
function RemoveStaleHostFiles(cleanWinPy, keepLegacy)
    local keelhostDir = _dirCompany .. "\\TaijiHost6\\"
    for _, file in ipairs(STALE_KEELHOST_FILES) do
        local path = keelhostDir .. file.stale
        if installx.FilePathExists(path) then
            if not installx.FilePathExists(keelhostDir .. file.replacement) then
                installx.LogPrint("Keep " .. path .. ": this KeelHost has no " .. keelhostDir .. file.replacement)
            elseif not installx.FilePathDelete(path) then
                ErrorHint(_strResource.KEELHOST_STALE_FAILED .. path)
                return false
            else
                installx.LogPrint("Removed " .. path .. ", left by an earlier KeelHost")
            end
        end
    end
    for _, entry in ipairs(FORBIDDEN_KEELHOST_ENTRIES) do
        local path = keelhostDir .. entry
        if installx.FilePathExists(path) then
            local lowerEntry = entry:lower()
            if lowerEntry == "hostvm.xml" or lowerEntry == "hostvm.d" then
                if not MoveToLegacyBackup(path, _dirCompany .. "\\TaijiHost6", entry) then
                    ErrorHint(_strResource.KEELHOST_STALE_FAILED .. path)
                    return false
                end
            else
                if not installx.FilePathDelete(path) then
                    ErrorHint(_strResource.KEELHOST_STALE_FAILED .. path)
                    return false
                end
                installx.LogPrint("Removed forbidden legacy entry from KeelHost: " .. path)
            end
        end
    end
    if keepLegacy then
        return true
    end
    local removed, removeErr = RemoveLegacyHostFiles(cleanWinPy)
    if not removed then
        ErrorHint(removeErr)
    end
    return removed
end

-- OPC core components come in two Graybox packages, one per bitness, and each carries what the
-- other lacks:
--   x86: OpcEnum.exe (the OPC server browser, which only exists as 32-bit) and the 32-bit
--        proxy/stubs. Needed by the 32-bit DA server TaiJiPYSim\opcserver_win_i386,
--        and by every client that browses servers through OpcEnum.
--   x64: the 64-bit proxy/stubs only. Needed by KeelHost's DA client (libidh, x64) to talk to DA
--        servers and to the 32-bit OpcEnum.
-- Each package is checked on its own, so a machine where other OPC software already installed the
-- 32-bit half still gets the 64-bit half.
local OPC_IID_IOPCSERVER = "{39C13A4D-011E-11D0-9675-0020AFD8ADB3}"       -- proxy/stub in opcproxy.dll
local OPC_IID_IOPCSERVERLIST = "{13486D50-4821-11D2-A494-3CB306C10000}"   -- proxy/stub in opccomn_ps.dll
local OPC_CLSID_OPCSERVERLIST = "{13486D51-4821-11D2-A494-3CB306C10000}"  -- OpcEnum.exe

-- Default value of an HKCR key, or nil. Not RegGetValue(root, path, ""): that only reports that the
-- key exists, which an empty leftover key passes too.
local function RegDefault(path)
    local value = installx.RegGetDefaultValue(HRootKey.HKEY_CLASSES_ROOT, path)
    if value == nil or value == "" then
        return nil
    end
    return tostring(value)
end

-- True when the file a COM server registration points at exists. LocalServer32 may be quoted and
-- carry arguments. In the 32-bit view ("WOW6432Node\\") System32 means SysWOW64, which is where a
-- 32-bit process gets redirected; this installer is 64-bit and is not.
local function ComServerFileExists(view, serverPath)
    if serverPath == nil then
        return false
    end
    local path = serverPath:match('^"([^"]+)"') or serverPath
    if view ~= "" then
        local first, last = path:lower():find("\\system32\\", 1, true)
        if first then
            path = path:sub(1, first) .. "SysWOW64" .. path:sub(last)
        end
    end
    return installx.FilePathExists(path)
end

-- True when COM in the given registry view ("" or "WOW6432Node\\") can marshal the interface: it
-- names a proxy/stub class, and that class's DLL is on disk.
local function OpcProxyUsable(view, iid)
    local proxyClsid = RegDefault(view .. "Interface\\" .. iid .. "\\ProxyStubClsid32")
    if proxyClsid == nil then
        return false
    end
    return ComServerFileExists(view, RegDefault(view .. "CLSID\\" .. proxyClsid .. "\\InprocServer32"))
end

local function OpcProxiesUsable(view)
    return OpcProxyUsable(view, OPC_IID_IOPCSERVER) and OpcProxyUsable(view, OPC_IID_IOPCSERVERLIST)
end

-- OpcEnum is only ever registered in the 32-bit view.
local function OpcEnumUsable()
    local view = "WOW6432Node\\"
    return ComServerFileExists(view, RegDefault(view .. "CLSID\\" .. OPC_CLSID_OPCSERVERLIST .. "\\LocalServer32"))
end

-- wantX86 / wantX64: whether the selected components need that half; nil means yes.
function InstallOpcCoreComponents(wantX86, wantX64)
    local opcDir = _dirCompany .. "\\Common\\opc\\"
    if wantX86 == false then
        installx.LogPrint("Skip OPC core components x86, no selected component needs them")
    elseif OpcProxiesUsable("WOW6432Node\\") and OpcEnumUsable() then
        installx.LogPrint("Skip OPC core components x86, already registered")
    else
        installx.ProcessExecute("\"" .. opcDir .. "GBDA_Install_Prereq_x86.msi\" /quiet")
    end
    if wantX64 == false then
        installx.LogPrint("Skip OPC core components x64, no selected component needs them")
    elseif OpcProxiesUsable("") then
        installx.LogPrint("Skip OPC core components x64, already registered")
    else
        installx.ProcessExecute("\"" .. opcDir .. "GBDA_Install_Prereq_x64.msi\" /quiet")
    end
end

-- Version of the bundled Common\hasp\haspdinst.exe; change it together with that file. The
-- Envelope-protected tjonlinelib DLLs need at least this Sentinel LDK run-time.
local HASP_RUNTIME_VERSION = "10.33"

-- Numeric fields of a dotted version ("10.31" -> {10, 31}), or nil when the value is not one.
local function ParseVersion(text)
    if type(text) ~= "string" then
        return nil
    end
    local fields = {}
    for field in (text .. "."):gmatch("([^.]*)%.") do
        if not field:match("^%d+$") then
            return nil
        end
        table.insert(fields, tonumber(field))
    end
    return fields
end

-- True when dotted version `version` is older than `minimum`, compared field by field as numbers
-- (as strings, "10.31" < "8.31" and "9.12" > "10.33"). Missing trailing fields count as 0. A value
-- that is not a dotted version, nil included, counts as older.
local function VersionOlderThan(version, minimum)
    local have, want = ParseVersion(version), ParseVersion(minimum)
    if have == nil then
        return true
    end
    for i = 1, math.max(#have, #want) do
        local a, b = have[i] or 0, want[i] or 0
        if a ~= b then
            return a < b
        end
    end
    return false
end

-- The Sentinel run-time this machine has, nil or "" when it has none.
local function InstalledHaspRuntime()
    return installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, "SOFTWARE\\Aladdin Knowledge Systems\\HASP\\Driver\\Installer", "DrvPkgVersion")
end

-- Older packages without the identification archive may lack the driver installer.
-- Runs haspdinst unless the installed run-time is already HASP_RUNTIME_VERSION or newer. Treating an
-- unreadable version as too old is safe: haspdinst itself does not downgrade a newer run-time.
function InstallHaspRuntime()
    local installer = _dirCompany .. "\\Common\\hasp\\haspdinst.exe"
    if not installx.FilePathExists(installer) then
        installx.LogPrint("Skip Sentinel run-time, installer missing: " .. installer)
        return
    end
    local installed = InstalledHaspRuntime()
    if not VersionOlderThan(installed, HASP_RUNTIME_VERSION) then
        installx.LogPrint("Skip Sentinel run-time, " .. installed .. " already installed")
        return
    end
    installx.ProcessExecute("\"" .. installer .. "\" -install -nomsg")
    -- Other protected software shares this run-time. The uninstaller removes it only when this value
    -- says that setup put it on a machine that had none. When haspdinst failed there is still no
    -- version: another program may install the run-time later, and it must stay then.
    local now = InstalledHaspRuntime()
    if VersionOlderThan(now, HASP_RUNTIME_VERSION) then
        installx.LogPrint("Sentinel run-time not installed, version after haspdinst: " .. tostring(now))
    end
    if (installed == nil or installed == "") and now ~= nil and now ~= "" then
        installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl\\TaiJiMPC6", "HaspRuntime", HASP_RUNTIME_VERSION)
    end
end

-- The x64 VC++ runtime this machine has, as "major.minor.build", or nil when it has none or the
-- version cannot be read.
local VC_RUNTIME_KEY = "SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"
function InstalledVcRuntime(arch)
    local key = VC_RUNTIME_KEY
    if arch == "x86" then
        key = "SOFTWARE\\WOW6432Node\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x86"
    end
    local function value(name)
        return tonumber(installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, key, name))
    end
    if value("Installed") ~= 1 then
        return nil
    end
    local major, minor, build = value("Major"), value("Minor"), value("Bld")
    if major == nil or minor == nil or build == nil then
        return nil
    end
    return string.format("%d.%d.%d", major, minor, build)
end

-- Runs the bundled vc_redist.x64.exe unless the installed runtime is already VC_REDIST_VERSION or
-- newer. Checking only that some runtime is installed let older ones through, and with one older
-- than 14.40 the programs fail to start (0xc0000142): their DLLs lock a std::mutex while loading,
-- which such a runtime cannot do. vc_redist itself does not downgrade a newer runtime.
-- Returns false, after telling the user, when the runtime is still too old afterwards: neither the
-- client nor KeelHost would start.
function InstallVcRuntime(arch)
    arch = arch or "x64"
    -- The registry keeps three fields, the redist's file version four.
    local required = VC_REDIST_VERSION:match("^(%d+%.%d+%.%d+)") or VC_REDIST_VERSION
    local installed = InstalledVcRuntime(arch)
    if installed ~= nil and not VersionOlderThan(installed, required) then
        installx.LogPrint("Skip VC++ runtime, " .. installed .. " already installed")
        return true
    end
    local redist = _dirCompany .. "\\Common\\vcredist\\vc_redist." .. arch .. ".exe"
    installx.LogPrint("Install VC++ runtime " .. VC_REDIST_VERSION .. ", installed " .. tostring(installed))
    installx.ProcessExecute("\"" .. redist .. "\" /install /quiet /norestart", true, 300)
    installed = InstalledVcRuntime(arch)
    if installed == nil or VersionOlderThan(installed, required) then
        ErrorHint(string.format(_strResource.VC_RUNTIME_OLD, installed or _strResource.VC_RUNTIME_NONE,
                                required, redist))
        return false
    end
    return true
end

local function Progress(percent)
	installx.DuiProgress("installprogress", percent, _strResource.LOADING  .. " " .. percent .. "%" )
end

local function SetBothViews(path, name, value)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\" .. path, name, value)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node\\" .. path, name, value)
end

-- PythonEnv names the WinPy313 python that KeelHost's tools and the .py launchers of the data
-- collector and pySim load python3.dll from.
function WritePythonEnv()
    if not ComponentPresent("Common.WinPy313") then
        return
    end
    local pythonDir = _dirCompany .. "\\WinPy313\\python"
    SetBothViews("TaijiControl\\PythonEnv", "InstallPath", pythonDir)
    SetBothViews("TaijiControl\\PythonEnv", "PythonPath", pythonDir)
    SetBothViews("TaijiControl\\PythonEnv", "Version", "3.13")
end

-- Approximates rendered horizontal width in ASCII display columns (ASCII = 1 unit, multi-byte
-- UTF-8 CJK/fullwidth = 2 units) so completion-page banners stay strictly within errortiplab (540x46).
local MAX_COMPLETION_BANNER_UNITS = 152

function DisplayWidthUnits(text)
    if type(text) ~= "string" then return 0 end
    local units = 0
    local i, n = 1, #text
    while i <= n do
        local b = text:byte(i)
        if b < 0x80 then
            units = units + 1
            i = i + 1
        elseif b >= 0xC0 and b < 0xE0 then
            units = units + 2
            i = i + 2
        elseif b >= 0xE0 and b < 0xF0 then
            units = units + 2
            i = i + 3
        elseif b >= 0xF0 then
            units = units + 2
            i = i + 4
        else
            units = units + 1
            i = i + 1
        end
    end
    return units
end

local function TruncateDisplayWidth(text, maxUnits)
    if DisplayWidthUnits(text) <= maxUnits then
        return text
    end
    local limit = math.max(0, maxUnits - 3)
    local out = {}
    local units = 0
    local i, n = 1, #text
    while i <= n do
        local b = text:byte(i)
        local step, w = 1, 1
        if b >= 0xC0 and b < 0xE0 then
            step, w = 2, 2
        elseif b >= 0xE0 and b < 0xF0 then
            step, w = 3, 2
        elseif b >= 0xF0 then
            step, w = 4, 2
        end
        if units + w > limit then
            break
        end
        table.insert(out, text:sub(i, math.min(n, i + step - 1)))
        units = units + w
        i = i + step
    end
    return table.concat(out) .. "..."
end

-- Formats the completion-page migration notice: keeps the visible errortiplab (540x46) strictly
-- bounded using per-category counts/concise summaries so nothing is clipped in Chinese or English,
-- while preserving complete filename lists and technical detail in the tooltip and install log.
local function BuildCompletionMigrationNotice()
    local tooltipDetails = {}
    local pyPrefix = _strResource.MIGRATION_NOTICE_PYHOSTVM:match("^(.-)%%s") or ""
    local disabledPrefix = _strResource.MIGRATION_NOTICE_DISABLED_FRAGMENTS:match("^(.-)%%s") or ""
    local missingPrefix = _strResource.MIGRATION_NOTICE_MISSING_SCRIPT:match("^(.-)%%s") or ""

    if #_pyhostvmMigratedScripts > 0 and _keptPyHostVMInfo ~= nil then
        local scriptsList = table.concat(_pyhostvmMigratedScripts, ", ")
        local merged = string.format(_strResource.MIGRATION_NOTICE_PYHOSTVM_AND_KEPT, scriptsList)
        local replaced = false
        for idx, existing in ipairs(_migrationNotices) do
            if pyPrefix ~= "" and existing:sub(1, #pyPrefix) == pyPrefix then
                _migrationNotices[idx] = merged
                replaced = true
                break
            end
        end
        if not replaced then
            AddMigrationNotice(merged)
        end
        for _, existing in ipairs(_migrationNotices) do
            if existing == merged then
                table.insert(tooltipDetails, merged .. " [" .. tostring(_keptPyHostVMInfo.logReason) .. "]")
            else
                table.insert(tooltipDetails, existing)
            end
        end
    elseif #_pyhostvmMigratedScripts == 0 and _keptPyHostVMInfo ~= nil then
        for _, existing in ipairs(_migrationNotices) do
            table.insert(tooltipDetails, existing)
        end
        local localizedReason
        if _keptPyHostVMInfo.kind == "hostvm5" then
            localizedReason = _strResource.MIGRATION_NOTICE_KEPT_HOSTVM5
        elseif _keptPyHostVMInfo.detail then
            localizedReason = string.format(_strResource.MIGRATION_NOTICE_KEPT_SCRIPT, tostring(_keptPyHostVMInfo.detail))
        else
            localizedReason = _strResource.MIGRATION_NOTICE_KEPT_HOSTVM5
        end
        local msg = string.format(_strResource.MIGRATION_NOTICE_KEPT_PYHOSTVM, localizedReason)
        AddMigrationNotice(msg)
        table.insert(tooltipDetails, msg .. " [" .. tostring(_keptPyHostVMInfo.logReason) .. "]")
    else
        for _, existing in ipairs(_migrationNotices) do
            table.insert(tooltipDetails, existing)
        end
    end

    if #_migrationNotices == 0 and #_disabledFragmentNames == 0 and #_missingPyScripts == 0 then
        return nil, nil
    end

    local hasDisabled = #_disabledFragmentNames > 0
    local hasPyOrKept = (#_pyhostvmMigratedScripts > 0) or (_keptPyHostVMInfo ~= nil)
    local hasMissing = #_missingPyScripts > 0
    local categoryCount = (hasDisabled and 1 or 0) + (hasPyOrKept and 1 or 0) + (hasMissing and 1 or 0)
    local multiCategory = categoryCount > 1

    local bannerParts = {}
    local summarized = false

    if hasDisabled then
        table.insert(bannerParts, string.format(_strResource.MIGRATION_NOTICE_DISABLED_FRAGMENTS_SHORT,
                                                #_disabledFragmentNames))
        summarized = true
    end

    if #_pyhostvmMigratedScripts > 0 then
        if not multiCategory and #_pyhostvmMigratedScripts == 1
           and DisplayWidthUnits(_pyhostvmMigratedScripts[1]) <= 24 then
            if _keptPyHostVMInfo ~= nil then
                table.insert(bannerParts, string.format(_strResource.MIGRATION_NOTICE_PYHOSTVM_AND_KEPT,
                                                        _pyhostvmMigratedScripts[1]))
            else
                table.insert(bannerParts, string.format(_strResource.MIGRATION_NOTICE_PYHOSTVM,
                                                        _pyhostvmMigratedScripts[1]))
            end
        else
            if _keptPyHostVMInfo ~= nil then
                table.insert(bannerParts, string.format(_strResource.MIGRATION_NOTICE_PYHOSTVM_AND_KEPT_SHORT,
                                                        #_pyhostvmMigratedScripts))
            else
                table.insert(bannerParts, string.format(_strResource.MIGRATION_NOTICE_PYHOSTVM_SHORT,
                                                        #_pyhostvmMigratedScripts))
            end
            summarized = true
        end
    elseif _keptPyHostVMInfo ~= nil then
        if not multiCategory and (_keptPyHostVMInfo.kind == "hostvm5"
           or (_keptPyHostVMInfo.detail and DisplayWidthUnits(tostring(_keptPyHostVMInfo.detail)) <= 24)) then
            local localizedReason
            if _keptPyHostVMInfo.kind == "hostvm5" then
                localizedReason = _strResource.MIGRATION_NOTICE_KEPT_HOSTVM5
            else
                localizedReason = string.format(_strResource.MIGRATION_NOTICE_KEPT_SCRIPT,
                                                tostring(_keptPyHostVMInfo.detail))
            end
            table.insert(bannerParts, string.format(_strResource.MIGRATION_NOTICE_KEPT_PYHOSTVM, localizedReason))
        else
            local shortReason = (_keptPyHostVMInfo.kind == "hostvm5")
                and _strResource.MIGRATION_NOTICE_KEPT_HOSTVM5
                or _strResource.MIGRATION_NOTICE_KEPT_SCRIPT_SHORT
            table.insert(bannerParts, string.format(_strResource.MIGRATION_NOTICE_KEPT_PYHOSTVM_SHORT, shortReason))
            summarized = true
        end
    end

    if hasMissing then
        table.insert(bannerParts, string.format(_strResource.MIGRATION_NOTICE_MISSING_SCRIPT_SHORT,
                                                #_missingPyScripts))
        summarized = true
    end

    -- Preserve any unstructured notice not belonging to the three structured categories above.
    local pyAndKeptPrefix = _strResource.MIGRATION_NOTICE_PYHOSTVM_AND_KEPT:match("^(.-)%%s") or ""
    local keptPrefix = _strResource.MIGRATION_NOTICE_KEPT_PYHOSTVM:match("^(.-)%%s") or ""
    for _, existing in ipairs(_migrationNotices) do
        local isStructured =
            (hasDisabled and disabledPrefix ~= "" and existing:sub(1, #disabledPrefix) == disabledPrefix)
            or (hasMissing and missingPrefix ~= "" and existing:sub(1, #missingPrefix) == missingPrefix)
            or (hasPyOrKept and ((pyPrefix ~= "" and existing:sub(1, #pyPrefix) == pyPrefix)
                                 or (pyAndKeptPrefix ~= "" and existing:sub(1, #pyAndKeptPrefix) == pyAndKeptPrefix)
                                 or (keptPrefix ~= "" and existing:sub(1, #keptPrefix) == keptPrefix)))
        if not isStructured then
            table.insert(bannerParts, existing)
        end
    end

    local banner = table.concat(bannerParts, _strResource.HINT_SEP)
    if summarized and _strResource.MIGRATION_NOTICE_SEE_DETAILS then
        local withHint = banner .. _strResource.HINT_SEP .. _strResource.MIGRATION_NOTICE_SEE_DETAILS
        if DisplayWidthUnits(withHint) <= MAX_COMPLETION_BANNER_UNITS then
            banner = withHint
        end
    end
    banner = TruncateDisplayWidth(banner, MAX_COMPLETION_BANNER_UNITS)

    local fullTooltip = #tooltipDetails > 0 and table.concat(tooltipDetails, "\n")
        or table.concat(_migrationNotices, "\n")
    return banner, fullTooltip
end

-- Returning false tells the installer that setup did not complete: it shows the failure and
-- enables the close button instead of moving on to the finish page. Every step belongs to a
-- selected component; nothing of a component that was not selected is touched. Any paused
-- coexisting services are always restored before returning, on both success and failure.
local function RunPostSetupBody()

    _migrationNotices = {}
    _disabledFragmentNames = {}
    _missingPyScripts = {}
    _pyhostvmMigratedScripts = {}
    _keptPyHostVMInfo = nil
    _hostServiceModuleScope = nil
    _hostModuleScanSnapshot = nil
    _hostInheritedModuleScope = nil
    _hostConfirmedRegistration = nil
    _hostFragmentRound = nil

    AllowDataClientWrites(_dirCompany)

    local keelhost = ComponentSelected("TaijiMPC.KeelHost")
    local client = ComponentSelected("TaijiMPC.TaijiMPC6")
    local winpy = ComponentSelected("Common.WinPy313")

    -- Persist the handoff before SCM registration. A process exit or failed deletion must
    -- never make an incomplete default command line authoritative on the next module scan.
    local previousImages = {}
    local pendingName = "PendingTaijiHost6Source"
    local hklm = HRootKey.HKEY_LOCAL_MACHINE
    local function RegistrationRemoved(key)
        local result, _, stage = ReadMachineRegistry(key, "ImagePath")
        return result == "missing" and stage == "key"
    end
    local function ClearPending()
        installx.RegDeleteValue(hklm, COMPONENTS_KEY, pendingName)
        return ReadMachineRegistry(COMPONENTS_KEY, pendingName) == "missing"
    end
    if keelhost and ActiveHostServiceName() == "TaijiHost6" then
        local status, pending, kind = ReadMachineRegistry(COMPONENTS_KEY, pendingName)
        if status == "error" or (status == "ok" and (kind ~= "sz" or type(pending) ~= "string")) then
            ErrorHint("Cannot read the TaijiHost6 migration marker. Verify registry access and retry setup.")
            return false
        end
        if status == "ok" then
            if (pending ~= "KeelHost" and pending ~= "HostVM") or not ServiceBelongsToInstallRoot(pending) then
                ErrorHint("Cannot confirm the source of the interrupted TaijiHost6 migration.")
                return false
            end
            local key = "SYSTEM\\CurrentControlSet\\Services\\TaijiHost6"
            local targetStatus, image, detail = ReadMachineRegistry(key, "ImagePath")
            if targetStatus == "error" or (targetStatus == "missing" and detail ~= "key")
                or (targetStatus == "ok" and type(image) ~= "string") then
                ErrorHint("Cannot verify the incomplete TaijiHost6 registration. Retry setup.")
                return false
            end
            if targetStatus == "ok" then
                local exe = _dirCompany .. "\\TaijiHost6\\TaijiHost.exe"
                local args = image and SplitWindowsCommandLine(image)
                local prior = ReadHostServiceModuleScope(pending, installx.LogPrint)
                local dirs, _, fragments = ExtractServiceModuleArgs(prior.imagePath)
                local expected = dirs and HostServiceCommandLine(exe, "TaijiHost6", dirs, fragments)
                local default = args and #args == 3 and args[2] == "daemon" and args[3]:lower() == "taijihost6"
                if not ServiceBelongsToInstallRoot("TaijiHost6") or (not default and image ~= expected)
                    or QueryServiceState("TaijiHost6") ~= "stopped"
                    or installx.RegGetValue(hklm, key, "ImagePath") ~= image
                    or not installx.ProcessExecute("sc.exe delete TaijiHost6", true, 30)
                    or not RegistrationRemoved(key) then
                    ErrorHint("Incomplete TaijiHost6 registration. Check the stopped service and retry setup.")
                    return false
                end
            end
            if not ClearPending() then ErrorHint("Cannot clear TaijiHost6 migration marker.") return false end
        end
        for _, old in ipairs({"KeelHost", "HostVM"}) do
            local status, image, kind = ReadMachineRegistry("SYSTEM\\CurrentControlSet\\Services\\" .. old, "ImagePath")
            if status == "ok" and (kind == "sz" or kind == "expand_sz") and ImagePathExecutable(image) then
                if OwnsHostExecutable(old, ImagePathExecutable(image)) then
                    if not ServiceBelongsToInstallRoot(old) then
                        ErrorHint("Cannot confirm service ownership: " .. old)
                        return false
                    end
                    previousImages[old] = image
                    if QueryServiceState(old) == "running" then
                        local ok, err = PauseHostService(true, old)
                        if not ok then ErrorHint(err) return false end
                    end
                end
            elseif status ~= "missing" or kind ~= "key" then
                ErrorHint("Cannot verify the legacy service registration: " .. old)
                return false
            end
        end
    end

    -- Without keelhost.xml the host service cannot start, and a stale DLL or legacy hostvm.xml/d
    -- would break or block KeelHost. Checking them first means a failure stops before any runtime,
    -- service, registry or shortcut is touched.
    -- The legacy HostVM executables stay until the host service runs TaijiHost.exe (below).
    if keelhost and (not InstallHostConfig() or not InstallHostFragments()
                     or not RemoveStaleHostFiles(winpy, true)) then
        return false
    end
    -- A fresh install has keelhost.xml only now; its projects directories are secured before the
    -- service first starts and creates them.
    if keelhost and not _projectsSecured then
        local secured, problem, code = SecureHostProjects()
        if not secured then
            ErrorHint(string.format(_strResource.UNSAFE_PATH, tostring(problem), tostring(code)))
            return false
        end
    end
    -- Likewise for the client, which cannot start without ICU.
    if client and not InstallIcuFallback() then
        return false
    end

	Progress(94)
    if not InstallVcRuntime() or not InstallVcRuntime("x86") then
        return false
    end

	Progress(95)
    -- x86: the 32-bit DA server, and OpcEnum, which KeelHost's libidh also activates to browse the
    -- local DA servers; x64: KeelHost's DA client.
    InstallOpcCoreComponents(ComponentSelected("TaijiSim.PYSim") or keelhost, keelhost)

	Progress(96)
    -- TaijiHost6 also needs the run-time when the identification archive is absent.
    if ComponentSelected("Common.Ident") or keelhost then
        InstallHaspRuntime()
    end

    -- Registry before the services and scripts below: the data collector and pySim find
    -- python3.dll through PythonEnv when they start.
    SetBothViews("TaijiControl", "InstallPath", _dirCompany)
    SetBothViews("TaijiControl\\TaiJiMPC6", "Version", _VERSION)
    if ComponentPresent("TaijiMPC.TaijiMPC6") then
        SetBothViews("TaijiControl\\TaiJiMPC6", "APPPath", _dirExeFullPath)
    end
    WritePythonEnv()
    for _, item in ipairs(_order) do
        if _selected[item.key] then
            installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, COMPONENTS_KEY, item.key, _VERSION)
        end
    end
    if keelhost then
        installx.RegDeleteValue(HRootKey.HKEY_LOCAL_MACHINE, COMPONENTS_KEY, "TaijiMPC.HostVM")
    end

    -- A service name taken by another installation since PrepareInstall checked it: the other
    -- services, the host included, are still set up, then the setup fails with the conflict
    -- rather than report this one ready.
    local serviceConflicts = {}
    for _, key in ipairs({"DataService.Svr", "DataService.Client", "TaijiSim.PYSim"}) do
        local serviceOk, conflict = SetupComponentService(key, 30)
        if not serviceOk then
            table.insert(serviceConflicts, conflict)
        end
    end
    -- From here on a failure first restores every service still recorded as stopped (the ones
    -- not set up again above or below, the host included), then reports the conflicts, the
    -- failure and what could not be restored at once: ErrorHint shows only its last message.
    local function FailServices(message)
        _postSetupRestoreDone = true
        local restoredOk, restoreErr = RestorePausedServices()
        local parts = {}
        for _, conflict in ipairs(serviceConflicts) do
            table.insert(parts, conflict)
        end
        if message then
            table.insert(parts, message)
        end
        if not restoredOk and restoreErr then
            table.insert(parts, restoreErr)
        end
        ErrorHint(table.concat(parts, _strResource.HINT_SEP))
        return false
    end

	Progress(97)
    if client then
        local desktopDir = installx.FilePathGetSpecialLocation(CSIDL.COMMON_DESKTOPDIRECTORY)
        installx.FilePathCreateShortCut(desktopDir .. "\\TaiJiMPC6.lnk", _dirExeFullPath, _dirExeHomeDir, "TaiJiMPC6")

        local startMenuDir = installx.FilePathGetSpecialLocation(CSIDL.COMMON_STARTMENU)
        installx.FilePathMkdir(startMenuDir .. "\\Programs\\TaijiControl")
        installx.FilePathCreateShortCut(startMenuDir .. "\\Programs\\TaijiControl\\TaiJiMPC6.lnk", _dirExeFullPath, _dirExeHomeDir, "TaiJiMPC6")
    end

	Progress(98)
    if keelhost then
        local svcName = _hostServiceName or ActiveHostServiceName()
        local keelhostExe = _dirCompany .. "\\TaijiHost6\\TaijiHost.exe"
        local svcKey = "SYSTEM\\CurrentControlSet\\Services\\" .. svcName
        local function ReadImagePath()
            return installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, svcKey, "ImagePath")
        end
        -- Updates binPath in place (UPGRADING.md C.3) so service account, recovery policy, startup
        -- type and description are preserved without DeleteService/1072 races. The command line
        -- goes to the service control manager as it is (ChangeServiceConfigW), never through
        -- ProcessExecute and sc.exe: ProcessExecute expands %VAR% in this installer's environment,
        -- which would turn --module-dir "%SITE%\Mods" into this process's SITE, for good.
        local function WriteBinPath(binPath)
            if not installx.ServiceSetBinaryPath then
                return false, "installx.ServiceSetBinaryPath unavailable"
            end
            local written, err = installx.ServiceSetBinaryPath(svcName, binPath)
            if not written then
                return false, "error " .. tostring(err)
            end
            return true
        end
        -- The ImagePath runs keelhostExe: it is the command line this setup wrote (or one read back
        -- from it with other arguments), which undoing the switch may write over. Another
        -- executable, set by someone else meanwhile, and an ImagePath that cannot be read are not
        -- this setup's.
        local function OwnsImagePath(image)
            return SamePath(ImagePathExecutable(image), keelhostExe)
        end
        -- The switch cannot be undone over what the service has now: it is left exactly as found
        -- and never started by this setup, neither here nor by the restore (HoldSelectedService).
        -- `msg` goes to `parts` unless the restore reports it with the service.
        local function LeaveServiceAsFound(msg, parts)
            installx.LogPrint("ERROR: " .. msg)
            if not HoldSelectedService(svcName, msg) then
                table.insert(parts, msg)
            end
        end
        -- LeaveServiceAsFound, and setup fails: `msg` is reported with the service by the restore,
        -- or here when there is no record of it.
        local function FailLeftAsFound(msg)
            local parts = {}
            LeaveServiceAsFound(msg, parts)
            return FailServices(#parts > 0 and table.concat(parts, _strResource.HINT_SEP) or nil)
        end
        -- The command line `service install` registers (zce::Service::installWindowsService):
        -- keelhostExe, in quotes when it holds a space, then exactly `daemon <svcName>`.
        local function IsInstalledCommandLine(image)
            if type(image) ~= "string" or not OwnsImagePath(image) then
                return false
            end
            local tokens = SplitWindowsCommandLine(image:match("^%s*(.-)%s*$"))
            return tokens ~= nil and #tokens == 3 and tokens[2] == "daemon" and tokens[3]:lower() == svcName:lower()
        end
        -- Puts `original` back over the command line this setup wrote, and over nothing else: the
        -- ImagePath is read again right before it is written. Running keelhostExe still, it is
        -- written back and must read back exactly; `original` already, nothing is written; anything
        -- else (another executable set meanwhile, or no ImagePath that can be read) is not
        -- overwritten. The service paused for this upgrade is then started again from `original`
        -- (FailServices restores it with the command line it was paused with); when the ImagePath
        -- is not `original` in the end, it is left as it is and not started (LeaveServiceAsFound).
        -- Returns true once `original` is back, otherwise false with the message in `parts` (or
        -- with the restore).
        local function RestoreImagePath(original, parts)
            if original == nil then
                return true
            end
            local current = ReadImagePath()
            if current == original then
                return true
            end
            if not OwnsImagePath(current) then
                LeaveServiceAsFound(string.format(_strResource.SERVICE_ROLLBACK_CONFLICT, svcName, tostring(current),
                                                  original), parts)
                return false
            end
            local written, writeErr = WriteBinPath(original)
            local now = ReadImagePath()
            if written and now == original then
                installx.LogPrint("Restored the ImagePath of service " .. svcName .. ": " .. original)
                return true
            end
            LeaveServiceAsFound(string.format(_strResource.SERVICE_ROLLBACK_FAILED, svcName, original, tostring(now),
                                              written and "read back differently" or writeErr), parts)
            return false
        end
        -- The service control manager stores the command line it is given as REG_EXPAND_SZ
        -- (ServiceSetBinaryPath, `service install`): % in --module-dir arguments read from an
        -- ImagePath of another type `kind` (REG_SZ), taken literally so far, would be expanded from
        -- then on, and the service could load another directory. Returns nil, or why `fragments`
        -- cannot be carried over.
        local function PercentChangesMeaning(kind, fragments)
            if kind ~= "expand_sz" and table.concat(fragments, " "):find("%", 1, true) then
                return "ImagePath is " .. tostring(kind or "of an unknown type") .. ", not REG_EXPAND_SZ, and has %"
            end
            return nil
        end
        -- Points the service at keelhostExe with the --module-dir arguments `dirs`, written as
        -- `fragments` (as the old command line wrote them), over `original`, the ImagePath read (or
        -- registered and verified) just before. The command line is checked before anything is
        -- written; the ImagePath is read again right before the write, and anything but `original`
        -- (set by someone else meanwhile, or unreadable) is left as found, not written over, and
        -- setup fails. The command line must read back exactly as written; otherwise `original` is
        -- put back and setup fails. Returns true and the command line written, or false after
        -- FailServices.
        local function SetHostBinPath(dirs, fragments, original)
            local binPath = HostServiceCommandLine(keelhostExe, svcName, dirs, fragments)
            local valid, why = CheckHostBinPath(binPath, keelhostExe, svcName, dirs)
            if not valid then
                installx.LogPrint("ERROR: not writing the ImagePath of service " .. svcName .. ": " .. tostring(why))
                return FailServices(string.format(_strResource.MODULE_ARGS_UNREADABLE, svcName, tostring(why)))
            end
            local current = ReadImagePath()
            if current ~= original then
                return FailLeftAsFound(string.format(_strResource.SERVICE_IMAGEPATH_CONFLICT, svcName,
                                                     "changed before --module-dir was written", tostring(current),
                                                     tostring(original)))
            end
            local written, writeErr = WriteBinPath(binPath)
            local image = ReadImagePath()
            if written and image == binPath then
                return true, binPath
            end
            local parts = {string.format(_strResource.SERVICE_CONFIG_FAILED, svcName, tostring(image), binPath)
                           .. (written and "" or " (" .. writeErr .. ")")}
            installx.LogPrint("ERROR: " .. parts[1])
            RestoreImagePath(original, parts)
            return FailServices(table.concat(parts, _strResource.HINT_SEP))
        end
        local function IdentityChanged(image)
            return string.format(_strResource.SERVICE_IDENTITY_CHANGED, svcName,
                                 tostring(ImagePathExecutable(image) or image or "(ImagePath unreadable)"))
        end
        if ServiceExists(svcName) and not ServiceBelongsToInstallRoot(svcName) then
            return FailLeftAsFound(string.format(_strResource.SERVICE_TAKEN, svcName, tostring(ServiceExecutable(svcName))))
        end
        -- The host service as it is registered now: as a module scan reads it when the scan was
        -- confirmed (`confirmed` has its key, HostModuleScopeSnapshot), otherwise its ImagePath
        -- and the type it is stored as.
        local function ReadRegistration(confirmed)
            if confirmed and confirmed.key then
                return ReadHostModuleScopeNow(svcName, confirmed.keelhostDir)
            end
            local exists, image, kind = ServiceExists(svcName), ReadImagePath(), nil
            if exists and installx.RegQueryValue then
                local status, value, info = ReadMachineRegistry(svcKey, "ImagePath")
                if status == "ok" and value == image then kind = info end
            end
            return {name = svcName, exists = exists, imagePath = image, imageKind = kind,
                    exe = exists and ImagePathExecutable(image) or nil}
        end
        -- The module scan of InstallHostFragments decided which fragments stay active from the
        -- --module-dir arguments and the environment this service is started with. They are read
        -- again now, whichever executable the service runs: changed since, the fragments follow
        -- (ConfirmHostModuleScan), and the service keeps exactly the arguments scanned.
        -- PostSetup goes by what the confirmation accepted (_hostConfirmedRegistration: the
        -- executable it verified before reading anything, and everything it read then), never by
        -- a read made since that finds something else, whether or not the --module-dir arguments
        -- could be parsed. As the confirmation returns, the service is read once more:
        --   * as accepted: PostSetup goes on from that read;
        --   * another executable, or none that can be read (TaijiHost.exe or the legacy HostVM.exe
        --     included, when it is not the one accepted), or registered when the confirmation found
        --     it not registered: not the service scanned, left as found (FailLeftAsFound);
        --   * the same executable with another ImagePath, Environment, system environment or
        --     keelhost.xml, or gone: confirmed again (the modules are scanned again and the
        --     fragments follow, or the registration is taken as gone), and read once more, as
        --     above. Still changing after the third confirmation, setup fails.
        -- With no scan to confirm, the read as the confirmation returns is what PostSetup goes by;
        -- registered here (`registeredHere`, as for ConfirmHostModuleScan), with a scan or without
        -- one, that read must find the service registered, its ImagePath readable and running
        -- keelhostExe, the executable `service install` registered.
        -- Whenever it fails (not the service scanned, a fragment that could not be put back or
        -- disabled, a value that kept changing while the modules were scanned again, the third
        -- confirmation still finding it changed), the fragments may not match what the service is
        -- started with: it is left as found, never started on them, also not by the restore, whatever
        -- executable it runs (FailLeftAsFound); the other paused services are restored as usual.
        -- Returns the registration read, or false after FailServices.
        local function ConfirmRegistration(registeredHere)
            for _ = 1, 3 do
                local confirmedOk, confirmErr = ConfirmHostModuleScan(svcName, keelhostExe, registeredHere)
                if not confirmedOk then
                    return FailLeftAsFound(confirmErr)
                end
                local confirmed = _hostConfirmedRegistration
                if confirmed and tostring(confirmed.name):lower() ~= svcName:lower() then confirmed = nil end
                local current = ReadRegistration(confirmed)
                local shown = current.exists and (current.imagePath or "(ImagePath unreadable)") or "(not registered)"
                if registeredHere and not (current.exists and SamePath(current.exe, keelhostExe)) then
                    return FailLeftAsFound(string.format(_strResource.SERVICE_CHANGED_SINCE_SCAN, svcName,
                                                         keelhostExe, shown))
                end
                confirmed = confirmed or current
                if not confirmed.exists then
                    if current.exists then
                        -- Registered by someone else as the scan was confirmed: not the service
                        -- scanned, and not this setup's to configure or start.
                        return FailLeftAsFound(string.format(_strResource.SERVICE_CHANGED_SINCE_SCAN, svcName,
                                                             "(not registered)", shown))
                    end
                    return current
                end
                if current.exists and not SamePath(current.exe, confirmed.exe) then
                    return FailLeftAsFound(string.format(_strResource.SERVICE_CHANGED_SINCE_SCAN, svcName,
                                                         tostring(confirmed.imagePath), shown))
                end
                if current.exists and current.key == confirmed.key and current.imagePath == confirmed.imagePath then
                    return current
                end
                installx.LogPrint("WARNING: service " .. svcName .. " changed as the module scan was confirmed (ImagePath "
                                  .. tostring(confirmed.imagePath) .. " -> " .. shown .. "); confirming it again")
            end
            return FailLeftAsFound(string.format(_strResource.MODULE_ARGS_UNREADABLE, svcName,
                                                 "its registration kept changing while setup confirmed the module scan"))
        end
        local registration = ConfirmRegistration(false)
        if not registration then
            return false
        end
        local scanned = _hostServiceModuleScope
        if scanned and scanned.name:lower() ~= svcName:lower() then scanned = nil end
        -- {binPath, original} when an existing service is switched here from the legacy HostVM.exe:
        -- the command line written and the ImagePath it replaced.
        local switched = nil
        -- The whole ImagePath the fragments were reconciled with, which the service must still have
        -- right before it starts: as confirmed (started as it is), as written and read back
        -- (switched here), or as confirmed once registered again.
        local expectedStartImagePath = nil
        if registration.exists then
            -- Started as it is when it runs TaijiHost.exe; switched here when it runs the legacy
            -- HostVM.exe of the legacy HostVM service, as paused; anything else (any other
            -- executable, also in the same directory) is not this setup's to switch or start, and is
            -- left as found. A command line whose --module-dir arguments cannot be parsed is not
            -- switched either: nothing is written that would drop them.
            local regExe = VerifiedHostExecutable(svcName, registration.exe, keelhostExe)
            if regExe == nil then
                return FailLeftAsFound(IdentityChanged(registration.imagePath))
            end
            expectedStartImagePath = registration.imagePath
            if not SamePath(regExe, keelhostExe) then
                local image, kind = registration.imagePath, registration.imageKind
                local dirs, argsErr, fragments
                if scanned and scanned.imagePath ~= image then
                    argsErr = "ImagePath changed since the module scan read " .. tostring(scanned.imagePath)
                else
                    dirs, argsErr, fragments = ExtractServiceModuleArgs(image)
                    local kindErr = dirs and PercentChangesMeaning(kind, fragments)
                    if kindErr then
                        dirs, argsErr = nil, kindErr
                    end
                end
                if not dirs then
                    installx.LogPrint("ERROR: --module-dir of service " .. svcName .. ": " .. tostring(argsErr))
                    return FailServices(string.format(_strResource.MODULE_ARGS_UNREADABLE, svcName, tostring(argsErr)))
                end
                local written, binPath = SetHostBinPath(dirs, fragments, image)
                if not written then
                    return false
                end
                switched = {binPath = binPath, original = image}
                expectedStartImagePath = binPath
            end
        else
            -- `service install` registers `"TaijiHost.exe" daemon <name>`, as the scan assumed for a
            -- service that is not there. A registration a scan read and that is gone since (the
            -- legacy HostVM one, removed after StartSetup stopped it) gives its --module-dir
            -- arguments (_hostInheritedModuleScope); one whose ImagePath could not be read gives
            -- none that can be kept, and setup fails. They keep their meaning only as REG_EXPAND_SZ
            -- had them mean it: % in them, read from a REG_SZ ImagePath, is refused before anything
            -- is registered, as for a registration still there (PercentChangesMeaning).
            -- The registration is verified before anything is written over it: `service install`
            -- must have completed, and the ImagePath must read back as the command line it registers
            -- (IsInstalledCommandLine). Otherwise (it failed, the ImagePath cannot be read, or
            -- another program has registered the name meanwhile) nothing is written, started or
            -- removed, and the service is left as found. The --module-dir arguments are written
            -- over exactly that command line (SetHostBinPath reads it again first).
            -- Registered, the service is compared with the module scan before it starts, as it is
            -- now: its ImagePath, its Environment, the system environment and keelhost.xml
            -- (ConfirmHostModuleScan with registeredHere); the fragments and the finish page follow,
            -- and a fragment that cannot be moved fails setup with the service not started.
            local inherited = _hostInheritedModuleScope
            if inherited and inherited.previous then
                local old = inherited.previous
                local key = "SYSTEM\\CurrentControlSet\\Services\\" .. old
                local image = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, key, "ImagePath")
                if not ServiceBelongsToInstallRoot(old) or image ~= inherited.imagePath then
                    return FailLeftAsFound(IdentityChanged(image))
                end
            elseif not inherited then
                for _, old in ipairs({"KeelHost", "HostVM"}) do
                    if ServiceBelongsToInstallRoot(old) then
                        local prior = ReadHostServiceModuleScope(old, installx.LogPrint)
                        if not SamePath(ImagePathExecutable(prior.imagePath), ServiceExecutable(old)) then
                            return FailLeftAsFound(IdentityChanged(prior.imagePath))
                        end
                        inherited = {name = svcName, previous = old, verified = true, readable = prior.readable,
                                     environment = prior.environment, environmentState = prior.serviceEnvState,
                                     imagePath = prior.imagePath, imageKind = prior.imageKind}
                        break
                    end
                end
            end
            if inherited and inherited.name:lower() ~= svcName:lower() then inherited = nil end
            if inherited and not inherited.verified and inherited.exe then
                -- The registration that went ran no executable this setup may configure: nothing of
                -- it is carried over, and nothing is registered in its place.
                return FailLeftAsFound(IdentityChanged(inherited.exe))
            end
            local dirs, argsErr, fragments = {}, nil, {}
            if inherited and not inherited.readable then
                dirs, argsErr = nil, "the registration the module scan read could not be read, and is gone"
            elseif inherited and inherited.imagePath then
                dirs, argsErr, fragments = ExtractServiceModuleArgs(inherited.imagePath)
                local kindErr = dirs and PercentChangesMeaning(inherited.imageKind, fragments)
                if kindErr then
                    dirs, argsErr = nil, "the registration that went: " .. kindErr
                end
            end
            if not dirs then
                installx.LogPrint("ERROR: --module-dir of service " .. svcName .. ": " .. tostring(argsErr))
                return FailServices(string.format(_strResource.MODULE_ARGS_UNREADABLE, svcName, tostring(argsErr)))
            end
            if inherited and inherited.previous then
                local prior = ReadHostServiceModuleScope(inherited.previous, installx.LogPrint)
                if prior.imagePath ~= inherited.imagePath or prior.serviceEnvState:match("^error")
                    or prior.serviceEnvState ~= inherited.environmentState
                    or table.concat(prior.environment or {}, "\0") ~= table.concat(inherited.environment or {}, "\0") then
                    return FailLeftAsFound("Legacy service configuration changed or is unreadable. Retry setup.")
                end
            end
            local handoff = svcName == "TaijiHost6" and inherited and inherited.previous
                and (#dirs > 0 or inherited.environment ~= nil)
            if handoff then
                local written = installx.RegSetValue(hklm, COMPONENTS_KEY, pendingName, inherited.previous)
                local status, source, kind = ReadMachineRegistry(COMPONENTS_KEY, pendingName)
                if not written or status ~= "ok" or kind ~= "sz" or source ~= inherited.previous then
                    return FailServices("Cannot record the TaijiHost6 migration.")
                end
            end
            local installed = KeelHost("service install " .. svcName)
            local image = ReadImagePath()
            if not installed or not IsInstalledCommandLine(image) then
                local why = not installed and "service install did not complete"
                            or type(image) ~= "string" and "its ImagePath cannot be read after service install"
                            or "not the command line service install registers"
                return FailLeftAsFound(string.format(_strResource.SERVICE_IMAGEPATH_CONFLICT, svcName, why,
                                                     tostring(image), HostServiceCommandLine(keelhostExe, svcName, {})))
            end
            if inherited and inherited.environment then
                local written = installx.SetServiceEnvironment(svcName, inherited.environment)
                local actual = ReadHostServiceModuleScope(svcName, installx.LogPrint)
                if not written or not actual.environment or actual.imagePath ~= image
                    or table.concat(actual.environment, "\0") ~= table.concat(inherited.environment, "\0") then
                    if ReadImagePath() == image and QueryServiceState(svcName) == "stopped" then
                        installx.ProcessExecute("sc.exe delete " .. svcName, true, 30)
                    end
                    return FailLeftAsFound("Could not preserve the service Environment. Retry setup.")
                end
            end
            if #dirs > 0 and not SetHostBinPath(dirs, fragments, image) then
                return false
            end
            if handoff and not ClearPending() then
                return FailServices("Cannot complete the TaijiHost6 migration. Retry setup.")
            end
            local registered = ConfirmRegistration(true)
            if not registered then
                return false
            end
            expectedStartImagePath = registered.imagePath
        end
        -- The service is pointed at keelhostExe now (written and read back above, or registered so
        -- already, also when the legacy HostVM registration stopped by this setup was removed and is
        -- registered again here), and the legacy executables are all still in place. The record of
        -- the paused service follows this setup's own switch before the service starts: a failure
        -- from here on restores the service as it is configured now, instead of refusing it as
        -- changed by someone else (which stays the answer to any change this setup did not make).
        -- Right before that and the start, whichever way the service got here (started as it is,
        -- switched here, or registered again), it is read once more: still registered, its
        -- ImagePath readable, running keelhostExe and exactly expectedStartImagePath, the whole
        -- command line the fragments were reconciled with (other --module-dir arguments for the same
        -- executable are a change as well). Anything else, and no expected command line, is not
        -- this setup's to start: it is left as found, never started, also not by the restore.
        local startImage, startRegistered = ReadImagePath(), ServiceExists(svcName)
        if not startRegistered or not OwnsImagePath(startImage) then
            return FailLeftAsFound(startRegistered and IdentityChanged(startImage)
                                   or string.format(_strResource.SERVICE_CHANGED_SINCE_SCAN, svcName, keelhostExe,
                                                    "(not registered)"))
        end
        if startImage ~= expectedStartImagePath then
            return FailLeftAsFound(string.format(_strResource.SERVICE_IMAGEPATH_CONFLICT, svcName,
                                                 "changed before the service was started", startImage,
                                                 tostring(expectedStartImagePath)))
        end
        local previousExe = RetargetSelectedService(svcName, keelhostExe)
        if svcName == KEELHOST_SERVICE then
            installx.ProcessExecute("sc.exe config TaijiHost6 DisplayName= TaijiHost6", true, 30)
            local display = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, svcKey, "DisplayName")
            if display and display ~= svcName then
                return FailServices(string.format(_strResource.SERVICE_CONFIG_FAILED, svcName, display, svcName))
            end
            local finalImage = ReadImagePath()
            if finalImage ~= expectedStartImagePath or not finalImage:lower():match("%sdaemon%s+taijihost6%s*$") then
                return FailLeftAsFound(IdentityChanged(finalImage))
            end
        end
        local commandOk = KeelHost("service start " .. svcName)
        -- What HandOverSelectedService says of the service when there is no record to hand over (it
        -- was not running when StopSelectedComponents paused it): "identity_conflict" and the
        -- ImagePath read when it no longer runs keelhostExe (or cannot be read); "ok" when the
        -- service control manager reports it running ("start_pending" after a command that
        -- succeeded counts when `ok`, as for every service set up again here); "not_running"
        -- otherwise. Then the ImagePath, the state and its error as read.
        local function ConfirmHostService(ok)
            local state, err = QueryServiceState(svcName)
            local image = ReadImagePath()
            if not OwnsImagePath(image) then
                return "identity_conflict", image, state, err
            end
            return (state == "running" or (ok and state == "start_pending")) and "ok" or "not_running", image, state, err
        end
        -- Hands the service over (HandOverSelectedService), or confirms it with no record of it.
        -- Returns why, then what was read (the executable or ImagePath, the state and its error),
        -- and whether there was a record of the pause.
        local function HandOverHostService(ok)
            local handed, seen, state, err = HandOverSelectedService(svcName, ok)
            local recorded = handed ~= nil
            if not recorded then
                handed, seen, state, err = ConfirmHostService(ok)
            end
            return handed, seen, state, err, recorded
        end
        -- Waits for the service started here: its state is read while it is starting (SERVICE_POLLS
        -- more times at most), and its ImagePath with every state. Returns "running"; "starting"
        -- when it still is as the wait ends; "failed" when it stopped, is gone, its state cannot be
        -- read, or it is in any other state a start does not lead to; or "conflict" as soon as one
        -- read finds the ImagePath running another executable (or unreadable), even if TaijiHost.exe
        -- would be back by the next: what ran meanwhile is not this setup's to hand over, stop or
        -- clean up after. Then the state, its error and, for "conflict", the ImagePath read.
        local function WaitHostServiceStart()
            local polls = 0
            while true do
                local state, err = QueryServiceState(svcName)
                local image = ReadImagePath()
                if not OwnsImagePath(image) then
                    return "conflict", state, err, image
                end
                if not STARTING[state] or polls >= SERVICE_POLLS then
                    if state == "running" then
                        return "running", state, err
                    end
                    return STARTING[state] and "starting" or "failed", state, err
                end
                polls = polls + 1
                if installx.Sleep then
                    installx.Sleep(SERVICE_POLL_MS)
                end
            end
        end
        local function RetirePreviousHosts()
            if svcName ~= "TaijiHost6" then return true end
            -- The replacement owns the port. Failure to read either key must not restart
            -- a competing service, nor let cleanup remove a still-registered executable.
            for _, old in ipairs({"KeelHost", "HostVM"}) do ForgetSelectedService(old) end
            for _, old in ipairs({"KeelHost", "HostVM"}) do
                local key = "SYSTEM\\CurrentControlSet\\Services\\" .. old
                local status, image, kind = ReadMachineRegistry(key, "ImagePath")
                local reason = "Cannot retire " .. old .. ". Legacy files retained. Retry setup."
                if status == "ok" and (kind == "sz" or kind == "expand_sz") and ImagePathExecutable(image) then
                    if previousImages[old] and previousImages[old] ~= image then return false, reason end
                    if OwnsHostExecutable(old, ImagePathExecutable(image)) then
                        if not previousImages[old] then return false, reason end
                        local state = QueryServiceState(old)
                        local again, current, currentKind = ReadMachineRegistry(key, "ImagePath")
                        if state ~= "stopped" or again ~= "ok" or current ~= image or currentKind ~= kind
                            or not installx.ProcessExecute("sc.exe delete " .. old, true, 30)
                            or not RegistrationRemoved(key) then
                            return false, reason
                        end
                    end
                elseif status ~= "missing" or kind ~= "key" then
                    return false, reason
                end
            end
            return true
        end
        if switched then
            -- Switched here from the legacy HostVM.exe, whose executables are still there for the
            -- switch to be undone. Whatever the start command returned (ProcessExecute reports how
            -- waiting for the command went, not whether the service started), nothing is handed over
            -- and nothing removed before the service control manager reports the service running:
            -- it is waited for while it is starting, its ImagePath read with every state
            -- (WaitHostServiceStart).
            local outcome, state, err, seen = WaitHostServiceStart()
            local handed = nil
            if outcome == "running" then
                -- Running and still the service recorded (its executable keelhostExe, read once more):
                -- handed over, no longer restored from _pausedServices; with no record (it was not
                -- running), confirmed so.
                local handedSeen
                handed, handedSeen = HandOverHostService(false)
                if handed == "identity_conflict" then
                    outcome, seen = "conflict", handedSeen
                elseif handed ~= "ok" then
                    state, err = QueryServiceState(svcName)
                end
            end
            if outcome == "conflict" then
                -- Pointed at another executable by someone else meanwhile (or no longer readable):
                -- not this setup's to stop, to undo, to start or to clean up after. Left as found.
                return FailLeftAsFound(IdentityChanged(seen))
            end
            if handed == "ok" then
                -- Only now, with the host service running TaijiHost.exe, the legacy executables and
                -- pyhostvm go. Should that fail, the service keeps running as it was handed over.
                local retired, reason = RetirePreviousHosts()
                if not retired then return FailServices(reason) end
                local removed, removeErr = RemoveLegacyHostFiles(winpy)
                if not removed then
                    return FailServices(removeErr)
                end
            else
                -- TaijiHost.exe did not start: stopped, or still starting when the wait ended. The
                -- service goes back to the ImagePath it had, whose executable is still there, and
                -- FailServices restores it as it was paused (one that was stopped stays stopped).
                -- Only over the command line this setup wrote: the ImagePath is read again right
                -- before the service is stopped by its name (with a record of the pause or without
                -- one), and right before the old one is written back (RestoreImagePath). Changed by
                -- anyone else, the service is left as found: not stopped, not written over.
                local parts = {string.format(_strResource.SERVICE_SWITCH_START_FAILED, svcName, DescribeServiceState(state, err))}
                local undo = true
                if state ~= nil and state ~= "stopped" then
                    -- Still starting, or in a state the start left it in: stopped before it is switched back.
                    local image = ReadImagePath()
                    if not OwnsImagePath(image) then
                        LeaveServiceAsFound(IdentityChanged(image), parts)
                        installx.LogPrint("ERROR: " .. table.concat(parts, _strResource.HINT_SEP))
                        return FailServices(table.concat(parts, _strResource.HINT_SEP))
                    end
                    KeelHost("service stop " .. svcName)
                    StopProcessAtPath(keelhostExe)
                    undo = WaitServiceStopped(svcName)
                    if not undo and previousExe == nil then
                        table.insert(parts, string.format(_strResource.SERVICE_STOP_UNCONFIRMED, svcName))
                    end
                end
                if undo and RestoreImagePath(switched.original, parts) then
                    RetargetSelectedService(svcName, previousExe)
                    table.insert(parts, string.format(_strResource.SERVICE_SWITCH_ROLLED_BACK, switched.original))
                end
                installx.LogPrint("ERROR: " .. table.concat(parts, _strResource.HINT_SEP))
                return FailServices(table.concat(parts, _strResource.HINT_SEP))
            end
        else
            -- Not switched here: it runs TaijiHost.exe already, or was registered again, so there is
            -- no ImagePath of the legacy HostVM.exe to go back to. Handed over as every service set
            -- up again here (no longer restored from _pausedServices), also while still
            -- "start_pending" after a command that succeeded; with no record, confirmed so. Another
            -- executable (or an ImagePath that cannot be read) is left as found and fails setup.
            -- With legacy executables left over (LegacyHostBinariesPresent), which go only once the
            -- service runs TaijiHost.exe, the start is waited for first, the record kept all along and
            -- the ImagePath read with every state (WaitHostServiceStart):
            --   * running, TaijiHost.exe at every read: handed over, then the leftovers go;
            --   * stopped, or any other state a start does not lead to: not handed over (the restore
            --     starts it once more, and reports it when it does not run), nothing removed, setup
            --     fails;
            --   * another executable (or none that can be read) at any read, even if TaijiHost.exe is
            --     back by the next one: left as found, never started again, nothing removed, setup
            --     fails;
            --   * still starting when the wait ends: handed over after a command that succeeded (the
            --     restore waits for it otherwise), the leftovers kept for a later setup.
            -- Without leftovers what RemoveLegacyHostFiles still does (pyhostvm) is done only when
            -- the service is confirmed running here.
            -- What the handover reads decides, not the wait before it. Not handed over, the service
            -- counts as still starting only while that read finds it starting (start_pending after a
            -- command that failed, or continue_pending: the restore waits for it). Stopped, gone, not
            -- readable or in any other state, its start failed and setup fails with nothing removed:
            -- after the wait with a record of the pause or without one, as at every read of the wait;
            -- without the wait when there is no record either (with one, the restore starts it once
            -- more, and reports it when it does not run). The read that confirms a service handed
            -- over without leftovers decides the same way: there is no record of it any more.
            local legacy = LegacyHostBinariesPresent() or ServiceBelongsToInstallRoot("KeelHost")
                or (svcName ~= LEGACY_HOSTVM_SERVICE and ServiceBelongsToInstallRoot("HostVM"))
            local outcome, state, err, seen = "unwaited", nil, nil, nil
            if legacy then
                outcome, state, err, seen = WaitHostServiceStart()
            end
            local handed = nil
            if outcome ~= "conflict" and outcome ~= "failed" then
                local handedSeen, handedState, handedErr, recorded
                handed, handedSeen, handedState, handedErr, recorded = HandOverHostService(outcome ~= "running" and commandOk)
                if handed == "identity_conflict" then
                    outcome, seen = "conflict", handedSeen
                elseif handed ~= "ok" and (legacy or not recorded) then
                    state, err = handedState, handedErr
                    outcome = STARTING[state] and "starting" or "failed"
                end
            end
            if outcome == "conflict" then
                return FailLeftAsFound(IdentityChanged(seen))
            end
            if outcome == "failed" then
                local msg = string.format(_strResource.SERVICE_HOST_START_FAILED, svcName, DescribeServiceState(state, err))
                installx.LogPrint("ERROR: " .. msg)
                return FailServices(msg)
            end
            local runs = outcome == "running" and handed == "ok"
            if not legacy and handed == "ok" then
                local now, nowSeen, nowState, nowErr = ConfirmHostService(false)
                if now == "identity_conflict" then
                    return FailLeftAsFound(IdentityChanged(nowSeen))
                end
                if now ~= "ok" and not STARTING[nowState] then
                    state, err = nowState, nowErr
                    local msg = string.format(_strResource.SERVICE_HOST_START_FAILED, svcName, DescribeServiceState(state, err))
                    installx.LogPrint("ERROR: " .. msg)
                    return FailServices(msg)
                end
                runs = now == "ok"
            end
            if runs then
                local retired, reason = RetirePreviousHosts()
                if not retired then return FailServices(reason) end
                local removed, removeErr = RemoveLegacyHostFiles(winpy)
                if not removed then
                    return FailServices(removeErr)
                end
            elseif legacy then
                installx.LogPrint("Host service " .. svcName .. " not confirmed running " .. keelhostExe .. " ("
                                  .. DescribeServiceState(state, err) .. "): the legacy host executables are kept")
            else
                installx.LogPrint("Host service " .. svcName .. " not confirmed running " .. keelhostExe
                                  .. ": what is left of the legacy host (pyhostvm) is kept")
            end
        end
    end
    if #serviceConflicts > 0 then
        return FailServices(nil)
    end
    _postSetupRestoreDone = true
    local restoredOk, restoreErr = RestorePausedServices()
    if not restoredOk then
        ErrorHint(restoreErr)
        return false
    end

	Progress(99)

    -- Common.7z (always installed) carries the uninstaller, so every combination of components
    -- can be uninstalled. Earlier packages put it into TaiJiMPC6\, where it is now stale; only
    -- clean inside TaiJiMPC6\ when the client component is selected in this run.
    local uninstaller = _dirCompany .. "\\Uninstall\\UnInstall.exe"
    local staleUninstaller = _dirExeHomeDir .. "\\UnInstall.exe"
    if client and installx.FilePathExists(uninstaller) and installx.FilePathExists(staleUninstaller) then
        installx.FilePathDelete(staleUninstaller)
    end
    -- The first RegSetValue below creates the TaiJiMPC6 key.
    local UNINST_KEY = "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\TaiJiMPC6"
    local icon = ComponentPresent("TaijiMPC.TaijiMPC6") and _dirExeFullPath or uninstaller
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, UNINST_KEY, "DisplayIcon", icon)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, UNINST_KEY, "DisplayName", "Tai-Ji MPC6")
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, UNINST_KEY, "DisplayVersion", _VERSION)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, UNINST_KEY, "Publisher", "Tai-Ji Soft")
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, UNINST_KEY, "UninstallString", uninstaller)

    -- The finish page only offers what was installed.
    if not ComponentPresent("TaijiMPC.TaijiMPC6") then
        for _, option in ipairs({"runbtn", "bootstartbtn"}) do
            installx.DuiOptionSelect(option, false, false)
            installx.DuiVisible(option, false)
        end
    end
    if not ComponentPresent("Common.WinPy313") then
        installx.DuiOptionSelect("pyenvbtn", false, false)
        installx.DuiVisible("pyenvbtn", false)
    end

    -- Build concise, bounded, fully-localized non-fatal migration warnings for the completion
    -- screen (540x46 errortiplab) while recording complete filename lists and technical detail
    -- in the install log and control tooltip.
    local banner, fullTooltip = BuildCompletionMigrationNotice()
    if banner and banner ~= "" then
        installx.LogPrint("MIGRATION NOTICE: " .. banner .. (fullTooltip and fullTooltip ~= banner and (" | " .. fullTooltip) or ""))
        installx.DuiTextColor("errortiplab", 0xFFD97706)
        installx.DuiText("errortiplab", banner)
        SetAttribute("errortiplab", "tooltip", fullTooltip or banner)
        installx.DuiVisible("errortiplab", true)
    end

	Progress(100)
    return true
end

function PostSetup()
    _postSetupRestoreDone = false
    local callOk, bodyOk = xpcall(RunPostSetupBody, function(err)
        installx.LogPrint("ERROR: PostSetup raised Lua error: " .. tostring(err))
        return err
    end)
    if not callOk or not bodyOk then
        local restoredOk, restoreErr = true, nil
        if not _postSetupRestoreDone then
            restoredOk, restoreErr = RestorePausedServices()
        end
        if not callOk then
            local msg = _strResource.INSTALL_FAILED .. ": " .. tostring(bodyOk)
            if not restoredOk and restoreErr then
                msg = msg .. _strResource.HINT_SEP .. restoreErr
            end
            ErrorHint(msg)
        elseif not restoredOk and restoreErr then
            ErrorHint(restoreErr)
        end
        return false
    end
    return true
end

function _FinishInstall()
    local runSelected = installx.DuiOptionSelect("runbtn")
    if (runSelected) then
        installx.ProcessExecute(_dirExeFullPath, false, 0)
    end

    local runOnStartSelected = installx.DuiOptionSelect("bootstartbtn")
    if (runOnStartSelected) then
        installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run", "TaijiMPC", _dirExeFullPath)
    else
        installx.RegDeleteValue(HRootKey.HKEY_LOCAL_MACHINE, "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run", "TaijiMPC")
    end

    local setPyEnv = installx.DuiOptionSelect("pyenvbtn")
    if (setPyEnv) then
        local issucess, errdesc = installx.SysPathAdd(_dirCompany .. "\\WinPy313\\python")
        if not issucess then
            installx.LogPrint(errdesc)
        end

        issucess, errdesc = installx.SysPathAdd(_dirCompany .. "\\WinPy313\\python\\Scripts")
        if not issucess then
            installx.LogPrint(errdesc)
        end

        issucess, errdesc = installx.SysEnvSet("PYTHONHOME", _dirCompany .. "\\WinPy313\\python")
        if not issucess then
            installx.LogPrint(errdesc)
        end
    end

    showTxtSelected = installx.DuiOptionSelect("showtxbtn")
    if showTxtSelected then
        -- show update ？ show install log?
    end
end

function QueryByKey(keyName)
    if (keyName == "InstallPath") then
        return _dirCompany
    elseif (keyName == "InstallFailedText") then
        return _strResource.INSTALL_FAILED
    end
end
