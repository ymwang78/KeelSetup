-- FrontAPC setup script.
-- HRootKey, CSIDL, RunBatchFile, ErrorHint are provided by the framework base library.
--
-- FrontAPC is the FrontSensor soft-sensor product: the online engine runs on Windows as the
-- FrontSensor module of KeelHost, a LocalSystem Windows service, next to FrontAPC's own historian, a
-- KeelBase instance (kbase01) of the KeelBase module in the same KeelHost, where the FrontSensor
-- instance archives (kbase://127.0.0.1:7840/kbase01); KeelDeck with the FrontSensor plugin
-- (SoftSensorPlugin) and the KeelBase plugin manages both; the offline modeler (FrontSensor.exe)
-- builds the models. FrontAPC
-- gets a KeelHost of its own, apart from the KeelHost services other products install: its own copy
-- of KeelHost and zce.dll, its own service (FrontAPC) and ports (7840/7841), so that installing,
-- upgrading or removing either never touches the other. Everything lives in the install path (default C:\FrontAPC):
--   Host\                       KeelHost, its config keelhost.xml (seeded from keelhost.default.xml),
--                               modules\FrontSensor\ and keelhost.d\020-frontsensor.xml (instance fs01);
--                               modules\KeelBase\ and keelhost.d\030-kbase.xml (instance kbase01);
--                               modules\WinPy313\python\ the Python runtime of the script host
--   Data\                       KeelHost's projects_dir: the instances' projects and data, kbase01\ the
--                               KeelBase instance's config, license and data (kept on uninstall)
--   Deck\                       KeelDeck with SoftSensorPlugin and KeelBasePlugin only
--   Modeler\                    the offline modeler FrontSensor.exe and its Qt runtime
--   Tools\                      frontsensorctrl.exe, frontsensor_paracmp.exe
--   Redist\                     vc_redist.x64.exe, opc\ the OPC Core Components installers
--   Uninstall\UnInstall.exe
--
-- Command line (also for a silent /s install):
--   /path=<dir>         install path instead of the recorded or default one
--   (no /service=: FrontAPC's KeelHost service is always named FrontAPC; see ServiceArgProblem)
--   /components=<list>  groups ("FrontAPC") and items ("FrontAPC.Modeler") besides the required ones

-- Resource ID constants (mirrors resource.h)
local RES = {
    LICENSE  = 133,  -- IDR_REGCONTENT1
    BACKGROUND = 138, -- IDB_RES_BACKGROUND
}
local MAIN_BACKGROUND = "res='" .. RES.BACKGROUND .. "' restype='png' dest='0,0,600,220'"

-- build_FrontAPCSetup.py writes the release version and the version of the bundled
-- vc_redist.x64.exe here at build time and restores them afterwards.
local _VERSION = "1.0.0.1"
local VC_REDIST_VERSION = "14.52.37029.0"
-- "<size>:<FNV-1a 32-bit hex>" of Deck\branding.ini and Deck\keeldeck_core.dll as packed into
-- KeelDeck.7z, written in by build_FrontAPCSetup.py; empty in the source tree, where CheckDeckFiles
-- skips them. CheckDeckFiles only warns (see there).
local DECK_BRANDING_FINGERPRINT = ""
local DECK_CORE_FINGERPRINT = ""

local PRODUCT = "FrontAPC"
local DEFAULT_PATH = "C:\\FrontAPC"
local DEFAULT_SERVICE = "FrontAPC"
-- FrontAPC ships as an OEM product: every name a user sees (publisher, registry vendor key, Start
-- menu, service description) is FrontAPC's own. PUBLISHER is a placeholder until the OEM names itself.
local PUBLISHER = "FrontAPC"
local PRODUCT_KEY = "Software\\FrontAPC" -- InstallPath, Version, ServiceName
local DECK_EXE = "Deck\\KeelDeck.exe"
local MODELER_EXE = "Modeler\\FrontSensor.exe"
local UNINSTALL_EXE = "Uninstall\\UnInstall.exe"
-- Start menu folder (under the common Programs) and the shortcuts this setup creates. Their paths
-- are recorded under PRODUCT_KEY so the uninstaller removes only what this setup made.
local START_MENU_DIR = "FrontAPC"
local DECK_SHORTCUT = "FrontAPC.lnk"
local MODELER_SHORTCUT = "FrontSensor Modeler.lnk"
local UNINSTALL_SHORTCUT = "Uninstall FrontAPC.lnk"
local COMPONENTS_KEY = PRODUCT_KEY .. "\\Components"    -- "Group.Item" = version that installed it
local UNINST_KEY = "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\FrontAPC"

-- Files of the Host directory this setup reads or writes, relative to it.
local HOST_EXE = "KeelHost.exe"
local HOST_CONFIG = "keelhost.xml"
local HOST_DEFAULT_CONFIG = "keelhost.default.xml"
local FRAGMENT_DIR = "keelhost.d"
local LEGACY_HOST_CONFIG = "hostvm.xml"
local LEGACY_FRAGMENT_DIR = "hostvm.d"
local LEGACY_HOST_FILES = {"HostVM.exe", "hostctrl.exe", "hostvm.default.xml"}
local FS_FRAGMENT = "keelhost.d\\020-frontsensor.xml"
local FS_FRAGMENT_TEMPLATE = FS_FRAGMENT .. ".template"
-- FrontAPC's own KeelBase instance and the database ports seeded into its home on first use.
local KB_FRAGMENT = "keelhost.d\\030-kbase.xml"
local KB_FRAGMENT_TEMPLATE = KB_FRAGMENT .. ".template"
local KB_INSTANCE = "kbase01"
local KB_PORTS_TEMPLATE = "kbase_server.json.template"
local FS_INSTANCE = "fs01"
-- fs01's own RPC port (vmport of its fragment), inside FrontAPC's range 7840-7849. FrontAPCSetup
-- up to 1.26.12.30 wrote vmport="0" (KeelHost's automatic range, beside HostVM's 22500);
-- upgrades change that to this port (FixFrontSensorPort).
local FS_PORT = "7845"
local FS_CTL = "frontsensorctrl.exe"
-- The KeelBase migration under PRODUCT_KEY: "1" from just before this setup creates kbase01's fragment
-- until its database ports are seeded and fs01 points at it, then "0" (done, or abandoned because
-- the instance turned out not to be this setup's). Absent: no migration was ever started (an
-- installation whose kbase01 the site declared itself). See InstallKeelBase, DefaultArchiveToKeelBase.
local ARCHIVE_PENDING = "KeelBaseArchivePending"

local _dirInstall = DEFAULT_PATH
local _dirHost = DEFAULT_PATH .. "\\Host"
local _dirTools = DEFAULT_PATH .. "\\Tools"
local _serviceName = DEFAULT_SERVICE

local _bCustomPath = false

local _strResourceCN = {
	SETUP = "FrontAPC 安装程序",
	CHOOSE_INSTALL_PATH = "选择安装路径",
	LICENSE = "安装许可协议",
	COMPONENTS = "选择安装组件",
	COMPONENTS_BACK = "返回",
	SPACE_NOT_ENOUGH = "系统空间不足",
	SPACE_HINT = "安装位置空间不足：需要约 %s，可用 %s，请另外选择安装位置",
	SPACE_LABEL = "所需空间约 %s，可用 %s",
	LOADING = "正在加载",
	HOST_CONFIG_FAILED = "无法生成 KeelHost 配置文件: ",
	FRAGMENT_FAILED = "无法生成 FrontSensor 实例配置: ",
	FRAGMENT_CONFLICT = "FrontSensor 实例配置与现有 KeelHost 配置重名（部分重名或实例类型不同），请先处理: ",
	KB_FRAGMENT_FAILED = "无法生成 KeelBase 实例配置: ",
	KB_FRAGMENT_CONFLICT = "KeelBase 实例配置与现有 KeelHost 配置重名（部分重名或实例类型不同），请先处理: ",
	MIGRATION_UNREADABLE = "KeelBase 迁移记录 HKLM\\%s 的 %s 读不出来或不合要求（%s）：它应当是 REG_SZ 类型的 0 或 1。",
	MIGRATION_BEFORE_START = "服务没有启动。请以管理员身份重新运行安装程序；记录的类型或取值不对时，请先确认迁移做到了哪一步，再改成 REG_SZ 的 0（已做完）或 1（未做完）",
	MIGRATION_AFTER_START = "服务已经启动，但 FrontSensor 实例 fs01 的默认归档没有处理。请以管理员身份重新运行安装程序",
	ARCHIVE_DEFAULT_FAILED = "服务已启动，但没能把 FrontSensor 实例 %s 的归档指向本机的 KeelBase 实例（%s）：%s。重新运行安装程序会再试一次，也可以手动执行 %s。fs01 不应答时，请检查它的端口 7845 是否被其它程序占用（Host\\log 下 fs01 的日志里会有 EADDRINUSE）：实例端口 7842–7845 被占时服务照常运行，但对应的实例起不来",
	SERVICE_TAKEN = "Windows 服务 %s 属于另一处安装（%s）。FrontAPC 的服务名固定为 FrontAPC，请先卸载那一处，或安装到那个目录",
	SERVICE_FIXED = "FrontAPC 的服务名固定为 FrontAPC，不支持 /service=: ",
	BAD_PATH = "安装路径必须是本机磁盘上的绝对路径，且不含 .、..、短文件名（如 PROGRA~1）或以点、空格结尾的目录名: ",
	UNSAFE_PATH = "无法安全地使用安装目录（%s，错误 %s）：路径上或目录里有链接点，或者目录、或目录里的文件是其他用户创建的。请检查并删除它，或换一个目录",
	PROCESS_NOT_STOPPED = "无法关闭 %s（错误 %s）。请退出该程序后重试",
	SERVICE_NOT_STARTED = "FrontAPC 服务 %s 没有启动起来（状态 %s），请查看 %s 下的日志。本产品使用 TCP 端口 7840–7845（控制面 7840、事件 7841、kbase01 7842–7844、fs01 7845），7840/7841 被其它程序占用时服务起不来，请检查",
	SERVICE_CONFIG_FAILED = "无法更新 FrontAPC 服务 %s 的可执行路径为 %s，请检查服务状态后重试",
	SERVICE_NOT_STOPPED = "FrontAPC 服务 %s 没有停下来（状态 %s），没有改动任何文件。请停止该服务后重试",
	ALREADY_INSTALLED_PATH = "FrontAPC 已安装在 %s，一台机器只能装一份。请装到该目录（升级或修复），或先卸载它",
	SERVICE_OTHER_RECORDED = "FrontAPC 登记的服务名是 %s，而本安装程序只管理名为 FrontAPC 的服务，无法确定服务的归属，没有改动任何东西。请先用原来的安装程序卸载那一份，或删除 HKLM\\Software\\FrontAPC 后重试",
	SERVICE_UNCERTAIN = "无法确定哪个 Windows 服务在用本安装目录，没有改动任何东西。原因见安装日志，排除后重试",
	SERVICE_OWN_UNREADABLE = "无法读取 Windows 服务 %s 的注册表键，无法确定它是否属于本安装，没有改动任何东西。请检查该键的权限后重试",
	SERVICE_OTHER = "Windows 服务 %s 的配置（%s）指向 %s，而 FrontAPC 的服务只叫 FrontAPC，无法确定它的归属，没有改动任何东西。请检查该服务：它若是 FrontAPC 早期安装留下的，先用原来的程序卸载它；若属于别的软件，请换一个安装目录",
	SERVICE_UNVERIFIED = "无法核实 Windows 服务 %s 的配置（%s）是否指向 %s（未展开的环境变量、. / .. 路径段，或同名服务运行的不是本目录的 KeelHost.exe），没有改动任何东西。请检查该服务的配置后重试",
	SERVICE_UNRECORDED = "FrontAPC 的登记里没有服务名，而服务 %s 指向 %s，无法确定它的归属，没有改动任何东西。请恢复 HKLM\\Software\\FrontAPC 的 ServiceName，或删除该服务后重试",
	PATH_OVERLAPS = "安装目录 %s 与其他产品的安装目录 %s 重叠，请换一个目录",
	PATH_NOT_EMPTY = "安装目录 %s 里已有不属于 FrontAPC 的内容（%s）。请选择一个空目录或新目录",
	PATH_NOT_PROVEN = "安装目录 %s 有 FrontAPC 的安装登记，但目录里没有与之相符的安装标识 %s，也没有登记的服务在用它，无法确认里面的文件属于 FrontAPC。请检查该目录，清空后重试，或换一个目录",
	REGISTRY_FAILED = "无法写入注册表 HKLM\\%s 的 %s，安装登记不完整。请以管理员身份重新运行安装程序",
	MARKER_FAILED = "无法写入安装标识 %s（错误 %s），没有改动任何程序文件。请检查该目录的权限后重试",
	STALE_CLEANUP_FAILED = "无法清除已不存在的旧 FrontAPC 安装留下的 %s，没有改动任何程序文件。请手动删除后重试",
	VC_FAILED = "VC++ 运行库安装后版本仍为 %s（需要 %s），请手动运行 %s 后重新运行安装程序",
	OPC_FAILED = "OPC 核心组件（%s）安装后仍不可用，请手动运行 %s 后重新运行安装程序",
	REQUIRED = "必装",
	INSTALLED = "已安装",
	INSTALLED_VERSION = "已安装版本 %s",
	NOTHING_SELECTED = "请至少选择一个组件",
	DECK_FILE_STALE = "安装已完成，但 KeelDeck 的 %s 与本安装包里的不一致（可能当时被占用，没有覆盖上）。请关闭 KeelDeck 后重新运行安装程序修复",
	UNKNOWN_COMPONENT = "未知组件: ",
	UNAVAILABLE_COMPONENT = "本安装包无法安装的组件: ",
	HINT_ADDED = "已同时选择 %s（%s 需要）",
	HINT_REMOVED = "已同时取消 %s（它需要 %s）",
	HINT_MISSING = "无法选择 %s：安装包不含 %s",
	LIST_SEP = "、",
	HINT_SEP = "；",
}

local _strResourceEN = {
	SETUP = "FrontAPC Setup",
	CHOOSE_INSTALL_PATH = "Choose Install Path",
	LICENSE = "License Agreement",
	COMPONENTS = "Select Components",
	COMPONENTS_BACK = "Back",
	SPACE_NOT_ENOUGH = "System space is not enough",
	SPACE_HINT = "Not enough space at the install path: needs about %s, %s free. Please choose another install path",
	SPACE_LABEL = "Needs about %s, %s free",
	LOADING = "Loading",
	HOST_CONFIG_FAILED = "Failed to create the KeelHost config: ",
	FRAGMENT_FAILED = "Failed to create the FrontSensor instance config: ",
	FRAGMENT_CONFLICT = "The FrontSensor instance config clashes with the KeelHost config (some names declared, or with another vmtype); resolve it first: ",
	KB_FRAGMENT_FAILED = "Failed to create the KeelBase instance config: ",
	KB_FRAGMENT_CONFLICT = "The KeelBase instance config clashes with the KeelHost config (some names declared, or with another vmtype); resolve it first: ",
	MIGRATION_UNREADABLE = "The KeelBase migration record HKLM\\%s value %s cannot be read or is not valid (%s): it must be a REG_SZ 0 or 1. ",
	MIGRATION_BEFORE_START = "The service was not started. Run setup again as an administrator; if the record has the wrong type or value, find out how far the migration got, then set it to a REG_SZ 0 (done) or 1 (not done)",
	MIGRATION_AFTER_START = "The service started, but the default archive of the FrontSensor instance fs01 was not dealt with. Run setup again as an administrator",
	ARCHIVE_DEFAULT_FAILED = "The service started, but the FrontSensor instance %s could not be pointed at this machine's KeelBase instance (%s): %s. Running setup again tries once more, or run %s by hand. If fs01 does not answer, check whether another program holds its port 7845 (fs01's log in Host\\log then says EADDRINUSE): with an instance port of 7842-7845 taken the service runs, but that instance does not start",
	SERVICE_TAKEN = "The Windows service %s belongs to another installation (%s). FrontAPC's service is always named FrontAPC: uninstall that installation, or install into its directory",
	SERVICE_FIXED = "FrontAPC's service is always named FrontAPC; /service= is not supported: ",
	BAD_PATH = "The install path must be an absolute path on a local drive, without ., .., 8.3 short names (such as PROGRA~1) or names ending in a dot or space: ",
	UNSAFE_PATH = "Cannot use the install path safely (%s, error %s): a junction or link is on the way or inside, or another user created the directory or a file in it. Check and delete it, or choose another path",
	PROCESS_NOT_STOPPED = "Could not stop %s (error %s). Close the program and try again",
	SERVICE_NOT_STARTED = "The FrontAPC service %s did not start (state %s); see the logs in %s. FrontAPC uses TCP ports 7840-7845 (control 7840, events 7841, kbase01 7842-7844, fs01 7845); another program holding 7840 or 7841 keeps the service from starting, so check them",
	SERVICE_CONFIG_FAILED = "Could not configure the FrontAPC service %s to run %s; check the service state and try again",
	SERVICE_NOT_STOPPED = "The FrontAPC service %s did not stop (state %s); no file was changed. Stop the service and try again",
	ALREADY_INSTALLED_PATH = "FrontAPC is already installed in %s, and a machine has only one. Install into that directory (upgrade or repair), or uninstall it first",
	SERVICE_OTHER_RECORDED = "FrontAPC is recorded with the service name %s, but this setup only manages a service named FrontAPC, so the service cannot be told to be FrontAPC's; nothing was changed. Uninstall that installation with its own setup, or delete HKLM\\Software\\FrontAPC, and try again",
	SERVICE_UNCERTAIN = "Cannot tell which Windows services use this install path. Nothing was changed; see the setup log for the cause, remove it and try again",
	SERVICE_OWN_UNREADABLE = "Cannot read the registry key of the Windows service %s, so it cannot be told to be this installation's; nothing was changed. Check that key's permissions and try again",
	SERVICE_OTHER = "The Windows service %s (%s) refers to %s, but FrontAPC's service is only ever named FrontAPC, so it cannot be told to be FrontAPC's; nothing was changed. Check that service: if an early FrontAPC installation left it, uninstall that with its own setup; if it belongs to other software, choose another install path",
	SERVICE_UNVERIFIED = "Cannot verify whether the Windows service %s (%s) refers to %s (an unexpanded environment variable, a . or .. component, or the FrontAPC service running something other than this KeelHost.exe); nothing was changed. Check that service's configuration and try again",
	SERVICE_UNRECORDED = "FrontAPC's record has no service name while the service %s refers to %s, so it cannot be told to be FrontAPC's; nothing was changed. Restore ServiceName under HKLM\\Software\\FrontAPC, or delete that service, and try again",
	PATH_OVERLAPS = "The install path %s overlaps the install path %s of another product; choose another directory",
	PATH_NOT_EMPTY = "The install path %s already holds files that are not FrontAPC's (%s). Choose an empty or new directory",
	PATH_NOT_PROVEN = "FrontAPC is recorded in %s, but the directory has no matching install marker %s and the recorded service does not run from it, so its files cannot be proven FrontAPC's. Check the directory, empty it and try again, or choose another one",
	REGISTRY_FAILED = "Could not write HKLM\\%s value %s; the installation record is incomplete. Run setup again as an administrator",
	MARKER_FAILED = "Could not write the install marker %s (error %s); no program file was changed. Check the directory's permissions and try again",
	STALE_CLEANUP_FAILED = "Could not remove %s, left by an earlier FrontAPC installation that is gone; no program file was changed. Delete it by hand and try again",
	VC_FAILED = "After installing the VC++ runtime its version is still %s (needs %s). Run %s by hand, then run setup again",
	OPC_FAILED = "The OPC Core Components (%s) are still unusable after installing them. Run %s by hand, then run setup again",
	REQUIRED = "required",
	INSTALLED = "installed",
	INSTALLED_VERSION = "Installed version %s",
	NOTHING_SELECTED = "Select at least one component",
	DECK_FILE_STALE = "Setup finished, but KeelDeck's %s differs from the one in this setup (it may have been in use and not replaced). Close KeelDeck and run setup again to repair it",
	UNKNOWN_COMPONENT = "Unknown component: ",
	UNAVAILABLE_COMPONENT = "Components this installer cannot install: ",
	HINT_ADDED = "Also selected %s (needed by %s)",
	HINT_REMOVED = "Also deselected %s (it needs %s)",
	HINT_MISSING = "Cannot select %s: this installer lacks %s",
	LIST_SEP = ", ",
	HINT_SEP = "; ",
}

local _strResource = _strResourceCN
local _lang = 1  -- index into the {Chinese, English} name pairs below

----------------------------------------------------------------------------------------------------
-- Paths

-- "C:\\Dir\\" -> "C:\\Dir"; forward slashes become backslashes. A drive root keeps its backslash.
local function NormalizePath(path)
    local value = tostring(path or ""):gsub("/", "\\")
    value = value:gsub("\\+$", "")
    if value:match("^%a:$") then value = value .. "\\" end
    return value
end

local function SamePath(a, b)
    return a ~= nil and b ~= nil and NormalizePath(a):lower() == NormalizePath(b):lower()
end

-- An absolute path on a drive ("C:\\..."); UNC and relative paths are refused, since the KeelHost
-- service runs as LocalSystem and cannot use a mapped drive or another machine's share. Only one
-- spelling of a directory is accepted, so that comparing paths as text (SamePath, PathWithin) is
-- comparing directories: no "." or ".." component, no empty one ("\\\\"), none Windows would
-- trim (trailing dot or space), and no 8.3 short name ("PROGRA~1"). Letter case is compared ASCII
-- only: a non-ASCII name differing in case only is taken for another directory (see README).
local function IsLocalAbsolutePath(path)
    local value = tostring(path or ""):gsub("/", "\\")
    if not value:match("^%a:\\") then return false end
    local rest = value:sub(4):gsub("\\$", "")
    if rest == "" then return true end
    for segment in (rest .. "\\"):gmatch("([^\\]*)\\") do
        if segment == "" or segment == "." or segment == ".." or segment:match("[%. ]$")
           or segment:match("~%d") then
            return false
        end
    end
    return true
end

local function Join(dir, name)
    if dir:sub(-1) == "\\" then return dir .. name end
    return dir .. "\\" .. name
end

function ResetInstallPath(installPath)
    _dirInstall = NormalizePath(installPath)
    _dirHost = Join(_dirInstall, "Host")
    _dirTools = Join(_dirInstall, "Tools")
end

local function NonEmpty(value)
    if value == nil or value == true or value == false then return nil end
    value = tostring(value)
    if value == "" then return nil end
    return value
end

-- /path= takes precedence over the recorded FrontAPC install path and the first-install default.
function DefaultInstallPath()
    return NonEmpty(installx.SysGetArg("path"))
        or NonEmpty(installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, PRODUCT_KEY, "InstallPath"))
        or DEFAULT_PATH
end

-- FrontAPC is a single-instance OEM product: its KeelHost service is always named FrontAPC. A
-- fixed name means the uninstaller and a repair never have to work out which service is
-- FrontAPC's from a record that may be incomplete. /service= naming FrontAPC is accepted (scripts
-- written for the first builds); any other name is refused.
function ServiceArgProblem()
    local arg = installx.SysGetArg("service")
    if arg == nil then return nil end
    if type(arg) == "string" and arg:lower() == DEFAULT_SERVICE:lower() then return nil end
    return _strResource.SERVICE_FIXED .. tostring(arg)
end

----------------------------------------------------------------------------------------------------
-- Components
--
-- The component page lists these groups and items. Every item is one INSTALLSOFT archive (res: its
-- ID in resource.h, file name in Install.rc); archives keep their paths relative to the install
-- path, so the installed layout does not depend on what was selected. A group only gathers its
-- items. The skin's controls are grp_<group> and item_<group>_<item>.
--   required  always installed; its checkbox is disabled
--   deps      items installed in the same run so the module and KeelHost DLLs match.
--             Deselecting a dependency also deselects the items that need it.
--   marker    path under the install path that exists once the item is installed
-- An item whose archive this installer does not carry (installx.PackageInfo returns nil) is hidden.
local COMPONENTS = {
    { id = "Common", name = {"公共组件", "Common"}, items = {
        { id = "Runtime", res = 150, required = true, marker = UNINSTALL_EXE,
          name = {"基础运行库", "Runtime"},
          desc = {"VC++ 运行库和卸载程序", "VC++ runtime and the uninstaller"} },
        { id = "OpcCore", res = 151, marker = "Redist\\opc\\GBDA_Install_Prereq_x64.msi",
          name = {"OPC 核心组件", "OPC Core Components"},
          desc = {"OPC DA 接口代理与 OpcEnum。FrontSensor 实例经 opc.da:// 数据源读写 DCS 时需要",
                  "OPC DA proxies and OpcEnum, needed when a FrontSensor instance reads or writes a DCS through an opc.da:// data source"} },
    }},
    { id = "FrontAPC", name = {"FrontAPC", "FrontAPC"}, items = {
        { id = "Server", res = 160, marker = "Host\\modules\\FrontSensor\\kh_frontsensor.dll",
          name = {"FrontSensor 在线服务", "FrontSensor online service"},
          desc = {"FrontAPC 专用的 KeelHost 服务（Windows 服务 FrontAPC，端口 7840/7841）、FrontSensor 模块和默认实例 fs01（端口 7845），以及 FrontAPC 自带的 KeelBase 历史库（实例 kbase01，端口 7842/7843，数据在 Data\\kbase01），fs01 默认归档到这里",
                  "FrontAPC's own KeelHost service (Windows service FrontAPC, ports 7840/7841), the FrontSensor module and the default instance fs01 (port 7845), and FrontAPC's own KeelBase historian (instance kbase01, ports 7842/7843, data in Data\\kbase01) that fs01 archives to by default"} },
        { id = "Python", res = 161, marker = "Host\\modules\\WinPy313\\python\\Lib\\encodings\\__init__.py",
          deps = {"FrontAPC.Server"},
          name = {"Python 脚本运行时", "Python script runtime"},
          desc = {"FrontSensor 实例脚本（初始化、前处理、后处理）用的 Python 3.13 运行时，需要在线服务组件。不装时周期计算照常，脚本返回 PYUNAVAILABLE",
                  "Python 3.13 runtime for FrontSensor instance scripts (init, pre and post). Requires the online service. Without it the periodic computation still runs and scripts report PYUNAVAILABLE"} },
        { id = "KeelDeck", res = 162, marker = DECK_EXE,
          default_on_upgrade = true,
          name = {"KeelDeck 客户端", "KeelDeck client"},
          desc = {"FrontSensor 在线实例和 KeelBase 历史库的组态与监视界面（KeelDeck，只带 FrontSensor 和 KeelBase 插件）",
                  "Configuration and monitoring UI of the FrontSensor online instances and the KeelBase historian (KeelDeck with the FrontSensor and KeelBase plugins only)"} },
        { id = "Modeler", res = 163, marker = MODELER_EXE,
          default_on_upgrade = true,
          name = {"FrontSensor 离线建模", "FrontSensor offline modeler"},
          desc = {"离线建模工具 FrontSensor.exe：导入数据、筛选变量、建模并导出 .ssmdl 模型包",
                  "The offline modeler FrontSensor.exe: import data, select variables, build models and export .ssmdl model packages"} },
        { id = "Tools", res = 164, marker = "Tools\\frontsensorctrl.exe",
          name = {"命令行工具", "Command-line tools"},
          desc = {"frontsensorctrl（实例组态与运维）和 frontsensor_paracmp（并跑比对）",
                  "frontsensorctrl (instance configuration and operation) and frontsensor_paracmp (parallel-run comparison)"} },
    }},
}

local MB = 1024 * 1024
-- A group whose items are only partly selected draws a blue square inside its empty checkbox:
-- a solid patch of the checked checkbox in setup.png (IDB_RES_PNG), scaled into the middle.
local PARTIAL_IMAGE = "res='130' restype='png' source='602,3,606,7' dest='5,5,13,13'"

local _order = {}      -- items in page order
local _items = {}      -- "Group.Item" -> item
local _selected = {}   -- "Group.Item" -> true when it is to be installed in this run
local _installed = {}  -- "Group.Item" -> true when its marker exists under the install path
local _hint = nil      -- what the last click selected or deselected besides the clicked item
local _argError = nil  -- unknown names in /components, a bad /service or /path

local function L(pair)
    return pair[_lang] or pair[1]
end

local function FormatSize(bytes)
    if bytes >= 1024 * MB then
        return string.format("%.1f GB", bytes / (1024 * MB))
    end
    return string.format("%d MB", math.max(1, math.ceil(bytes / MB)))
end

-- true: always selected (required); nil: up to the user.
local function LockedState(item)
    if item.required then return true end
    return nil
end

local function GroupById(groupId)
    for _, group in ipairs(COMPONENTS) do
        if group.id:lower() == tostring(groupId):lower() then return group end
    end
end

function RefreshInstalledComponents()
    for _, item in ipairs(_order) do
        _installed[item.key] = installx.FilePathExists(Join(_dirInstall, item.marker)) == true
        if LockedState(item) ~= nil or item.info == nil then
            _selected[item.key] = (LockedState(item) == true and item.info ~= nil) or nil
        end
    end
end

-- Components this setup recorded when it installed FrontAPC into the current install path, when
-- the record is proven to describe it (RecordProvesPath: an upgrade). A stale record of the same
-- path is replaced by a fresh install, whose defaults are all components.
local function RecordedComponents()
    local recorded, any = {}, false
    if not RecordProvesPath(_dirInstall) then
        return recorded, false
    end
    for _, item in ipairs(_order) do
        if NonEmpty(installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, COMPONENTS_KEY, item.key)) then
            recorded[item.key] = true
            any = true
        end
    end
    return recorded, any
end

-- Reads which archives the installer carries and what is installed, and selects the defaults:
-- all available components on a first install, and the recorded selection plus KeelDeck on upgrades.
function LoadComponents()
    _order, _items, _selected, _installed, _hint = {}, {}, {}, {}, nil
    for _, group in ipairs(COMPONENTS) do
        group.control = "grp_" .. group.id
        for _, item in ipairs(group.items) do
            item.group = group
            item.key = group.id .. "." .. item.id
            item.control = "item_" .. group.id .. "_" .. item.id
            item.info = installx.PackageInfo(item.res)
            if item.info == nil then
                installx.LogPrint("Component " .. item.key .. " not in this installer (resource " .. item.res .. ")")
            end
            table.insert(_order, item)
            _items[item.key] = item
        end
    end
    RefreshInstalledComponents()
    local recorded, upgrade = RecordedComponents()
    for _, item in ipairs(_order) do
        if item.info and LockedState(item) == nil and (not upgrade or recorded[item.key] or item.default_on_upgrade) then
            -- SelectComponent leaves items with unavailable dependencies unchecked.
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
            if depItem == nil or depItem.info == nil then
                if notes then table.insert(notes.missing, {key, dep}) end
                return false
            end
        end
        _selected[key] = true
        for _, dep in ipairs(item.deps or {}) do
            if not _selected[dep] then
                SelectComponent(dep, true, notes)
                if notes then table.insert(notes.added, {dep, key}) end
            end
        end
    else
        if not _selected[key] then return true end
        _selected[key] = nil
        for _, other in ipairs(_order) do
            if _selected[other.key] and DependsOn(other, key) then
                SelectComponent(other.key, false, notes)
                if notes then table.insert(notes.removed, {other.key, key}) end
            end
        end
    end
    return true
end

-- "all", "none" or "partial", over the items the user can have: a required item counts as selected.
function ComponentGroupState(groupId)
    local group = GroupById(groupId)
    local total, chosen = 0, 0
    for _, item in ipairs(group and group.items or {}) do
        if item.info then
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
-- (no archive for it or for one of its dependencies).
function ApplyComponentArg(text)
    _selected = {}
    for _, item in ipairs(_order) do
        if item.info and LockedState(item) == true then _selected[item.key] = true end
    end
    local unknown, unavailable = {}, {}
    for token in tostring(text):gmatch("[^,;%s]+") do
        local wanted = token:lower()
        local found = false
        for _, item in ipairs(_order) do
            if item.group.id:lower() == wanted or item.key:lower() == wanted then
                found = true
                if not SelectComponent(item.key, true) and not _installed[item.key] then
                    table.insert(unavailable, item.key)
                end
            end
        end
        if not found then table.insert(unknown, token) end
    end
    return unknown, unavailable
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
                    if not _selected[dep] then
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
-- overwritten (only its growth), and room for the FrontSensor instance's project, history and
-- logs in Data\.
local INSTANCE_DATA_BYTES = 200 * MB
function ComponentSpaceNeeded()
    local need = 100 * MB
    for _, item in ipairs(ComponentPlan()) do
        if _installed[item.key] then
            need = need + item.info.size // 10
        else
            need = need + item.info.size
        end
    end
    if ComponentSelected("FrontAPC.Server") and not _installed["FrontAPC.Server"] then
        need = need + INSTANCE_DATA_BYTES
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
    if _installed[item.key] then
        local version = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, COMPONENTS_KEY, item.key)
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
        SetAttribute(group.control, "foreimage", state == "partial" and PARTIAL_IMAGE or "")
    end
    installx.DuiText("compbackbtn", _strResource.COMPONENTS_BACK)
    installx.DuiText("comphintlab", _hint or "")
    installx.DuiTextColor("comphintlab", 0xFF5DA5FF)
    local need, free = ComponentSpaceNeeded(), FreeSpaceAt(_dirInstall)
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
    installx.DuiSetBkImage("mainlayout", MAIN_BACKGROUND)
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
    installx.DuiSetBkImage("mainlayout", "")
    RefreshComponentPage()
end

function OnInitialize()
	local acp = installx.SysACP()
	if acp == 936 then
		_strResource, _lang = _strResourceCN, 1
	else
		_strResource, _lang = _strResourceEN, 2
	end
	installx.LogPrint("ACP: ", acp)

	local problems = {}
	local path = DefaultInstallPath()
	if not IsLocalAbsolutePath(path) then
		table.insert(problems, _strResource.BAD_PATH .. tostring(path))
		path = DEFAULT_PATH
	end
	ResetInstallPath(path)
	installx.DuiText("pathedit", _dirInstall)

	_serviceName = DEFAULT_SERVICE
	local serviceProblem = ServiceArgProblem()
	if serviceProblem then table.insert(problems, serviceProblem) end
	installx.LogPrint("Install path " .. _dirInstall .. ", KeelHost service " .. _serviceName)

	LoadComponents()
	local arg = installx.SysGetArg("components")
	if type(arg) == "string" then
		local unknown, unavailable = ApplyComponentArg(arg)
		if #unknown > 0 then
			table.insert(problems, _strResource.UNKNOWN_COMPONENT .. table.concat(unknown, ", "))
		end
		if #unavailable > 0 then
			table.insert(problems, _strResource.UNAVAILABLE_COMPONENT .. table.concat(unavailable, ", "))
		end
	end
	if #problems > 0 then
		-- A silent install refuses to start rather than install something else than asked; with
		-- the page the user can correct the selection or the path.
		_argError = table.concat(problems, _strResource.HINT_SEP)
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
        local installPath = installx.FilePathChoose(_strResource.CHOOSE_INSTALL_PATH, _dirInstall)
        if installPath ~= nil and installPath ~= "" then
            if not IsLocalAbsolutePath(installPath) then
                ErrorHint(_strResource.BAD_PATH .. installPath)
                return
            end
            ResetInstallPath(installPath)
            installx.DuiText("pathedit", _dirInstall)
            -- Installed components, and so dependencies and space, belong to the install path.
            RefreshInstalledComponents()
            local notes = NewNotes()
            ReconcileComponentDependencies(notes)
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
        installx.DuiText("portcontent", RES.LICENSE)
        installx.DuiSetBkImage("mainlayout", "")
    elseif (btnName == "starinstallbtn") then
        StartSetup()
    elseif (btnName == "starusebtn") then
        _FinishInstall()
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
    -- Once the user picks components, a bad /components argument no longer matters; a bad /path was
    -- already replaced by the default. A /service= naming another service keeps refusing.
    if _argError and not ServiceArgProblem() then
        _argError = nil
        installx.DuiVisible("errortiplab", false)
    end
    local notes = NewNotes()
    if groupId then
        SelectComponentGroup(groupId, notes)
    else
        SelectComponent(groupOfItem .. "." .. itemId, isSelected, notes)
    end
    _hint = DescribeNotes(notes)
    RefreshComponentPage()
end

local _lastPercent = 0   -- prevents progress bar going backwards during parallel extraction
local _unzipTotal = 0    -- unpacked bytes of the archives being extracted
local _unzipDone = 0

-- Extraction runs from 5% to 92%, by unpacked bytes over all selected archives: one message per
-- archive entry, nCurrentSize being that entry's size.
function OnUnzipProgress(nNotifyID, nTotalFileNum, nCurFileIndex, nTotalSize, nCurrentSize)
	-- The completion callback (-1) does not move the bar; PostSetup takes it from here.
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

	installx.DuiProgress("installprogress", percent, _strResource.LOADING  .. " " .. percent .. "%" )
end

-- Returns false and the message to show when the system drive or the install path lacks space.
function CheckDiskSpace()
    local freeSystemSpace = installx.DiskFreeSpace("")
    if (freeSystemSpace ~= nil and freeSystemSpace <= 10*1024*1024) then
        return false, _strResource.SPACE_NOT_ENOUGH
    end
    -- An unknown free space (the drive cannot be queried) does not block the install.
    local need, free = ComponentSpaceNeeded(), FreeSpaceAt(_dirInstall)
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
-- The KeelHost service

local function ServiceKey(name)
    return "SYSTEM\\CurrentControlSet\\Services\\" .. name
end

local function ServiceExists(name)
    return installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, ServiceKey(name), "") ~= nil
end

local function ServiceRunning(name)
    local state = installx.ServiceState(name)
    return state == "running" or state == "start_pending" or state == "continue_pending"
end

-- A service of that name is fine when it does not exist or runs the KeelHost of this install path
-- (ServiceRunsHost, on the scan CheckInstallPathOwnership just made). Anything else belongs to
-- another installation, which this setup must neither stop nor replace, or cannot be told.
function CheckServiceOwner()
    local scan, _, kind = ServiceScan(_dirHost)
    if scan == nil then
        return false, ServiceScanProblem(_strResource, kind)
    end
    local run = ServiceRunsHost(scan)
    if run == "absent" or run == "keelhost" or run == "hostvm" then
        return true
    end
    if run == "elsewhere" then
        return false, string.format(_strResource.SERVICE_TAKEN, _serviceName, scan.own.image)
    end
    return false, string.format(_strResource.SERVICE_UNVERIFIED, _serviceName, "ImagePath = " .. scan.own.image, _dirHost)
end

-- Running (or still starting) now and for the next SERVICE_SETTLE_SECONDS.
local SERVICE_SETTLE_SECONDS = 5
function ServiceStaysRunning(name)
    for _ = 1, SERVICE_SETTLE_SECONDS do
        if not ServiceRunning(name) then return false end
        installx.Sleep(1000)
    end
    return ServiceRunning(name)
end

local function HostCommand(args, waitSec)
    installx.LogPrint(HOST_EXE .. " " .. args)
    installx.ProcessExecute("\"" .. Join(_dirHost, HOST_EXE) .. "\" " .. args, true, waitSec or 60)
end

-- KeelHost registers its service with the service name as display name and no description, so the
-- Services console would show nothing about the product. Give the service FrontAPC's display name and
-- description with System32's sc.exe (a full path: the setup runs from a temporary directory, where a
-- planted sc.exe would otherwise come first). Cosmetic: a failure is logged and setup goes on.
local CSIDL_SYSTEM = 0x0025  -- not in install_base.lua's CSIDL table
local SERVICE_DISPLAY_NAME = "FrontAPC Server"
local SERVICE_DESCRIPTION = "FrontAPC soft-sensor online server (FrontSensor engine)."
function DescribeService(name)
    local systemDir = NonEmpty(installx.FilePathGetSpecialLocation(CSIDL_SYSTEM))
    if not systemDir then
        installx.LogPrint("No system directory, service " .. name .. " keeps KeelHost's display name")
        return
    end
    local sc = '"' .. Join(systemDir, "sc.exe") .. '" '
    local display = SERVICE_DISPLAY_NAME
    installx.LogPrint("Describe service " .. name .. ": " .. display)
    installx.ProcessExecute(sc .. 'config "' .. name .. '" DisplayName= "' .. display .. '"', true, 60)
    installx.ProcessExecute(sc .. 'description "' .. name .. '" "' .. SERVICE_DESCRIPTION .. '"', true, 60)
end

-- The install path holds a LocalSystem service, so only SYSTEM and Administrators may change
-- anything in it: below C:\ every user may create folders and files, and a module or keelhost.d
-- fragment someone added would run as SYSTEM. installx.FilePathSecure creates the path as needed,
-- refuses a junction on the way or inside, a directory another user owns, and in an existing path
-- any file or directory another user owns (one planted before this setup ran), and gives the tree
-- Administrators as owner and a protected DACL (Users read & execute). Data\, where the instances
-- keep their configs and tokens, does not give Users even that, at no point: it is a private
-- subdirectory of the install path's call, and a call of its own creates it for the database.
-- Returns true, or false, the offending path and the Win32 error.
function SecureInstallPath()
    installx.LogPrint("Secure " .. _dirInstall .. " ...")
    local secured, problem, code = installx.FilePathSecure(_dirInstall, true, {"Data"})
    if not secured then
        return false, problem, code
    end
    local data = Join(_dirInstall, "Data")
    if ComponentSelected("FrontAPC.Server") and not installx.FilePathExists(data) then
        return installx.FilePathSecure(data, false)
    end
    return true
end

-- Stop programs whose files will be replaced before stopping the service. If a program remains
-- open, leave the service running and report the problem before extraction can prompt for a retry.
-- The programs of each component that may be running from the install path.
local COMPONENT_PROGRAMS = {
    ["FrontAPC.KeelDeck"] = {DECK_EXE},
    ["FrontAPC.Modeler"] = {MODELER_EXE},
    ["FrontAPC.Tools"] = {"Tools\\frontsensorctrl.exe", "Tools\\frontsensor_paracmp.exe"},
    -- What may still run from Host\ once the service has stopped: KeelHost (also as a worker), the
    -- legacy HostVM.exe, the FrontSensor script host, and the protected KeelBase worker's launcher
    -- and KeelHost copy.
    ["FrontAPC.Server"] = {"Host\\KeelHost.exe", "Host\\HostVM.exe", "Host\\modules\\FrontSensor\\frontsensor_scripthost.exe",
                           "Host\\modules\\KeelBase\\guarded\\release\\keelbaseguard.exe",
                           "Host\\modules\\KeelBase\\guarded\\release\\KeelHost.exe"},
}

local function StopPrograms(key)
    for _, relative in ipairs(COMPONENT_PROGRAMS[key]) do
        local path = Join(_dirInstall, relative)
        local stopped, code = installx.ProcessStopAtPath(path)
        if not stopped then
            return false, string.format(_strResource.PROCESS_NOT_STOPPED, path, code)
        end
    end
    return true
end

-- "service stop" waits for the service, but does not report whether it stopped: poll the service
-- control manager. Absent (nil) counts as stopped; "unknown" (not queryable) does not.
local SERVICE_STOP_WAIT_SECONDS = 30
function WaitServiceStopped(name)
    local state
    for _ = 1, SERVICE_STOP_WAIT_SECONDS do
        state = installx.ServiceState(name)
        if state == nil or state == "stopped" then return true end
        installx.Sleep(1000)
    end
    state = installx.ServiceState(name)
    return state == nil or state == "stopped", state
end

-- Stop programs whose files will be replaced before stopping the service. Every step is checked
-- before extraction starts: a program that stays open or a service that does not stop fails setup
-- with nothing changed, so running it again (or stopping the program first) is the retry.
function StopSelectedComponents()
    for _, key in ipairs({"FrontAPC.KeelDeck", "FrontAPC.Modeler", "FrontAPC.Tools"}) do
        if ComponentSelected(key) then
            local stopped, stopError = StopPrograms(key)
            if not stopped then return false, stopError end
        end
    end
    if not ComponentSelected("FrontAPC.Server") then
        return true
    end

    -- Stop the service and its workers, keeping the service configuration for the upgrade. Only
    -- this install path's service gets here (CheckServiceOwner).
    local state = installx.ServiceState(_serviceName)
    if state ~= nil and state ~= "stopped" then
        local keelhostExe = Join(_dirHost, HOST_EXE)
        local legacyExe = Join(_dirHost, "HostVM.exe")
        if state == "unknown" then
            return false, string.format(_strResource.SERVICE_NOT_STOPPED, _serviceName, state)
        elseif installx.FilePathExists(keelhostExe) or not installx.FilePathExists(legacyExe) then
            HostCommand("service stop " .. _serviceName, 120)
        else
            installx.LogPrint("HostVM.exe service stop " .. _serviceName)
            installx.ProcessExecute("\"" .. legacyExe .. "\" service stop " .. _serviceName, true, 120)
        end
        local stopped, now = WaitServiceStopped(_serviceName)
        if not stopped then
            return false, string.format(_strResource.SERVICE_NOT_STOPPED, _serviceName, tostring(now))
        end
    end
    return StopPrograms("FrontAPC.Server")
end

----------------------------------------------------------------------------------------------------
-- Which install path is FrontAPC's
--
-- FrontAPC is a single-instance product: one install path, one service, one set of registry
-- entries, shortcuts and uninstaller. The uninstaller removes the program directories of the
-- recorded install path, so this setup only ever puts them into a directory that is provably
-- FrontAPC's, and never into one that overlaps another product's install path:
--   upgrade  the recorded path, holding the install marker (INSTALL_MARKER) whose id the record
--            names, or held by the recorded service; the record is kept and extended
--   fresh    no record, or a record whose installation is gone (neither its marker nor its service
--            is there); the directory holds nothing but Data\ (and a marker an uninstall could not
--            delete). A stale record is cleared first: its components, its PATH entry and its
--            shortcuts belonged to the installation that is gone, not to this one.
-- Uninstall\UnInstall.exe is no evidence: KeelBaseSetup's uninstaller has the same name.

local INSTALL_MARKER = "FrontAPC.install"  -- "FrontAPC <InstallId>", at the top of the install path
local ENV_KEY = "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment"
local PATH_RECORD = "ToolsPathAdded"  -- "1": this setup added <install>\Tools to PATH; the uninstaller removes only then
local SHORTCUT_RECORDS = {"DesktopShortcut", "DesktopModelerShortcut", "StartMenuDeckShortcut",
                          "StartMenuModelerShortcut", "StartMenuUninstallShortcut"}

local function ProductValue(name)
    return NonEmpty(installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, PRODUCT_KEY, name))
end

local function RecordedInstallPath()
    return ProductValue("InstallPath")
end

local function RecordedServiceName()
    return ProductValue("ServiceName") or DEFAULT_SERVICE
end

-- Writes a value and reads it back. Returns true, or false and the message.
local function SetChecked(key, name, value)
    local hklm = HRootKey.HKEY_LOCAL_MACHINE
    if installx.RegSetValue(hklm, key, name, value) and installx.RegGetValue(hklm, key, name) == value then
        return true
    end
    return false, string.format(_strResource.REGISTRY_FAILED, key, name)
end

local function MarkerText(id)
    return PRODUCT .. " " .. id .. "\n"
end

-- The install marker in dir names the recorded installation.
local function MarkerMatches(dir)
    local id = ProductValue("InstallId")
    if id == nil or dir == nil then return false end
    local text = installx.FileReadText(Join(NormalizePath(dir), INSTALL_MARKER))
    return text == MarkerText(id)
end

-- The recorded service runs the KeelHost of dir (ServiceRunsHost; the record names no other
-- service, or ServiceOwnershipProblem stops setup).
local function RecordedServiceRunsFrom(dir)
    local name = RecordedServiceName()
    if name == nil or name:lower() ~= DEFAULT_SERVICE:lower() then return false end
    local run = ServiceRunsHost(ServiceScan(Join(NormalizePath(dir), "Host")))
    return run == "keelhost" or run == "hostvm"
end

-- The record names dir and its marker or its service proves it: setup upgrades it.
function RecordProvesPath(dir)
    local recorded = RecordedInstallPath()
    return recorded ~= nil and SamePath(recorded, dir) and (MarkerMatches(dir) or RecordedServiceRunsFrom(dir))
end

-- The recorded installation is still there: its marker, or a service of the recorded name (whatever
-- it runs: a service is never taken over). A record whose installation was deleted by hand does not
-- block a new one.
function RecordedInstallationLive()
    local path = RecordedInstallPath()
    if path == nil then return false end
    return MarkerMatches(path) or ServiceExists(RecordedServiceName())
end

-- Install paths other products record. FrontAPC's must neither be one of them, nor lie inside one
-- (that product's uninstaller may remove its whole tree), nor contain one.
local FOREIGN_INSTALL_PATHS = {
    {"Software\\TaijiControl", "InstallPath"},            -- TaijiMPC 5/6 and the products below it
    {"Software\\TaijiControl\\KeelBase", "InstallPath"},  -- KeelBaseSetup
    {"Software\\ZJU", "InstallPath"},                     -- Rto
}

-- path equals dir or lies below it.
local function PathWithin(path, dir)
    local p, d = NormalizePath(path):lower(), NormalizePath(dir):lower()
    if p == d then return true end
    if d:sub(-1) ~= "\\" then d = d .. "\\" end
    return p:sub(1, #d) == d
end

-- The other product whose install path overlaps dir, or nil.
local function ForeignOverlap(dir)
    for _, key in ipairs(FOREIGN_INSTALL_PATHS) do
        local other = NonEmpty(installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, key[1], key[2]))
        -- A drive root recorded by another product would rule out the whole drive; the emptiness
        -- check already refuses installing into the root itself.
        if other and other:match("^%a:[\\/]") and not NormalizePath(other):match("^%a:\\$")
           and (PathWithin(dir, other) or PathWithin(other, dir)) then
            return NormalizePath(other)
        end
    end
end

-- dir is missing or holds nothing but Data\ and the install marker. Returns true, or false and the
-- message.
local function CheckPathEmpty(dir)
    if not installx.FilePathExists(dir) then return true end
    local files, filesError = installx.FilePathListFiles(dir)
    local dirs, dirsError = installx.FilePathListDirs(dir)
    if files == nil or dirs == nil then
        return false, string.format(_strResource.PATH_NOT_EMPTY, dir, "error " .. tostring(filesError or dirsError))
    end
    local foreign = {}
    for _, name in ipairs(files) do
        if name:lower() ~= INSTALL_MARKER:lower() then table.insert(foreign, name) end
    end
    for _, name in ipairs(dirs) do
        if name:lower() ~= "data" then table.insert(foreign, name .. "\\") end
    end
    if #foreign > 0 then
        table.sort(foreign)
        return false, string.format(_strResource.PATH_NOT_EMPTY, dir, table.concat(foreign, ", ", 1, math.min(#foreign, 5)))
    end
    return true
end

-- Which services can be FrontAPC's
--
-- Setup and the uninstaller only touch Host\ when no service other than FrontAPC can be running it,
-- and only stop, reconfigure or remove the FrontAPC service when it runs this Host\'s KeelHost.
-- FrontAPC's service ownership is certain only when the record's ServiceName reads as FrontAPC, or
-- is absent with no service referring to Host\ at all, no service other than FrontAPC refers to
-- Host\ or may do so, and a FrontAPC service referring to Host\ runs exactly Host\KeelHost.exe (or
-- an early build's Host\HostVM.exe). Anything else (the name cannot be read, the record names
-- another service, another service refers or may refer to Host\, the record lacks the name while a
-- service refers to Host\, FrontAPC refers to Host\ but runs something else there, the services
-- cannot be listed completely) stops setup and the uninstaller before anything is changed.
--
-- One scan answers every one of these questions, in setup and in the uninstaller alike, through
-- ServiceRunsHost and ServiceOwnershipProblem below: nothing else reads ImagePath. The uninstaller
-- scans again before it deletes Host\ and deletes nothing while any service still refers to it.
--
-- The scan is one run of System32's Windows PowerShell reading the registry under
-- HKLM\SYSTEM\CurrentControlSet\Services (installx cannot list registry subkeys; reg.exe's text is
-- localized, does not expand variables and is too long for ProcessCaptureOutput's 64 KiB, and
-- sc.exe qc would mean one localized run per service and only shows ImagePath). It reads every
-- string value of every service key and its subkeys, expands %VARIABLES% whatever the value's type
-- (REG_EXPAND_SZ or not: matching too much only stops setup), and prints those that hold the name of
-- Host\'s parent (or its 8.3 short name), the FrontAPC service's expanded ImagePath, the short names
-- of the existing parts of Host\'s path, and every key it could not open. Lua then looks in each
-- value for Host\'s path itself, whole path components only, in any spelling that names the same
-- directory: either slash, any case (ASCII), 8.3 short names, trailing dots and spaces, \\?\ and
-- \??\ prefixes, the C$ admin share, and, each path of a value resolved on its own, doubled
-- separators, . and .. components (ResolvedNamesDir). Resolving only adds: a value naming Host\ as
-- written or once resolved counts. Another service's value that cannot be checked (an unexpanded
-- %VARIABLE% left before a path) is written to the log and otherwise left out, so that a stray
-- variable in some unrelated service's settings stops nothing. The FrontAPC service stays strict:
-- such a value of its own, or one with . / .. components or doubled separators, counts as maybe
-- referring to Host\, and ServiceRunsHost then cannot tell what it runs (so Host\ is not deleted).
--
-- A key (or value) the scan cannot read, whatever the reason (access denied, a read error, deleted
-- meanwhile), is written to the log with its full name and otherwise left out: only what can be
-- read decides whether a service refers to Host\. Windows locks keys even against administrators,
-- and which ones differs from machine to machine, so refusing on them would stop setup on machines
-- nobody has seen. The one exception is the FrontAPC service's own key: when it exists but cannot
-- be opened, setup and the uninstaller could neither tell whether it runs this Host\ nor leave it
-- alone safely (setup would have to replace it, the uninstaller remove it or leave it running Host\
-- after deleting it), so that alone stops them. Its subkeys (Security, say) are logged like any
-- other. The output is UTF-8, one tab-separated record per line ending with counts; a line that
-- does not parse, a missing or wrong count or incomplete output leaves the services unknown. Not
-- handled: junctions, symbolic links and SUBST drives leading into Host\.

local SERVICE_SCAN = [[
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
$out = New-Object Text.StringBuilder
function Esc([string]$s) { $s.Replace('%', '%25').Replace("`t", '%09').Replace("`r", '%0D').Replace("`n", '%0A') }
function Put([string]$s) { [void]$out.Append($s).Append("`n") }
$dir = '@DIR@'
$own = '@SERVICE@'
$segs = @($dir.Substring(3).Split([char]'\') | Where-Object { $_ -ne '' })
$fso = New-Object -ComObject Scripting.FileSystemObject
$keys = New-Object 'Collections.Generic.List[string]'
$pick = [Math]::Max(0, $segs.Count - 2)
$p = $dir.Substring(0, 3)
for ($i = 0; $i -lt $segs.Count; $i++) {
  $p = [IO.Path]::Combine($p, $segs[$i]); $short = $null
  if ([IO.Directory]::Exists($p)) { $short = [string]$fso.GetFolder($p).ShortName; Put ("A`t" + ($i + 1) + "`t" + (Esc $short)) }
  if ($i -eq $pick) { $keys.Add($segs[$i]); if ($short) { $keys.Add($short) } }
}
$script:values = 0; $script:unknown = 0; $script:locked = 0
function Hit([string]$t) { foreach ($k in $keys) { if ($t.IndexOf($k, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true } }; return $false }
function Why($err) {
  $e = $err.Exception; while ($e.InnerException) { $e = $e.InnerException }
  if ($e -is [Security.SecurityException] -or $e -is [UnauthorizedAccessException]) { return 'denied' }
  if ($e -is [IO.IOException] -and $e.HResult -eq -2147024891) { return 'denied' }
  return 'error'
}
function Skip([string]$svc, [string]$rel, [string]$why) { Put ("D`t" + (Esc $svc) + "`t" + (Esc $rel) + "`t" + $why); $script:locked++ }
function Open($parent, [string]$name, [string]$svc, [string]$rel) {
  try { $c = $parent.OpenSubKey($name) } catch { Skip $svc $rel (Why $_); return $null }
  if (-not $c) { Skip $svc $rel 'gone' }
  return $c
}
function Walk($key, [string]$svc, [string]$rel) {
  try { $vals = @($key.GetValueNames()) } catch { Skip $svc $rel (Why $_); $vals = @() }
  foreach ($v in $vals) {
    $at = $v; if ($rel) { $at = $rel + '\' + $v }
    try {
      $kind = $key.GetValueKind($v)
      if ($kind -ne 'String' -and $kind -ne 'ExpandString' -and $kind -ne 'MultiString') { continue }
      $texts = @($key.GetValue($v, $null, 'DoNotExpandEnvironmentNames'))
    } catch { Skip $svc $at (Why $_); continue }
    foreach ($t in $texts) {
      $x = [Environment]::ExpandEnvironmentVariables([string]$t)
      if ($x -match '%[^%\s]+%[\\/]') { Put ("U`t" + (Esc $svc) + "`t" + (Esc $at) + "`t" + (Esc $x)); $script:unknown++ }
      elseif (Hit $x) { Put ("V`t" + (Esc $svc) + "`t" + (Esc $at) + "`t" + (Esc $x)); $script:values++ }
    }
  }
  try { $subs = @($key.GetSubKeyNames()) } catch { Skip $svc $rel (Why $_); $subs = @() }
  foreach ($s in $subs) {
    $sub = $s; if ($rel) { $sub = $rel + '\' + $s }
    $c = Open $key $s $svc $sub
    if ($c) { Walk $c $svc $sub; $c.Close() }
  }
}
$root = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Services')
$names = $root.GetSubKeyNames()
foreach ($name in $names) { $k = Open $root $name $name ''; if ($k) { Walk $k $name ''; $k.Close() } }
try {
  $k = $root.OpenSubKey($own)
  if ($k) {
    $image = $k.GetValue('ImagePath', $null, 'DoNotExpandEnvironmentNames'); $kind = 'none'
    if ($null -ne $image) { $kind = [string]$k.GetValueKind('ImagePath'); $image = [Environment]::ExpandEnvironmentVariables([string]$image) } else { $image = '' }
    $rec = "I`t1`t" + $kind + "`t" + (Esc $image); $k.Close()
  } else { $rec = "I`t0`t`t" }
} catch { $rec = "I`tD`t" + (Why $_) + "`t" }
Put $rec
Put ("E`t" + $names.Count + "`t" + $script:values + "`t" + $script:unknown + "`t" + $script:locked)
$o = [Console]::OpenStandardOutput(); $b = (New-Object Text.UTF8Encoding $false).GetBytes($out.ToString()); $o.Write($b, 0, $b.Length); $o.Flush()
]]

-- text (UTF-8) as UTF-16LE in base64, for -EncodedCommand; nil when text is not valid UTF-8.
local function EncodeCommand(text)
    local units, i = {}, 1
    while i <= #text do
        local c = text:byte(i)
        local n, code = 0, c
        if c >= 0xF0 and c <= 0xF4 then n, code = 3, c & 0x07
        elseif c >= 0xE0 then n, code = 2, c & 0x0F
        elseif c >= 0xC2 and c < 0xE0 then n, code = 1, c & 0x1F
        elseif c >= 0x80 then return nil end
        for k = 1, n do
            local b = text:byte(i + k)
            if b == nil or b < 0x80 or b > 0xBF then return nil end
            code = (code << 6) | (b & 0x3F)
        end
        if (n == 2 and code < 0x800) or (n == 3 and (code < 0x10000 or code > 0x10FFFF))
           or (code >= 0xD800 and code <= 0xDFFF) then return nil end
        if code >= 0x10000 then
            code = code - 0x10000
            table.insert(units, 0xD800 | (code >> 10))
            table.insert(units, 0xDC00 | (code & 0x3FF))
        else
            table.insert(units, code)
        end
        i = i + n + 1
    end
    local bytes = {}
    for _, u in ipairs(units) do bytes[#bytes + 1] = string.char(u & 0xFF, u >> 8) end
    local data = table.concat(bytes)
    local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    local out = {}
    for j = 1, #data, 3 do
        local a, b, c = data:byte(j, j + 2)
        local v = (a << 16) | ((b or 0) << 8) | (c or 0)
        local s = {}
        for k = 0, 3 do
            local idx = (v >> (18 - 6 * k)) & 0x3F
            s[k + 1] = alphabet:sub(idx + 1, idx + 1)
        end
        if c == nil then s[4] = "=" end
        if b == nil then s[3] = "=" end
        out[#out + 1] = table.concat(s)
    end
    return table.concat(out)
end

local function Unescape(s)
    return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

-- A character that ends a path component in a service's command line or setting.
local function EndsComponent(text, at)
    local ch = text:sub(at, at)
    return ch == "" or ch:find("^[\\\"'%s,;|<>=]") ~= nil
end

-- Where the component name (or one of alts) starts text at pos ends, allowing trailing dots and
-- spaces, which Windows drops; nil when it does not end a component there.
local function MatchComponent(text, pos, names)
    for _, name in ipairs(names) do
        if name ~= "" and text:sub(pos, pos + #name - 1) == name then
            local after = pos + #name
            local stop = after
            while text:sub(stop, stop):find("^[%. ]") do stop = stop + 1 end
            if stop > after and (text:sub(stop, stop) == "\\" or text:sub(stop, stop) == "") then return stop end
            if EndsComponent(text, after) then return after end
        end
    end
    return nil
end

-- Where dir's components (lowercased, each a list of spellings), starting at pos just after a
-- drive root, end in text; nil when text does not name dir there.
local function MatchDirAt(text, pos, segments)
    for i, names in ipairs(segments) do
        local stop = MatchComponent(text, pos, names)
        if stop == nil then return nil end
        if i == #segments then return stop end
        if text:sub(stop, stop) ~= "\\" then return nil end
        pos = stop + 1
    end
end

-- The drive roots for drive in text: "c:\", or "c$\" of a share; each as the position after it.
local function DriveRoots(text, drive)
    local found = {}
    for _, root in ipairs({drive .. ":\\", drive .. "$\\"}) do
        local from = 1
        while true do
            local s = text:find(root, from, true)
            if s == nil then break end
            from = s + 1
            if s == 1 or not text:sub(s - 1, s - 1):find("^[%w]") then table.insert(found, s + #root) end
        end
    end
    return found
end

-- The normalized form every comparison uses: backslashes, ASCII lower case.
local function ScanText(text)
    return (tostring(text):gsub("/", "\\"):lower())
end

-- text (ScanText) names dir or something below it.
local function NamesDir(text, drive, segments)
    for _, pos in ipairs(DriveRoots(text, drive)) do
        if MatchDirAt(text, pos, segments) then return true end
    end
    return false
end

-- A . or .. component may lead back into dir.
local function HasDotComponent(text)
    return text:find("\\%.%.?\\") or text:find("\\%.%.?[\"'%s]") or text:find("\\%.%.?$")
end

-- Whether one path (ScanText, the part just after a drive root) names dir or something below it once
-- resolved as Windows resolves it: empty components (doubled separators) and "." dropped, ".." taking
-- back the component before it but never going above the root, trailing dots and spaces of a
-- component ignored. Only ever adds to NamesDir: whatever names dir as written still does.
local function PathNamesDir(path, segments)
    local stack = {}
    for part in path:gmatch("[^\\]+") do
        if part == ".." then
            stack[#stack] = nil
        elseif part ~= "." then
            local trimmed = part:gsub("[%. ]+$", "")
            table.insert(stack, trimmed ~= "" and trimmed or part)
        end
    end
    if #stack < #segments then return false end
    for i, names in ipairs(segments) do
        local found = false
        for _, name in ipairs(names) do
            if stack[i] == name then found = true break end
        end
        if not found then return false end
    end
    return true
end

-- text (ScanText) names dir once its paths are resolved (PathNamesDir), each path on its own: a path
-- starts at a drive root and ends at a double quote or the end of text, or at any character that may
-- end it on a command line (blank, comma, semicolon, | < > =, single quote). Every such end is tried,
-- so a .. in a later argument never reaches back into the path before it, while a directory name with
-- a blank or a single quote in it is still read whole.
local function ResolvedNamesDir(text, drive, segments)
    for _, pos in ipairs(DriveRoots(text, drive)) do
        local quote = text:find('"', pos, true)
        local token = text:sub(pos, (quote or (#text + 1)) - 1)
        if PathNamesDir(token, segments) then return true end
        for i = 1, #token do
            if token:sub(i, i):find("^[%s,;|<>=']") and PathNamesDir(token:sub(1, i - 1), segments) then
                return true
            end
        end
    end
    return false
end

-- A value with an unexpanded %VARIABLE% left before a path.
local function HasUnexpanded(text)
    return tostring(text):find("%%[^%%%s]+%%[\\/]") ~= nil
end

-- Parses the scan's output for dir. Returns the scan (see ServiceScan), or nil and why the services
-- are unknown.
local function ParseServiceScan(output, dir)
    local drive, rest = tostring(dir):match("^(%a):\\(.*)$")
    if drive == nil then return nil, "not a drive path: " .. tostring(dir) end
    local segments = {}
    for part in rest:gmatch("[^\\]+") do table.insert(segments, {part:lower()}) end
    if #segments == 0 then return nil, "no directory below the drive" end
    drive = drive:lower()
    local values, unknownValues, locked, own, total = {}, {}, {}, nil, nil
    for line in tostring(output):gmatch("[^\r\n]+") do
        if total ~= nil then return nil, "output after the end record" end
        local fields = {}
        for field in (line .. "\t"):gmatch("([^\t]*)\t") do table.insert(fields, field) end
        local kind = fields[1]
        if kind == "A" and #fields == 3 and fields[2]:match("^%d+$") then
            local entry = segments[tonumber(fields[2])]
            if entry == nil then return nil, "unexpected record: " .. line end
            local short = Unescape(fields[3]):lower()
            if short ~= "" and short ~= entry[1] then table.insert(entry, short) end
        elseif (kind == "V" or kind == "U") and #fields == 4 and fields[2] ~= "" then
            table.insert(kind == "V" and values or unknownValues,
                         {name = Unescape(fields[2]), at = Unescape(fields[3]), text = Unescape(fields[4])})
        elseif kind == "D" and #fields == 4 and fields[2] ~= ""
               and (fields[4] == "denied" or fields[4] == "error" or fields[4] == "gone") then
            table.insert(locked, {name = Unescape(fields[2]), at = Unescape(fields[3]), why = fields[4]})
        elseif kind == "I" and #fields == 4 and (fields[2] == "1" or (fields[2] == "0" and fields[3] == "" and fields[4] == "")
                                                 or (fields[2] == "D" and (fields[3] == "denied" or fields[3] == "error") and fields[4] == "")) then
            if own ~= nil then return nil, "two records of the FrontAPC service" end
            own = {exists = fields[2] == "1", kind = fields[3], image = Unescape(fields[4]), unreadable = fields[2] == "D"}
        elseif kind == "E" and #fields == 5 and fields[2]:match("^%d+$") and fields[3]:match("^%d+$")
               and fields[4]:match("^%d+$") and fields[5]:match("^%d+$") then
            total = {tonumber(fields[2]), tonumber(fields[3]), tonumber(fields[4]), tonumber(fields[5])}
        else
            return nil, "unexpected output: " .. line:sub(1, 80)
        end
    end
    if total == nil then return nil, "output ends early" end
    if total[1] == 0 or total[2] ~= #values or total[3] ~= #unknownValues or total[4] ~= #locked or own == nil then
        return nil, "output incomplete"
    end
    local scan = {drive = drive, segments = segments, own = own, referring = {}, maybe = {}, skipped = {}, unverified = {}}
    for _, entry in ipairs(locked) do
        local where = "HKLM\\SYSTEM\\CurrentControlSet\\Services\\" .. entry.name .. (entry.at ~= "" and "\\" .. entry.at or "")
        table.insert(scan.skipped, {key = where, why = entry.why})
    end
    if own.unreadable then
        -- See above: the one key that must be read.
        return nil, "cannot read HKLM\\SYSTEM\\CurrentControlSet\\Services\\" .. DEFAULT_SERVICE .. " (" .. own.kind .. ")",
               "own", scan.skipped
    end
    local seen = {referring = {}, maybe = {}}
    local function add(list, entry)
        if not seen[list][entry.name:lower()] then
            seen[list][entry.name:lower()] = true
            table.insert(scan[list], entry)
        end
    end
    local ownName = DEFAULT_SERVICE:lower()
    local function judge(entry, unexpanded)
        local text = ScanText(entry.text)
        if NamesDir(text, drive, segments) or ResolvedNamesDir(text, drive, segments) then
            add("referring", entry)
        elseif entry.name:lower() == ownName then
            -- FrontAPC's own: whatever cannot be told for certain counts as maybe referring.
            if unexpanded or HasDotComponent(text) or text:find("\\\\", 3, true) then add("maybe", entry) end
        elseif unexpanded then
            table.insert(scan.unverified, {name = entry.name, at = entry.at, text = entry.text, why = "an unexpanded variable"})
        end
    end
    for _, entry in ipairs(values) do judge(entry, false) end
    for _, entry in ipairs(unknownValues) do judge(entry, true) end
    return scan
end

local _serviceScans = {}   -- lowercased Host\ path -> its last scan

-- The services' view of dir (Host\ of an install path), for the service named DEFAULT_SERVICE:
-- {referring = {{name, at, text}}, maybe = {...} (the FrontAPC service's own values that cannot be
-- checked), own = {exists, kind, image}, skipped = {{key, why}}, unverified = {{name, at, text, why}},
-- drive, segments}, or nil, why the services cannot be told and "own" when it is FrontAPC's own key
-- that cannot be read. The last scan of dir is reused unless fresh is set. Every scan that fails
-- writes why to the log, whoever asked for it.
local function ScanServices(dir, fresh)
    dir = tostring(dir):gsub("/", "\\"):gsub("\\+$", "")
    local cached = _serviceScans[dir:lower()]
    if cached and not fresh then return cached end
    _serviceScans[dir:lower()] = nil
    local systemDir = NonEmpty(installx.FilePathGetSpecialLocation(0x0025))  -- CSIDL_SYSTEM
    if not systemDir then return nil, "no system directory" end
    local script = SERVICE_SCAN:gsub("@DIR@", function() return (dir:gsub("'", "''")) end)
                               :gsub("@SERVICE@", function() return DEFAULT_SERVICE end)
    local encoded = EncodeCommand(script)
    if encoded == nil then return nil, "the install path is not valid UTF-8" end
    local powershell = (systemDir:sub(-1) == "\\" and systemDir or systemDir .. "\\")
        .. "WindowsPowerShell\\v1.0\\powershell.exe"
    local cmd = '"' .. powershell .. '" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ' .. encoded
    local code, output, truncated, readError, timedOut = installx.ProcessCaptureOutput(cmd, 300)
    if code == nil then return nil, "PowerShell could not run (error " .. tostring(output) .. ")" end
    if truncated then return nil, "the scan printed more than 64 KiB (a more distinctive install directory name helps)" end
    if timedOut then return nil, "the scan did not finish in time" end
    if readError and readError ~= 0 then return nil, "the scan's output could not be read (error " .. tostring(readError) .. ")" end
    if code ~= 0 then
        local first = tostring(output):match("[^\r\n]*[^\r\n%s][^\r\n]*") or ""
        return nil, "PowerShell exit code " .. tostring(code) .. ": " .. first:sub(1, 160)
    end
    local scan, why, kind, skipped = ParseServiceScan(output, dir)
    for _, entry in ipairs(scan and scan.skipped or skipped or {}) do
        installx.LogPrint("Service scan: skipped " .. entry.key .. " (" .. entry.why .. "): cannot be read, not checked")
    end
    for _, entry in ipairs(scan and scan.unverified or {}) do
        local text = #entry.text > 200 and entry.text:sub(1, 197) .. "..." or entry.text
        installx.LogPrint("Service scan: not checked HKLM\\SYSTEM\\CurrentControlSet\\Services\\" .. entry.name .. "\\"
                          .. entry.at .. " = " .. text .. " (" .. entry.why .. "): not counted as referring to " .. dir)
    end
    if scan == nil then return nil, why, kind end
    _serviceScans[dir:lower()] = scan
    return scan
end

function ServiceScan(dir, fresh)
    local scan, why, kind = ScanServices(dir, fresh)
    if scan == nil then installx.LogPrint("Service scan failed: " .. tostring(why)) end
    return scan, why, kind
end

-- The message for a scan that failed (kind from ServiceScan, which logged why): short.
function ServiceScanProblem(strings, kind)
    if kind == "own" then return string.format(strings.SERVICE_OWN_UNREADABLE, DEFAULT_SERVICE) end
    return strings.SERVICE_UNCERTAIN
end

-- The executable of an expanded ImagePath: the quoted part, else up to the first ".exe" that ends
-- a word; nil when it cannot be told.
local function ImageExecutable(image)
    local text = tostring(image):match("^%s*(.-)%s*$")
    if text:sub(1, 1) == '"' then return text:match('^"([^"]+)"') end
    local lowered = text:lower()
    local at = 1
    while true do
        local s, e = lowered:find(".exe", at, true)
        if s == nil then return nil end
        local next = text:sub(e + 1, e + 1)
        if next == "" or next:find("^%s") then return text:sub(1, e) end
        at = e + 1
    end
end

-- What the DEFAULT_SERVICE service is to scan's Host\: "absent", "keelhost" or "hostvm" (it runs
-- Host\KeelHost.exe, or an early build's Host\HostVM.exe), "elsewhere" (nothing of it refers to
-- Host\) or "unknown" (it refers or may refer to Host\, but not by running one of those, or the
-- scan failed). The one judgement of whether the service is this installation's.
function ServiceRunsHost(scan)
    if scan == nil then return "unknown" end
    if not scan.own.exists then return "absent" end
    local exe = ImageExecutable(scan.own.image)
    if exe and not HasDotComponent(ScanText(exe)) then
        local text = ScanText(exe):gsub("^\\\\%?\\", ""):gsub("^\\%?%?\\", "")
        local roots = {}
        if text:sub(1, 3) == scan.drive .. ":\\" then roots = {4} end
        local share = text:match("^\\\\[^\\]+\\" .. scan.drive .. "%$\\()")
        if share then roots = {share} end
        for _, pos in ipairs(roots) do
            local stop = MatchDirAt(text, pos, scan.segments)
            if stop and text:sub(stop, stop) == "\\" then
                local file = text:sub(stop + 1):gsub("[%. ]+$", "")
                if file == "keelhost.exe" then return "keelhost" end
                if file == "hostvm.exe" then return "hostvm" end
            end
        end
    end
    -- Not exactly Host\KeelHost.exe or Host\HostVM.exe as written, yet its ImagePath may run something
    -- of Host\ once resolved, or cannot be told: in use, never "elsewhere" (Host\ is not deleted).
    local image = ScanText(scan.own.image)
    if HasUnexpanded(image) or ResolvedNamesDir(image, scan.drive, scan.segments) then return "unknown" end
    local name = DEFAULT_SERVICE:lower()
    for _, list in ipairs({scan.referring, scan.maybe}) do
        for _, entry in ipairs(list) do
            if entry.name:lower() == name then return "unknown" end
        end
    end
    -- ImagePath is one of the values the scan checked: naming Host\ in it, or in anything else of
    -- the service, put the service on scan.referring or scan.maybe above.
    return "elsewhere"
end

local function Where(entry)
    local text = entry.text or ""
    if #text > 120 then text = text:sub(1, 117) .. "..." end
    return entry.at .. " = " .. text
end

-- nil when FrontAPC's service ownership of hostDir is certain; otherwise the message. Also returns
-- the (fresh) scan. strings holds SERVICE_UNCERTAIN, SERVICE_OWN_UNREADABLE, SERVICE_OTHER_RECORDED,
-- SERVICE_OTHER, SERVICE_UNVERIFIED and SERVICE_UNRECORDED.
function ServiceOwnershipProblem(productKey, hostDir, strings)
    local value, code = installx.RegQueryValue(HRootKey.HKEY_LOCAL_MACHINE, productKey, "ServiceName")
    if value == nil and code ~= 2 then
        installx.LogPrint("Service scan failed: ServiceName: error " .. tostring(code))
        return ServiceScanProblem(strings)
    end
    local recorded = NonEmpty(value)
    if recorded and recorded:lower() ~= DEFAULT_SERVICE:lower() then
        return string.format(strings.SERVICE_OTHER_RECORDED, recorded)
    end
    local scan, _, kind = ServiceScan(hostDir, true)
    if scan == nil then
        return ServiceScanProblem(strings, kind)
    end
    local own = DEFAULT_SERVICE:lower()
    for _, entry in ipairs(scan.referring) do
        if entry.name:lower() ~= own then
            return string.format(strings.SERVICE_OTHER, entry.name, Where(entry), hostDir), scan
        end
    end
    local run = ServiceRunsHost(scan)
    if run == "unknown" then
        return string.format(strings.SERVICE_UNVERIFIED, DEFAULT_SERVICE,
                             Where({at = "ImagePath", text = scan.own.image}), hostDir), scan
    end
    if recorded == nil and #scan.referring > 0 then
        return string.format(strings.SERVICE_UNRECORDED, scan.referring[1].name, hostDir), scan
    end
    return nil, scan
end

-- Just before the uninstaller deletes Host\: nil when a fresh scan finds no service referring, or
-- maybe referring, to hostDir any more; otherwise the message (and Host\ and the record stay). A scan
-- that fails says what was done: SERVICE_RESCAN_UNCERTAIN when the uninstaller has removed the
-- FrontAPC service (serviceRemoved), SERVICE_RESCAN_FAILED when it removed none.
function HostStillServed(hostDir, strings, serviceRemoved)
    local scan = ServiceScan(hostDir, true)
    if scan == nil then
        return (serviceRemoved and strings.SERVICE_RESCAN_UNCERTAIN or strings.SERVICE_RESCAN_FAILED) or strings.SERVICE_UNCERTAIN
    end
    local entry = scan.referring[1] or scan.maybe[1]
    if entry then
        return string.format(strings.SERVICE_STILL_REFERS, entry.name, Where(entry), hostDir)
    end
    local run = ServiceRunsHost(scan)
    if run ~= "absent" and run ~= "elsewhere" then
        return string.format(strings.SERVICE_STILL_REFERS, DEFAULT_SERVICE,
                             Where({at = "ImagePath", text = scan.own.image}), hostDir)
    end
    return nil
end

-- "upgrade" or "fresh" (see above), or nil and the message. Runs before anything is changed.
local _installMode = nil
function CheckInstallPathOwnership()
    _installMode = nil
    local other = ForeignOverlap(_dirInstall)
    if other then
        return nil, string.format(_strResource.PATH_OVERLAPS, _dirInstall, other)
    end
    -- Whatever the record says, nothing goes on while a service other than FrontAPC may be FrontAPC's
    -- (an early build's /service= name, recorded or lost) or that cannot be told.
    local serviceProblem = ServiceOwnershipProblem(PRODUCT_KEY, _dirHost, _strResource)
    if serviceProblem then
        return nil, serviceProblem
    end
    local recorded = RecordedInstallPath()
    if recorded and RecordedInstallationLive() then
        if not SamePath(recorded, _dirInstall) then
            return nil, string.format(_strResource.ALREADY_INSTALLED_PATH, recorded)
        end
        -- The record says FrontAPC is here; the marker, or the recorded service running this
        -- path's KeelHost, says the directory is the one it describes.
        if not MarkerMatches(_dirInstall) and not RecordedServiceRunsFrom(_dirInstall) then
            local empty = CheckPathEmpty(_dirInstall)
            if not empty then
                return nil, string.format(_strResource.PATH_NOT_PROVEN, _dirInstall, INSTALL_MARKER)
            end
        end
        _installMode = "upgrade"
        return _installMode
    end
    local empty, emptyError = CheckPathEmpty(_dirInstall)
    if not empty then
        return nil, emptyError
    end
    _installMode = "fresh"
    return _installMode
end

-- The system PATH has dir as one of its entries.
function PathHasEntry(dir)
    local value = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, ENV_KEY, "Path")
    for entry in tostring(value or ""):gmatch("([^;]+)") do
        if SamePath(entry, dir) then return true end
    end
    return false
end

-- Removes dir from the system PATH and checks it is gone. RegSetValue keeps PATH a REG_EXPAND_SZ.
function RemovePathEntry(dir)
    local value = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, ENV_KEY, "Path")
    if type(value) ~= "string" then return not PathHasEntry(dir) end
    local kept, removed = {}, false
    for entry in value:gmatch("([^;]+)") do
        if SamePath(entry, dir) then removed = true else table.insert(kept, entry) end
    end
    if removed then
        installx.LogPrint("Remove " .. dir .. " from PATH")
        installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, ENV_KEY, "Path", table.concat(kept, ";"))
    end
    return not PathHasEntry(dir)
end

-- The public desktop or Start menu holds path: where this setup puts its shortcuts.
local function UnderShellFolder(path)
    for _, csidl in ipairs({CSIDL.COMMON_DESKTOPDIRECTORY, CSIDL.COMMON_STARTMENU}) do
        local folder = NonEmpty(installx.FilePathGetSpecialLocation(csidl))
        if folder and PathWithin(path, folder) and not SamePath(path, folder) then return true end
    end
    return false
end

-- A stale record (its installation is gone) is removed before this one is written: what it names
-- belonged to that installation. Its PATH entry and its shortcuts are this setup's own and point at
-- the installation that is gone, so they go too; files left in its directory stay (they are not
-- this run's to judge) and are logged. Returns true, or false and the message.
local function ClearStaleRecord()
    local hklm = HRootKey.HKEY_LOCAL_MACHINE
    local old = RecordedInstallPath()
    if not RecordKeysExist() then return true end
    installx.LogPrint("Replace the stale FrontAPC record of " .. tostring(old))
    -- The PATH entry it added is <old>\Tools; without an old path there is nothing to infer it from,
    -- and the mark goes with the key (an entry already in PATH is then nobody's to remove).
    if old and ProductValue(PATH_RECORD) == "1" then
        if not RemovePathEntry(Join(NormalizePath(old), "Tools")) then
            return false, string.format(_strResource.STALE_CLEANUP_FAILED, Join(NormalizePath(old), "Tools") .. " (PATH)")
        end
    end
    for _, name in ipairs(SHORTCUT_RECORDS) do
        local path = ProductValue(name)
        if path and path:lower():match("%.lnk$") and UnderShellFolder(path) and installx.FilePathExists(path) then
            installx.FilePathDelete(path)
            if installx.FilePathExists(path) then
                return false, string.format(_strResource.STALE_CLEANUP_FAILED, path)
            end
        end
    end
    if old and installx.FilePathExists(NormalizePath(old)) and not SamePath(old, _dirInstall) then
        installx.LogPrint("Files of the earlier installation stay in " .. NormalizePath(old))
    end
    installx.RegDeleteKey(hklm, "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall", PRODUCT)
    installx.RegDeleteKey(hklm, "Software", PRODUCT)
    if RecordKeysExist() then
        return false, string.format(_strResource.STALE_CLEANUP_FAILED, "HKLM\\" .. PRODUCT_KEY)
    end
    return true
end

-- FrontAPC's product key, its Components subkey or its uninstall entry is there (or cannot be read,
-- so may be): whatever value is left in them (ToolsPathAdded alone, a shortcut record) is part of a
-- record.
function RecordKeysExist()
    local hklm = HRootKey.HKEY_LOCAL_MACHINE
    for _, key in ipairs({PRODUCT_KEY, COMPONENTS_KEY, UNINST_KEY}) do
        local value, code, which = installx.RegQueryValue(hklm, key, "InstallPath")
        if value ~= nil or which == "value" or code ~= 2 then return true end
    end
    return false
end

local function NewInstallId()
    math.randomseed(os.time(), math.floor(os.clock() * 1000000))
    return string.format("%08x-%04x-%04x", os.time(), math.random(0, 0xffff), math.random(0, 0xffff))
end

-- The install path, the service, the install id and marker, and the selected components, recorded
-- before anything is extracted: a run that fails half-way leaves the path provably FrontAPC's, so
-- running setup again repairs it and the uninstaller can remove it. Every write is read back; a
-- failure stops setup before extraction. Returns true, or false and the message.
function RecordInstallation()
    if _installMode ~= "upgrade" then
        local cleared, clearError = ClearStaleRecord()
        if not cleared then return false, clearError end
    end
    local id = ProductValue("InstallId")
    if _installMode ~= "upgrade" or id == nil then id = NewInstallId() end
    for _, value in ipairs({{"InstallPath", _dirInstall}, {"ServiceName", _serviceName}, {"InstallId", id}}) do
        local ok, problem = SetChecked(PRODUCT_KEY, value[1], value[2])
        if not ok then return false, problem end
    end
    local marker = Join(_dirInstall, INSTALL_MARKER)
    if installx.FileReadText(marker) ~= MarkerText(id) then
        local written, code = installx.FileWriteText(marker, MarkerText(id))
        if not written or installx.FileReadText(marker) ~= MarkerText(id) then
            return false, string.format(_strResource.MARKER_FAILED, marker, tostring(code))
        end
    end
    for _, item in ipairs(_order) do
        if _selected[item.key] then
            local ok, problem = SetChecked(COMPONENTS_KEY, item.key, _VERSION)
            if not ok then return false, problem end
        end
    end
    return true
end

function StartSetup()

	installx.LogPrint("Require Admin Promote ...")
    isAdmin = installx.RunAsAdmin()

    local function fail(message)
        ErrorHint(message)
        -- The installation starts from the component page: say it there too, in red, where the
        -- user can correct the selection. The next change on the page puts the hint back.
        if installx.DuiTabSelect("installlayout") == 2 then
            installx.DuiText("comphintlab", tostring(message))
            installx.DuiTextColor("comphintlab", 0xFFFF0000)
        end
        -- A silent install has nobody to correct the selection and would wait forever.
        if installx.SysGetArg("s") then installx.SetupFailed(message) end
    end
    if _argError then
        return fail(_argError)
    end
    -- The page keeps the selection consistent; this also covers any path the page did not see.
    ReconcileComponentDependencies()
    local plan, optional = ComponentPlan(), 0
    for _, item in ipairs(plan) do
        if not item.required then optional = optional + 1 end
    end
    if optional == 0 then
        return fail(_strResource.NOTHING_SELECTED)
    end

    local mode, pathError = CheckInstallPathOwnership()
    installx.LogPrint("Install mode: " .. tostring(mode))
    if not mode then
        return fail(pathError)
    end

    local ownerOk, ownerError = CheckServiceOwner()
    if not ownerOk then
        return fail(ownerError)
    end

	installx.LogPrint("CheckDiskSpace ...")
    local spaceOk, spaceError = CheckDiskSpace()
    if not spaceOk then
        return fail(spaceError)
    end

    local secured, problem, code = SecureInstallPath()
    if not secured then
        return fail(string.format(_strResource.UNSAFE_PATH, tostring(problem), tostring(code)))
    end

    local stopped, stopError = StopSelectedComponents()
    if not stopped then
        return fail(stopError)
    end

    -- The record (and the install marker) before anything is extracted; see RecordInstallation.
    local recorded, recordError = RecordInstallation()
    if not recorded then
        return fail(recordError)
    end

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
	installx.FilePathUnzip(resourceIDs, _dirInstall)
end

----------------------------------------------------------------------------------------------------
-- KeelHost configuration

-- Moves a legacy hostvm.xml file or hostvm.d directory to a backup name that does not trigger
-- KeelHost startup refusal (KeelHost only rejects exact names "hostvm.xml" and "hostvm.d").
local function MoveToLegacyBackup(path, parentDir, baseName)
    if not installx.FilePathExists(path) then
        return true, nil
    end
    local dst = Join(parentDir, "legacy-backup-" .. baseName)
    local suffix = 1
    while installx.FilePathExists(dst) do
        suffix = suffix + 1
        dst = Join(parentDir, "legacy-backup-" .. baseName .. "-" .. tostring(suffix))
    end
    if installx.FilePathMove then
        local ok = installx.FilePathMove(path, dst)
        if ok then
            installx.LogPrint("Moved legacy entry to backup: " .. path .. " -> " .. dst)
            return true, dst
        end
        return false, nil
    end
    if installx.FilePathCopy(path, dst, true) and installx.FilePathDelete(path) then
        installx.LogPrint("Copied and removed legacy entry to backup: " .. path .. " -> " .. dst)
        return true, dst
    end
    return false, nil
end

-- The package ships Host\keelhost.default.xml but never keelhost.xml: once keelhost.xml exists it
-- belongs to the site (ports, threads, projects_dir), so an upgrade keeps it. KeelHost refuses to
-- start when legacy hostvm.xml or hostvm.d exists in Host\, so any legacy hostvm.xml is migrated to
-- keelhost.xml (if keelhost.xml is absent) and moved aside to a safe backup name, while stale legacy
-- binaries are deleted. Returns false after showing the error when a valid keelhost.xml cannot be
-- ensured or a legacy entry cannot be moved/removed.
function InstallHostConfig()
    local siteConfig = Join(_dirHost, HOST_CONFIG)
    local legacyConfig = Join(_dirHost, LEGACY_HOST_CONFIG)
    if installx.FilePathExists(siteConfig) then
        installx.LogPrint("Keep existing KeelHost config: " .. siteConfig)
    elseif installx.FilePathExists(legacyConfig) then
        -- Migrate legacy hostvm.xml -> keelhost.xml before moving hostvm.xml to backup.
        if not installx.FilePathCopy(legacyConfig, siteConfig, true) then
            ErrorHint(_strResource.HOST_CONFIG_FAILED .. siteConfig)
            return false
        end
        installx.LogPrint("Migrated legacy HostVM config to " .. siteConfig)
    else
        local defaultConfig = Join(_dirHost, HOST_DEFAULT_CONFIG)
        -- true: fail if it exists, which also protects a config created after the check above.
        if not installx.FilePathCopy(defaultConfig, siteConfig, true) then
            ErrorHint(_strResource.HOST_CONFIG_FAILED .. siteConfig)
            return false
        end
        installx.LogPrint("Created KeelHost config from " .. HOST_DEFAULT_CONFIG)
    end
    if installx.FilePathExists(legacyConfig) then
        local moved = MoveToLegacyBackup(legacyConfig, _dirHost, LEGACY_HOST_CONFIG)
        if not moved then
            ErrorHint(_strResource.HOST_CONFIG_FAILED .. legacyConfig)
            return false
        end
    end
    for _, name in ipairs(LEGACY_HOST_FILES) do
        local legacyPath = Join(_dirHost, name)
        if installx.FilePathExists(legacyPath) then
            if not installx.FilePathDelete(legacyPath) then
                ErrorHint(_strResource.HOST_CONFIG_FAILED .. legacyPath)
                return false
            end
            installx.LogPrint("Removed legacy file from Host directory: " .. legacyPath)
        end
    end
    return true
end

-- Migrates any legacy *.xml fragments from Host\hostvm.d\ into Host\keelhost.d\ (without
-- overwriting existing files) and moves Host\hostvm.d\ to a safe backup name so KeelHost.exe
-- never refuses to start while preserving any non-migrated site files.
local function MigrateLegacyFragments()
    local legacyDir = Join(_dirHost, LEGACY_FRAGMENT_DIR)
    if not installx.FilePathExists(legacyDir) then
        return true
    end
    local files = installx.FilePathListFiles(legacyDir)
    if files == nil then
        ErrorHint(_strResource.FRAGMENT_FAILED .. legacyDir)
        return false
    end
    table.sort(files)
    local targetDir = Join(_dirHost, FRAGMENT_DIR)
    for _, file in ipairs(files) do
        if file:lower():match("%.xml$") then
            local dst = Join(targetDir, file)
            if not installx.FilePathExists(dst) then
                local ok, copyError = installx.FilePathCopy(Join(legacyDir, file), dst, true)
                if not ok and copyError ~= 80 and copyError ~= 183 then
                    ErrorHint(_strResource.FRAGMENT_FAILED .. dst)
                    return false
                end
                if ok then
                    installx.LogPrint("Migrated legacy fragment: " .. dst)
                end
            end
        end
    end
    local moved = MoveToLegacyBackup(legacyDir, _dirHost, LEGACY_FRAGMENT_DIR)
    if not moved then
        ErrorHint(_strResource.FRAGMENT_FAILED .. legacyDir)
        return false
    end
    return true
end

-- Subvms declared in keelhost.xml and in the XML fragments of keelhost.d\: {vmname = file} and
-- {vmname = vmtype}. Returns nil and the file when one cannot be read: KeelHost would not start
-- with it either.
function DeclaredSubvmNames()
    local declared, kinds = {}, {}
    local function add(path, isFragment)
        local subvms = installx.HostVMSubvmTypes(path, isFragment)
        if subvms == nil then return false end
        for _, subvm in ipairs(subvms) do
            declared[subvm[1]] = path
            kinds[subvm[1]] = subvm[2]
        end
        return true
    end
    local mainConfig = Join(_dirHost, HOST_CONFIG)
    if installx.FilePathExists(mainConfig) and not add(mainConfig, false) then return nil, mainConfig end
    local directory = Join(_dirHost, FRAGMENT_DIR)
    if installx.FilePathExists(directory) then
        local files = installx.FilePathListFiles(directory)
        if files == nil then return nil, directory end
        table.sort(files)
        for _, file in ipairs(files) do
            if file:lower():match("%.xml$") then
                local path = Join(directory, file)
                if not add(path, true) then return nil, path end
            end
        end
    end
    return declared, kinds
end

-- Whether the subvm list (HostVMSubvmTypes) declares `vmname` with vmtype `vmtype`.
local function DeclaresSubvm(subvms, vmname, vmtype)
    for _, subvm in ipairs(subvms or {}) do
        if subvm[1] == vmname and subvm[2]:lower() == vmtype:lower() then return true end
    end
    return false
end

-- What to do about an instance fragment (keelhost.d\<name>.xml) and its template:
--   "exists":   the fragment is there; it is the site's (it may have been edited) and is kept;
--   "declared": the site declares every subvm of the template elsewhere (keelhost.xml, say) with
--               the template's vmtype; KeelHost refuses a fragment that repeats a declared name;
--   "create":   none of them is declared: the fragment is to be created (CreateFragment).
-- A subvm declared with another vmtype, or only some of them declared, is a conflict this setup
-- cannot resolve. Returns the plan, or false after showing the error.
local function PlanFragment(fragmentRel, templateRel, label, failedText, conflictText)
    local fragment = Join(_dirHost, fragmentRel)
    local template = Join(_dirHost, templateRel)
    if installx.FilePathExists(fragment) then
        installx.LogPrint("Keep existing " .. label .. " instance config: " .. fragment)
        return "exists"
    end
    local subvms = installx.HostVMSubvmTypes(template, true)
    if subvms == nil or #subvms == 0 then
        ErrorHint(failedText .. template)
        return false
    end
    local declared, kinds = DeclaredSubvmNames()
    if declared == nil then
        ErrorHint(failedText .. kinds)
        return false
    end
    local overlaps, where, mismatch = 0, {}, false
    for _, subvm in ipairs(subvms) do
        local vmname, vmtype = subvm[1], subvm[2]
        if declared[vmname] then
            overlaps = overlaps + 1
            table.insert(where, vmname .. " (" .. declared[vmname] .. ", vmtype " .. tostring(kinds[vmname]) .. ")")
            if tostring(kinds[vmname]):lower() ~= vmtype:lower() then mismatch = true end
        end
    end
    if overlaps == #subvms and not mismatch then
        installx.LogPrint(label .. " instance already declared, not creating " .. fragment .. ": " .. table.concat(where, ", "))
        return "declared"
    elseif overlaps > 0 then
        ErrorHint(conflictText .. table.concat(where, ", "))
        return false
    end
    return "create"
end

-- Publishes a copy of the text file source as destination, which must not exist: the text goes to
-- <destination>.new (flushed, FileWriteText), which is then renamed to destination without
-- replacing anything (FilePathMove). An interrupted run leaves no half-written destination, only
-- <destination>.new, which no reader looks at (keelhost.d\ takes *.xml) and the next run
-- overwrites. Returns true, or false and the Win32 error.
local function PublishCopy(source, destination)
    local text, readError = installx.FileReadText(source)
    if text == nil then return false, readError end
    local staging = destination .. ".new"
    local written, writeError = installx.FileWriteText(staging, text)
    if not written then return false, writeError end
    local moved, moveError = installx.FilePathMove(staging, destination)
    if not moved then
        installx.FilePathDelete(staging)
        return false, moveError
    end
    return true, 0
end

-- Creates the fragment PlanFragment found missing from its template (PublishCopy). Returns true,
-- or false after showing the error.
local function CreateFragment(fragmentRel, templateRel, label, failedText)
    local fragment = Join(_dirHost, fragmentRel)
    local ok, copyError = PublishCopy(Join(_dirHost, templateRel), fragment)
    if ok then
        installx.LogPrint("Created " .. label .. " instance config " .. fragment)
        return true
    end
    installx.LogPrint("Creating " .. fragment .. " failed: Win32 error " .. tostring(copyError))
    ErrorHint(failedText .. fragment)
    return false
end

-- 020-frontsensor.xml as FrontAPCSetup wrote it (up to 1.26.12.30 with vmport="0"; after
-- FixFrontSensorPort with FS_PORT), reduced by FragmentShape: the root and fs01's declaration as
-- its only child, the attributes in the template's order.
local FS_SHAPE = '<hostvm_fragment><subvm_info vmtype="FrontSensor" vmname="fs01" vmpath="_config.zssm" vmaddr="" vmport="%s"/></hostvm_fragment>'

-- A fragment's text reduced to compare it with FS_SHAPE: comments taken out, white space
-- normalised (none between tags, one between attributes, none around "=" or before "/>"), a
-- UTF-8 byte order mark dropped. Everything else stays, so CDATA, nested or repeated elements,
-- other or repeated attributes, single quotes or an XML declaration make it differ. Returns nil
-- and the reason for a comment that is not closed.
local function FragmentShape(text)
    local parts, pos = {}, 1
    while true do
        local first = text:find("<!--", pos, true)
        if first == nil then
            table.insert(parts, text:sub(pos))
            break
        end
        local close = text:find("-->", first + 4, true)
        if close == nil then return nil, "it has an unterminated comment" end
        table.insert(parts, text:sub(pos, first - 1))
        table.insert(parts, " ")
        pos = close + 3
    end
    local shape = table.concat(parts):gsub("^\239\187\191", "")
    shape = shape:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""):gsub("> <", "><")
    shape = shape:gsub(" ?= ?", "="):gsub(" ?/>", "/>")
    return shape
end

-- The text of 020-frontsensor.xml with fs01's vmport="0" changed to FS_PORT and a comment saying
-- so put before the element, when the fragment is exactly what FrontAPCSetup wrote (FS_SHAPE with
-- "0": nothing but comments and white space differ). Any other fragment is the site's, or not one
-- this setup can be sure of, and is left as it is: returns nil and the reason.
function FrontSensorPortFixed(text)
    local shape, problem = FragmentShape(text)
    if shape == nil then return nil, problem end
    if shape == FS_SHAPE:format(FS_PORT) then return nil, FS_INSTANCE .. " already has vmport=\"" .. FS_PORT .. "\"" end
    if shape ~= FS_SHAPE:format("0") then
        return nil, "it is not the fragment FrontAPCSetup wrote (only " .. FS_INSTANCE
                    .. ", as FrontSensor, with vmport=\"0\"), so its vmport is the site's"
    end
    -- That shape has one <subvm_info outside the comments, with one vmport="0".
    local element, pos = nil, 1
    while element == nil do
        local comment = text:find("<!--", pos, true)
        local found = text:find("<subvm_info", pos, true)
        if comment and comment < found then
            pos = text:find("-->", comment + 4, true) + 3
        else
            element = found
        end
    end
    local close = text:find("/>", element, true)
    local first, last = text:sub(element, close):find('vmport%s*=%s*"0"')
    local zero = element + last - 2
    local lineStart = element
    while lineStart > 1 and text:sub(lineStart - 1, lineStart - 1):match("[ \t]") do lineStart = lineStart - 1 end
    local indent = text:sub(lineStart, element - 1)
    if lineStart > 1 and text:sub(lineStart - 1, lineStart - 1):match("[\r\n]") == nil then indent = "" end
    local newline = text:find("\r\n", 1, true) and "\r\n" or "\n"
    local note = "<!-- FrontAPCSetup changed vmport from \"0\" (KeelHost's automatic range, beside the "
                 .. "HostVM instances' 225xx) to " .. FS_PORT .. ", fs01's fixed port in FrontAPC's range 7840-7849. -->"
    local fixed = text:sub(1, element - 1) .. note .. newline .. indent .. text:sub(element, zero - 1)
                  .. FS_PORT .. text:sub(zero + 1)
    if FragmentShape(fixed) ~= FS_SHAPE:format(FS_PORT) then
        return nil, "the change would not give the fragment FrontAPCSetup writes now"
    end
    return fixed
end

-- An existing 020-frontsensor.xml is the site's, but the vmport="0" an earlier FrontAPCSetup wrote
-- for fs01 is this setup's default, not a choice: when the fragment is still exactly what it
-- wrote (FrontSensorPortFixed) and KeelHost's own reader agrees that it declares fs01 alone, as
-- FrontSensor, the value becomes FS_PORT. Any other fragment stays as it is, logged with the
-- reason. The fragment is rewritten whole (FileWriteText: a flushed temporary file renamed over
-- it), so an interrupted run leaves the old or the new fragment, never half of one, and the next
-- run finishes the change (or finds FS_PORT and leaves it). Never fails setup: a fragment it
-- cannot read or write is logged and fs01 keeps its automatic port until setup runs again.
local function FixFrontSensorPort()
    local fragment = Join(_dirHost, FS_FRAGMENT)
    local text, readError = installx.FileReadText(fragment)
    if text == nil then
        installx.LogPrint("fs01 port: cannot read " .. fragment .. " (Win32 error " .. tostring(readError)
                          .. "), its vmport is left as it is")
        return
    end
    local fixed, why = FrontSensorPortFixed(text)
    if fixed ~= nil then
        local subvms = installx.HostVMSubvmTypes(fragment, true)
        if subvms == nil or #subvms ~= 1 or not DeclaresSubvm(subvms, FS_INSTANCE, "FrontSensor") then
            fixed, why = nil, "KeelHost's reader does not find " .. FS_INSTANCE .. " alone in it"
        end
    end
    if fixed == nil then
        installx.LogPrint("fs01 port: " .. fragment .. " kept, " .. why)
        return
    end
    local ok, writeError = installx.FileWriteText(fragment, fixed)
    if ok then
        installx.LogPrint("fs01 port: changed vmport=\"0\" (automatic) to vmport=\"" .. FS_PORT .. "\" in " .. fragment)
    else
        installx.LogPrint("fs01 port: could not rewrite " .. fragment .. " (Win32 error " .. tostring(writeError)
                          .. "), fs01 keeps vmport=\"0\"; running setup again retries")
    end
end

-- The instance fs01: keelhost.d\020-frontsensor.xml from its template, on the first install
-- (PlanFragment, CreateFragment); an existing one gets fs01's fixed port (FixFrontSensorPort).
function InstallFrontSensorFragment()
    if not MigrateLegacyFragments() then
        return false
    end
    local plan = PlanFragment(FS_FRAGMENT, FS_FRAGMENT_TEMPLATE, "FrontSensor",
                              _strResource.FRAGMENT_FAILED, _strResource.FRAGMENT_CONFLICT)
    if plan == "exists" then FixFrontSensorPort() end
    if plan ~= "create" then return plan ~= false end
    return CreateFragment(FS_FRAGMENT, FS_FRAGMENT_TEMPLATE, "FrontSensor", _strResource.FRAGMENT_FAILED)
end

-- projects_dir of keelhost.xml is the standard ..\Data, where kbase01's home is Data\kbase01 (and
-- where the uninstaller keeps it).
local function StandardProjectsDir()
    local projectsDir = installx.HostVMInfoAttribute(Join(_dirHost, HOST_CONFIG), "projects_dir")
    return projectsDir == "../Data" or projectsDir == "..\\Data", projectsDir
end

-- kbase01 keeps its config in its home, Data\kbase01\kbase_server.json. Without one it would listen
-- on KeelBase's built-in ports (REST 8080, data 9090), which other software on the machine may use;
-- so the home of the instance this setup creates gets FrontAPC's: REST 7842, data 7843, OPC UA/DA/HDA
-- servers off (an OPC DA server registers a machine-wide COM class, which another KeelBase on the
-- machine may have registered). Called only for the instance this setup creates, restores, or has an
-- open migration for (InstallKeelBase). An existing kbase_server.json (or an older config.json) is
-- kept; it is published whole (PublishCopy), so an existing one is never a half-written copy.
local function InstallKeelBaseDatabasePorts()
    local home = Join(_dirInstall, "Data\\" .. KB_INSTANCE)
    local config = Join(home, "kbase_server.json")
    if installx.FilePathExists(config) or installx.FilePathExists(Join(home, "config.json")) then
        installx.LogPrint("Keep existing KeelBase database config in " .. home)
        return true
    end
    -- Data\ is private (Users have no access, RecordInstallation/SecureInstallPath); so is the home.
    if not installx.FilePathExists(home) and not installx.FilePathSecure(home, false) then
        ErrorHint(_strResource.KB_FRAGMENT_FAILED .. home)
        return false
    end
    local ok, copyError = PublishCopy(Join(_dirHost, KB_PORTS_TEMPLATE), config)
    if ok then
        installx.LogPrint("Created KeelBase database port config " .. config)
        return true
    end
    installx.LogPrint("Creating " .. config .. " failed: Win32 error " .. tostring(copyError))
    ErrorHint(_strResource.KB_FRAGMENT_FAILED .. config)
    return false
end

-- The state of the KeelBase migration (ARCHIVE_PENDING, a REG_SZ): "1" open, "0" done, false when
-- it never started (no value, or no product key yet). Returns nil and the message when the value
-- cannot be read (access denied, say) or holds anything else: guessing could seed ports into the
-- site's instance, or leave kbase01 on KeelBase's built-in ports.
function MigrationState()
    local value, kind = installx.RegQueryValue(HRootKey.HKEY_LOCAL_MACHINE, PRODUCT_KEY, ARCHIVE_PENDING)
    if value == nil then
        if kind == 2 then return false end
        return nil, string.format(_strResource.MIGRATION_UNREADABLE, PRODUCT_KEY, ARCHIVE_PENDING,
                                  "Win32 error " .. tostring(kind))
    end
    if kind ~= "sz" or (value ~= "0" and value ~= "1") then
        return nil, string.format(_strResource.MIGRATION_UNREADABLE, PRODUCT_KEY, ARCHIVE_PENDING,
                                  tostring(kind) .. " " .. tostring(value))
    end
    return value
end

-- The instance kbase01, FrontAPC's own KeelBase, and the migration that brings it (ARCHIVE_PENDING,
-- MigrationState). Whether the fragment is to be (re)created and whether fs01 is to be migrated
-- are decided apart:
--   * keelhost.d\030-kbase.xml missing and kbase01 not declared:
--       - never migrated (no value: a first install, or the upgrade from FrontAPC without KeelBase):
--         the migration is recorded ("1", read back) before the fragment is created, then the
--         fragment, then the database ports; any failure leaves "1", so running setup again
--         finishes the same steps;
--       - open ("1"): the same, the record already there;
--       - done ("0"): a repair (030 deleted, or Host\ lost while the record and Data\ stayed): the
--         database ports, when missing, and then the fragment are restored (in that order: an
--         existing fragment is the site's, so the ports must be there before it is), the migration
--         stays done and fs01's archive is not touched. A site that wants no kbase01 keeps a 030-kbase.xml that
--         declares none, which is kept like any existing fragment;
--   * the fragment there and the migration open (an earlier run failed after creating it): the
--     database ports again, if the fragment still declares kbase01 as KeelBase;
--   * the fragment there otherwise, or kbase01 declared by the site: the site's instance, left
--     alone: no ports seeded, fs01 not redirected (an open migration is closed, "0");
--   * a projects_dir other than ..\Data: kbase01 is not added, since its home and so its ports
--     could not be looked after (the site adds it from keelhost.d\030-kbase.xml.template).
-- A state that cannot be read stops setup before the service starts. DefaultArchiveToKeelBase
-- finishes an open migration once the service runs. Returns true, or false after showing the error.
function InstallKeelBase()
    local state, stateError = MigrationState()
    if state == nil then
        ErrorHint(stateError .. _strResource.MIGRATION_BEFORE_START)
        return false
    end
    local pending = state == "1"
    local fragment = Join(_dirHost, KB_FRAGMENT)
    local function close(why)
        installx.LogPrint("KeelBase migration: " .. why)
        if not pending then return true end
        local ok, problem = SetChecked(PRODUCT_KEY, ARCHIVE_PENDING, "0")
        if not ok then ErrorHint(problem) end
        return ok
    end
    local plan = PlanFragment(KB_FRAGMENT, KB_FRAGMENT_TEMPLATE, "KeelBase",
                              _strResource.KB_FRAGMENT_FAILED, _strResource.KB_FRAGMENT_CONFLICT)
    if plan == false then return false end
    if plan == "declared" then return close("kbase01 is the site's own instance") end
    if plan == "exists" then
        if not pending then return true end
        local subvms = installx.HostVMSubvmTypes(fragment, true)
        if subvms == nil then
            ErrorHint(_strResource.KB_FRAGMENT_FAILED .. fragment)
            return false
        end
        if not DeclaresSubvm(subvms, KB_INSTANCE, "KeelBase") then
            return close(fragment .. " no longer declares the KeelBase instance " .. KB_INSTANCE)
        end
        local standard, projectsDir = StandardProjectsDir()
        if not standard then
            return close("projects_dir is now " .. tostring(projectsDir) .. ", not seeding " .. KB_INSTANCE .. "'s ports")
        end
        return InstallKeelBaseDatabasePorts()
    end
    local standard, projectsDir = StandardProjectsDir()
    if not standard then
        return close("projects_dir is " .. tostring(projectsDir) .. ", not adding " .. KB_INSTANCE)
    end
    if state == "0" then
        -- A repair: the ports first, the fragment last. Once the fragment is there a later run takes
        -- the instance for the site's and seeds nothing, so a run that stops in between must leave
        -- the fragment missing (and is then repeated in full).
        installx.LogPrint("KeelBase migration done earlier: restoring " .. fragment .. ", fs01 left as it is")
        return InstallKeelBaseDatabasePorts()
               and CreateFragment(KB_FRAGMENT, KB_FRAGMENT_TEMPLATE, "KeelBase", _strResource.KB_FRAGMENT_FAILED)
    elseif not pending then
        local marked, markError = SetChecked(PRODUCT_KEY, ARCHIVE_PENDING, "1")
        if not marked then
            ErrorHint(markError)
            return false
        end
    end
    return CreateFragment(KB_FRAGMENT, KB_FRAGMENT_TEMPLATE, "KeelBase", _strResource.KB_FRAGMENT_FAILED)
           and InstallKeelBaseDatabasePorts()
end

-- The KeelHost control port of this installation (hostvm_info vmport of keelhost.xml), or nil.
local function ControlPort()
    local port = installx.HostVMInfoAttribute(Join(_dirHost, HOST_CONFIG), "vmport")
    if type(port) == "string" and port:match("^%d+$") and tonumber(port) > 0 and tonumber(port) < 65536 then
        return port
    end
    return nil
end

-- The string field `key` of the project in frontsensorctrl's "project download --json" output
-- ({"errcode":0,"errdesc":"","data":{"project":...,"archiveUri":...,"sensors":[...]}}), decoded, or
-- nil. Only the part before "sensors" is read: the project's own fields come first and the sensor
-- list after them, and ProcessCaptureOutput keeps the first 64 KiB, so a big project's output is cut
-- off in the list but still holds the field. A quote inside a value is escaped, so `,"key":"`
-- cannot occur inside an earlier value.
function JsonTopLevelString(output, key)
    if type(output) ~= "string" or output:sub(1, 1) ~= "{" then return nil end
    local list = output:find('"sensors":[', 1, true)
    local head = list and output:sub(1, list - 1) or output
    local marker = ',"' .. key .. '":"'
    local start = head:find(marker, 1, true)
    if start == nil then return nil end
    local escapes = {['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t"}
    local parts, i = {}, start + #marker
    while i <= #head do
        local c = head:sub(i, i)
        if c == '"' then return table.concat(parts) end
        if c == "\\" then
            local e = head:sub(i + 1, i + 1)
            if escapes[e] then
                table.insert(parts, escapes[e])
                i = i + 2
            elseif e == "u" and head:sub(i + 2, i + 5):match("^%x%x%x%x$") then
                local code = tonumber(head:sub(i + 2, i + 5), 16)
                if code >= 128 then return nil end  -- frontsensorctrl escapes control characters only
                table.insert(parts, string.char(code))
                i = i + 6
            else
                return nil
            end
        else
            table.insert(parts, c)
            i = i + 1
        end
    end
    return nil  -- the value is not terminated
end

-- fs01's archive_uri as the instance reports it (frontsensorctrl project download --json), or nil
-- and why. The instance may still be starting right after "service start": a few tries.
local ARCHIVE_QUERY_TRIES = 20
local function ArchiveUriOf(ctl, host)
    local cmd = '"' .. ctl .. '" ' .. FS_INSTANCE .. " project download --json --host " .. host
    local why
    for attempt = 1, ARCHIVE_QUERY_TRIES do
        local code, output, truncated = installx.ProcessCaptureOutput(cmd, 30)
        if code == 0 and type(output) == "string" then
            local value = JsonTopLevelString(output, "archiveUri")
            if value ~= nil then return value end
            why = truncated and "the output was cut off before archiveUri" or "unexpected output"
        else
            why = "exit " .. tostring(code) .. (type(output) == "string" and (": " .. output:sub(1, 200)) or "")
        end
        if attempt < ARCHIVE_QUERY_TRIES then installx.Sleep(1000) end
    end
    return nil, why
end

-- FrontSensor archives to FrontAPC's own KeelBase by default: while the KeelBase migration is
-- unfinished (ARCHIVE_PENDING "1", see InstallKeelBase), fs01's archive_uri is set to
-- kbase://127.0.0.1:<control port>/kbase01 through frontsensorctrl, the port written out in full:
-- a kbase:// address without one means 22500, another KeelHost's port. An archive_uri that is not
-- empty is the site's and stays. Then the migration is marked done ("0", read back), so later runs
-- leave fs01 alone even when the site clears its archive_uri. Without Tools\ (no frontsensorctrl)
-- it stays unfinished for a later run that installs them. Returns true, or false and the message;
-- the migration stays unfinished then, so running setup again is the retry.
function DefaultArchiveToKeelBase()
    local state, stateError = MigrationState()
    if state == nil then return false, stateError .. _strResource.MIGRATION_AFTER_START end
    if state ~= "1" then return true end
    local ctl = Join(_dirTools, FS_CTL)
    if not installx.FilePathExists(ctl) then
        installx.LogPrint("No " .. ctl .. ": fs01's archive is left as it is until Tools are installed")
        return true
    end
    local port = ControlPort()
    local uri = "kbase://127.0.0.1:" .. tostring(port) .. "/" .. KB_INSTANCE
    local by_hand = '"' .. ctl .. '" ' .. FS_INSTANCE .. ' project str archive-uri "' .. uri .. '" --host 127.0.0.1:' .. tostring(port)
    local function fail(why)
        return false, string.format(_strResource.ARCHIVE_DEFAULT_FAILED, FS_INSTANCE, uri, why, by_hand)
    end
    if port == nil then return fail("no vmport in " .. Join(_dirHost, HOST_CONFIG)) end
    local host = "127.0.0.1:" .. port
    local current, why = ArchiveUriOf(ctl, host)
    if current == nil then return fail(why) end
    if current == "" then
        local code, output = installx.ProcessCaptureOutput(by_hand, 60)
        if code ~= 0 then
            return fail("exit " .. tostring(code) .. (type(output) == "string" and (": " .. output:sub(1, 200)) or ""))
        end
        current, why = ArchiveUriOf(ctl, host)
        if current ~= uri then return fail(current == nil and why or ("archive_uri is now " .. current)) end
        installx.LogPrint("fs01 archives to " .. uri)
    else
        installx.LogPrint("Keep fs01's archive_uri " .. current)
    end
    local done, problem = SetChecked(PRODUCT_KEY, ARCHIVE_PENDING, "0")
    if not done then return false, problem end
    return true
end

----------------------------------------------------------------------------------------------------
-- Runtimes

-- Numeric fields of a dotted version ("14.52.37029.0" -> {14, 52, 37029, 0}), or nil.
local function ParseVersion(text)
    if type(text) ~= "string" then
        return nil
    end
    text = text:gsub("^[vV]", "")
    local fields = {}
    for field in (text .. "."):gmatch("([^.]*)%.") do
        if not field:match("^%d+$") then
            return nil
        end
        table.insert(fields, tonumber(field))
    end
    return fields
end

-- True when dotted version `version` is older than `minimum`, compared field by field as numbers.
-- Missing trailing fields count as 0; a value that is not a dotted version counts as older.
function VersionOlderThan(version, minimum)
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

-- The x64 VC++ runtime this machine has, as "major.minor.build", or nil. The binaries need at least
-- the runtime of the toolset that built them, which is the one bundled.
local VC_RUNTIME_KEY = "SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"
function InstalledVcRuntime()
    local function value(name) return installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, VC_RUNTIME_KEY, name) end
    if tonumber(value("Installed")) ~= 1 then
        return nil
    end
    local major, minor, build = tonumber(value("Major")), tonumber(value("Minor")), tonumber(value("Bld"))
    if major == nil or minor == nil or build == nil then
        return nil
    end
    return string.format("%d.%d.%d", major, minor, build)
end

function InstallVcRuntime()
    local installed = InstalledVcRuntime()
    -- The bundled redist's own file version has four fields; the registry has three.
    local bundled = VC_REDIST_VERSION:match("^(%d+%.%d+%.%d+)") or VC_REDIST_VERSION
    if installed ~= nil and not VersionOlderThan(installed, bundled) then
        installx.LogPrint("Skip VC++ runtime, " .. installed .. " installed")
        return true
    end
    local redist = Join(_dirInstall, "Redist\\vc_redist.x64.exe")
    installx.ProcessExecute("\"" .. redist .. "\" /install /quiet /norestart", true, 300)
    -- ProcessExecute does not report the exit code; the registry tells whether it worked (a
    -- pending reboot, 3010, still updates it).
    local after = InstalledVcRuntime()
    if after == nil or VersionOlderThan(after, bundled) then
        return false, string.format(_strResource.VC_FAILED, tostring(after), bundled, redist)
    end
    installx.LogPrint("VC++ runtime " .. after .. " installed")
    return true
end

-- OPC core components come in two Graybox packages, one per bitness, and each carries what the
-- other lacks: x86 has OpcEnum.exe (32-bit only), through which clients browse for servers, and the
-- 32-bit proxy/stubs for 32-bit clients; x64 has the 64-bit proxy/stubs, which the libidh OPC
-- DA client inside the 64-bit KeelHost needs to marshal its interfaces. Each is checked on its
-- own, so a machine where other OPC software installed one half still gets the other.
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

-- Returns true, or false and the message when a half is still unusable after its package ran.
function InstallOpcCoreComponents()
    local opcDir = Join(_dirInstall, "Redist\\opc\\")
    local halves = {
        {"x64", function() return OpcProxiesUsable("") end},
        {"x86", function() return OpcProxiesUsable("WOW6432Node\\") and OpcEnumUsable() end},
    }
    for _, half in ipairs(halves) do
        local name, usable = half[1], half[2]
        if usable() then
            installx.LogPrint("Skip OPC core components " .. name .. ", already registered")
        else
            local msi = opcDir .. "GBDA_Install_Prereq_" .. name .. ".msi"
            installx.ProcessExecute("\"" .. msi .. "\" /quiet /norestart", true, 300)
            if not usable() then
                return false, string.format(_strResource.OPC_FAILED, name, msi)
            end
            installx.LogPrint("OPC core components " .. name .. " installed")
        end
    end
    return true
end

----------------------------------------------------------------------------------------------------
-- Post setup

local function Progress(percent)
	installx.DuiProgress("installprogress", percent, _strResource.LOADING  .. " " .. percent .. "%" )
end

-- The version and the uninstall entry; the install and component records were written before
-- extraction (RecordInstallation). Every value is read back. Returns true, or false and the message.
function WriteRegistry()
    local uninstaller = Join(_dirInstall, UNINSTALL_EXE)
    local values = {
        {PRODUCT_KEY, "Version", _VERSION},
        {UNINST_KEY, "DisplayName", PRODUCT},
        {UNINST_KEY, "DisplayVersion", _VERSION},
        {UNINST_KEY, "Publisher", PUBLISHER},
        {UNINST_KEY, "DisplayIcon", uninstaller},
        {UNINST_KEY, "InstallLocation", _dirInstall},
        {UNINST_KEY, "UninstallString", "\"" .. uninstaller .. "\""},
    }
    for _, value in ipairs(values) do
        local ok, problem = SetChecked(value[1], value[2], value[3])
        if not ok then return false, problem end
    end
    return true
end

-- One shortcut this setup owns. A file of that name this setup did not create (its path is not the
-- one recorded under PRODUCT_KEY\<recordName>) is someone else's and stays as it is.
local function InstallShortcut(path, target, workdir, description, recordName)
    local hklm = HRootKey.HKEY_LOCAL_MACHINE
    if not installx.FilePathExists(target) then
        installx.LogPrint("Cannot find " .. target .. ", no shortcut " .. path)
        return
    end
    local recorded = installx.RegGetValue(hklm, PRODUCT_KEY, recordName)
    if installx.FilePathExists(path) and not SamePath(path, recorded) then
        installx.LogPrint("Keeping existing shortcut: " .. path)
        return
    end
    if installx.FilePathCreateShortCut(path, target, workdir, description) then
        -- Unrecorded, the uninstaller would leave it behind: take it out again.
        if not SetChecked(PRODUCT_KEY, recordName, path) then
            installx.LogPrint("Could not record shortcut " .. path .. ", deleting it again")
            installx.FilePathDelete(path)
        end
    else
        installx.LogPrint("Could not create shortcut: " .. path)
    end
end

-- Desktop: the KeelDeck client and the offline modeler. Start menu (common Programs\FrontAPC\):
-- both of them and the uninstaller. Only for the components that are present after this run.
function InstallShortcuts()
    local deckDir, modelerDir = Join(_dirInstall, "Deck"), Join(_dirInstall, "Modeler")
    local desktop = NonEmpty(installx.FilePathGetSpecialLocation(CSIDL.COMMON_DESKTOPDIRECTORY))
    local startMenu = NonEmpty(installx.FilePathGetSpecialLocation(CSIDL.COMMON_STARTMENU))
    local menuDir = startMenu and Join(startMenu, "Programs\\" .. START_MENU_DIR)
    if menuDir and not installx.FilePathExists(menuDir) then
        installx.FilePathMkdir(menuDir)
    end
    if ComponentPresent("FrontAPC.KeelDeck") then
        local target = Join(_dirInstall, DECK_EXE)
        if desktop then InstallShortcut(Join(desktop, DECK_SHORTCUT), target, deckDir, PRODUCT, "DesktopShortcut") end
        if menuDir then InstallShortcut(Join(menuDir, DECK_SHORTCUT), target, deckDir, PRODUCT, "StartMenuDeckShortcut") end
    end
    if ComponentPresent("FrontAPC.Modeler") then
        local target = Join(_dirInstall, MODELER_EXE)
        if desktop then InstallShortcut(Join(desktop, MODELER_SHORTCUT), target, modelerDir, "FrontSensor", "DesktopModelerShortcut") end
        if menuDir then InstallShortcut(Join(menuDir, MODELER_SHORTCUT), target, modelerDir, "FrontSensor", "StartMenuModelerShortcut") end
    end
    if menuDir then
        InstallShortcut(Join(menuDir, UNINSTALL_SHORTCUT), Join(_dirInstall, UNINSTALL_EXE),
                        Join(_dirInstall, "Uninstall"), "Uninstall " .. PRODUCT, "StartMenuUninstallShortcut")
        if not SetChecked(PRODUCT_KEY, "StartMenuDir", menuDir) then
            installx.LogPrint("Could not record the Start menu folder " .. menuDir)
        end
    end
end

-- "<size>:<FNV-1a 32-bit hex>" of a file, read with Lua's own io (no external program), or nil and
-- why. A path io.open cannot take (outside the ANSI code page) gives nil.
function FileFingerprint(path)
    local file, why = io.open(path, "rb")
    if not file then return nil, tostring(why) end
    local byte, hash, size = string.byte, 0x811C9DC5, 0
    while true do
        local chunk = file:read(65536)
        if not chunk then break end
        size = size + #chunk
        for i = 1, #chunk do
            hash = ((hash ~ byte(chunk, i)) * 0x01000193) & 0xFFFFFFFF
        end
    end
    file:close()
    return string.format("%d:%08x", size, hash)
end

-- KeelDeck's branding.ini ([KeelCon] AccountButton=false) keeps the KeelCon sign-in inside the KBase
-- project, and only the keeldeck_core.dll packed with it honours that. StopSelectedComponents closes
-- KeelDeck before extraction (and fails setup with nothing changed when it cannot), but a file can
-- still be held by another program and skipped (Ignore). After everything else is done, compare the
-- installed two with the packed ones and, if one differs or is missing, log it and show a reminder
-- on the finish page. This never fails setup and never keeps the service from starting: a check
-- that cannot tell (the file cannot be read) only logs (review round 2 of #43). Returns the stale
-- paths.
function CheckDeckFiles()
    local stale = {}
    if not ComponentSelected("FrontAPC.KeelDeck") then
        return stale
    end
    for _, item in ipairs({{"Deck\\branding.ini", DECK_BRANDING_FINGERPRINT}, {"Deck\\keeldeck_core.dll", DECK_CORE_FINGERPRINT}}) do
        local path, expected = Join(_dirInstall, item[1]), item[2]
        if expected == "" then
            installx.LogPrint("No packed fingerprint for " .. item[1] .. " (a source-tree build), not checked")
        elseif not installx.FilePathExists(path) then
            installx.LogPrint("[Warning] KeelDeck file " .. path .. " is missing")
            table.insert(stale, path)
        else
            local actual, why = FileFingerprint(path)
            if actual == nil then
                installx.LogPrint("KeelDeck file " .. path .. " not checked: " .. tostring(why))
            elseif actual ~= expected then
                installx.LogPrint("[Warning] KeelDeck file " .. path .. " is " .. actual .. ", packed " .. expected)
                table.insert(stale, path)
            end
        end
    end
    if #stale > 0 then
        local text = string.format(_strResource.DECK_FILE_STALE, table.concat(stale, ", "))
        installx.LogPrint("[Warning] " .. text)
        installx.DuiText("errortiplab", text)
        installx.DuiVisible("errortiplab", true)
    end
    return stale
end

-- Returning false tells the installer that setup did not complete: it shows the failure and
-- enables the close button instead of moving on to the finish page. Every step belongs to a
-- selected component; nothing of a component that was not selected is touched.
function PostSetup()

    local server = ComponentSelected("FrontAPC.Server")

    -- Without a main config KeelHost cannot start, and without its fragment the instance is not
    -- there. Checking them first means a failure stops before any runtime, registry or service is
    -- touched.
    if server and (not InstallHostConfig() or not InstallFrontSensorFragment()) then
        return false
    end
    -- FrontAPC's own KeelBase (kbase01): its fragment and database ports; fs01 is pointed at it
    -- once the service runs (DefaultArchiveToKeelBase).
    if server and not InstallKeelBase() then
        return false
    end

    -- The files are in place: register them (uninstall entry included) before anything else can
    -- fail, so a failure below leaves an installation that setup repairs and the uninstaller removes.
	Progress(94)
    local registered, registerError = WriteRegistry()
    if not registered then
        ErrorHint(registerError)
        return false
    end

	Progress(95)
    local vcOk, vcError = InstallVcRuntime()
    if not vcOk then
        ErrorHint(vcError)
        return false
    end

	Progress(97)
    if ComponentSelected("Common.OpcCore") then
        local opcOk, opcError = InstallOpcCoreComponents()
        if not opcOk then
            ErrorHint(opcError)
            return false
        end
    end

	Progress(98)
    if server then
        local expectedExe = Join(_dirHost, HOST_EXE)
        -- Judged by ServiceRunsHost on fresh scans, as everywhere else.
        local run = ServiceRunsHost(ServiceScan(_dirHost, true))
        if run == "absent" then
            HostCommand("service install " .. _serviceName, 60)
        elseif run == "hostvm" then
            -- Owned service still registered to legacy Host\HostVM.exe: reconfigure binPath in
            -- place via sc.exe config to preserve logon account, recovery policy, start type, and
            -- description without deleting/recreating the service.
            local binPath = '\\"' .. expectedExe .. '\\" daemon ' .. _serviceName
            local cmd = 'sc.exe config ' .. _serviceName .. ' binPath= "' .. binPath .. '"'
            installx.LogPrint("Reconfigure service in place: " .. cmd)
            installx.ProcessExecute(cmd, true, 60)
        end
        if ServiceRunsHost(ServiceScan(_dirHost, true)) ~= "keelhost" then
            ErrorHint(string.format(_strResource.SERVICE_CONFIG_FAILED, _serviceName, expectedExe))
            return false
        end
        DescribeService(_serviceName)
        HostCommand("service start " .. _serviceName, 120)
        -- ProcessExecute does not report the command's exit code: what counts is the service's
        -- state. KeelHost reports running before it opens its ports (libzce sets SERVICE_RUNNING
        -- before onDaemonStart()), so a port in use or a config it rejects stops it a moment after
        -- "service start" returned. Not running after a few seconds means KeelHost did not come
        -- up, which the installer reports, and a silent install exits with an error, rather than
        -- claim a working install.
        if not ServiceStaysRunning(_serviceName) then
            installx.LogPrint("Service " .. _serviceName .. " did not stay running; FrontAPC uses TCP ports "
                              .. "7840-7845 (control 7840, events 7841, kbase01 7842-7844, fs01 " .. FS_PORT
                              .. "), check whether another program holds one of them")
            ErrorHint(string.format(_strResource.SERVICE_NOT_STARTED, _serviceName,
                                    tostring(installx.ServiceState(_serviceName)), Join(_dirHost, "log")))
            return false
        end
        local archived, archiveError = DefaultArchiveToKeelBase()
        if not archived then
            ErrorHint(archiveError)
            return false
        end
    end

    InstallShortcuts()

    -- Last, and only a warning: KeelDeck files an extraction could not replace.
    CheckDeckFiles()

    -- The finish page only offers what was installed.
    if not ComponentPresent("FrontAPC.Tools") then
        installx.DuiOptionSelect("pathbtn", false, false)
        installx.DuiVisible("pathbtn", false)
    end

	Progress(100)
    return true
end

-- Adds <install>\Tools to PATH when asked and records that this setup added it. An entry that was
-- already there is someone else's (or an earlier run's of this installation, whose record stays)
-- and is not recorded. An entry whose record cannot be written is taken out again, so PATH never
-- keeps an entry the uninstaller would not know is FrontAPC's.
function AddToolsToPath()
    if PathHasEntry(_dirTools) then
        installx.LogPrint(_dirTools .. " already in PATH")
        return
    end
    local ok, errdesc = installx.SysPathAdd(_dirTools)
    if not (ok and PathHasEntry(_dirTools)) then
        installx.LogPrint("Could not add " .. _dirTools .. " to PATH: " .. tostring(errdesc))
        return
    end
    if not SetChecked(PRODUCT_KEY, PATH_RECORD, "1") then
        installx.LogPrint("Could not record the PATH entry " .. _dirTools .. ", taking it out again")
        RemovePathEntry(_dirTools)
    end
end

function _FinishInstall()
    if installx.DuiOptionSelect("pathbtn") then
        AddToolsToPath()
    end
    local deck = Join(_dirInstall, DECK_EXE)
    if not installx.SysGetArg("s") and installx.FilePathExists(deck) then
        if not installx.ProcessExecute('"' .. deck .. '"', false, 0) then
            installx.LogPrint("Could not launch KeelDeck: " .. deck)
        end
    end
end

function QueryByKey(keyName)
    if (keyName == "InstallPath") then
        return _dirInstall
    end
end
