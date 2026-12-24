-- FrontAPC setup script.
-- HRootKey, CSIDL, RunBatchFile, ErrorHint are provided by the framework base library.
--
-- FrontAPC is the FrontSensor soft-sensor product: the online engine runs on Windows as the
-- FrontSensor module of KeelHost, a LocalSystem Windows service; KeelDeck with the FrontSensor plugin
-- (SoftSensorPlugin) manages it; the offline modeler (FrontSensor.exe) builds the models. FrontAPC
-- gets a KeelHost of its own, apart from the KeelHost services other products install: its own copy
-- of KeelHost and zce.dll, its own service (FrontAPC) and ports (7840/7841), so that installing,
-- upgrading or removing either never touches the other. Everything lives in the install path (default C:\FrontAPC):
--   Host\                       KeelHost, its config keelhost.xml (seeded from keelhost.default.xml),
--                               modules\FrontSensor\ and keelhost.d\020-frontsensor.xml (instance fs01);
--                               modules\WinPy313\python\ the Python runtime of the script host
--   Data\                       KeelHost's projects_dir: the instances' projects and data (kept on uninstall)
--   Deck\                       KeelDeck with SoftSensorPlugin only
--   Modeler\                    the offline modeler FrontSensor.exe and its Qt runtime
--   Tools\                      frontsensorctrl.exe, frontsensor_paracmp.exe
--   Redist\                     vc_redist.x64.exe, opc\ the OPC Core Components installers
--   Uninstall\UnInstall.exe
--
-- Command line (also for a silent /s install):
--   /path=<dir>         install path instead of the recorded or default one
--   /service=<name>     Windows service name of FrontAPC's KeelHost instead of the recorded one or FrontAPC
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
	FRAGMENT_CONFLICT = "FrontSensor 实例配置与现有 KeelHost 配置部分重名，请先处理: ",
	SERVICE_TAKEN = "Windows 服务 %s 属于另一处安装（%s），请安装到那个目录，或用 /service= 换一个服务名",
	BAD_SERVICE_NAME = "服务名只能包含字母、数字、点、下划线和减号: ",
	BAD_PATH = "安装路径必须是本机磁盘上的绝对路径: ",
	UNSAFE_PATH = "无法安全地使用安装目录（%s，错误 %s）：路径上或目录里有链接点，或者目录、或目录里的文件是其他用户创建的。请检查并删除它，或换一个目录",
	PROCESS_NOT_STOPPED = "无法关闭 %s（错误 %s）。请退出该程序后重试",
	SERVICE_NOT_STARTED = "FrontAPC 服务 %s 没有启动起来（状态 %s），请查看 %s 下的日志",
	SERVICE_CONFIG_FAILED = "无法更新 FrontAPC 服务 %s 的可执行路径为 %s，请检查服务状态后重试",
	REQUIRED = "必装",
	INSTALLED = "已安装",
	INSTALLED_VERSION = "已安装版本 %s",
	NOTHING_SELECTED = "请至少选择一个组件",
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
	FRAGMENT_CONFLICT = "The FrontSensor instance config partly clashes with the KeelHost config; resolve it first: ",
	SERVICE_TAKEN = "The Windows service %s belongs to another installation (%s). Install into that directory, or choose another service name with /service=",
	BAD_SERVICE_NAME = "A service name may only contain letters, digits, dots, underscores and dashes: ",
	BAD_PATH = "The install path must be an absolute path on a local drive: ",
	UNSAFE_PATH = "Cannot use the install path safely (%s, error %s): a junction or link is on the way or inside, or another user created the directory or a file in it. Check and delete it, or choose another path",
	PROCESS_NOT_STOPPED = "Could not stop %s (error %s). Close the program and try again",
	SERVICE_NOT_STARTED = "The FrontAPC service %s did not start (state %s); see the logs in %s",
	SERVICE_CONFIG_FAILED = "Could not configure the FrontAPC service %s to run %s; check the service state and try again",
	REQUIRED = "required",
	INSTALLED = "installed",
	INSTALLED_VERSION = "Installed version %s",
	NOTHING_SELECTED = "Select at least one component",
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
-- service runs as LocalSystem and cannot use a mapped drive or another machine's share.
local function IsLocalAbsolutePath(path)
    return tostring(path or ""):match("^%a:\\") ~= nil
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

function DefaultServiceName()
    return NonEmpty(installx.SysGetArg("service"))
        or NonEmpty(installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, PRODUCT_KEY, "ServiceName"))
        or DEFAULT_SERVICE
end

-- The name goes into command lines and a registry path.
function ValidServiceName(name)
    return type(name) == "string" and name:match("^[%w%._%-]+$") ~= nil and #name <= 80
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
          desc = {"FrontAPC 专用的 KeelHost 服务（Windows 服务 FrontAPC，端口 7840/7841）、FrontSensor 模块和默认实例 fs01",
                  "FrontAPC's own KeelHost service (Windows service FrontAPC, ports 7840/7841), the FrontSensor module and the default instance fs01"} },
        { id = "Python", res = 161, marker = "Host\\modules\\WinPy313\\python\\Lib\\encodings\\__init__.py",
          deps = {"FrontAPC.Server"},
          name = {"Python 脚本运行时", "Python script runtime"},
          desc = {"FrontSensor 实例脚本（初始化、前处理、后处理）用的 Python 3.13 运行时，需要在线服务组件。不装时周期计算照常，脚本返回 PYUNAVAILABLE",
                  "Python 3.13 runtime for FrontSensor instance scripts (init, pre and post). Requires the online service. Without it the periodic computation still runs and scripts report PYUNAVAILABLE"} },
        { id = "KeelDeck", res = 162, marker = DECK_EXE,
          default_on_upgrade = true,
          name = {"KeelDeck 客户端", "KeelDeck client"},
          desc = {"FrontSensor 在线实例的组态与监视界面（KeelDeck，只带 FrontSensor 插件）",
                  "Configuration and monitoring UI of the FrontSensor online instances (KeelDeck with the FrontSensor plugin only)"} },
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

-- Components this setup recorded when it installed FrontAPC into the current install path.
local function RecordedComponents()
    local recorded, any = {}, false
    if not SamePath(installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, PRODUCT_KEY, "InstallPath"), _dirInstall) then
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

	_serviceName = DefaultServiceName()
	if not ValidServiceName(_serviceName) then
		table.insert(problems, _strResource.BAD_SERVICE_NAME .. tostring(_serviceName))
		_serviceName = DEFAULT_SERVICE
	end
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
    -- Once the user picks components, a bad /components argument no longer matters; a bad /service
    -- or /path was already replaced by the default.
    if _argError then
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

-- The executable a service runs, from its ImagePath: "\"C:\\..\\KeelHost.exe\" daemon FrontAPC", or
-- the same unquoted. nil when there is no such service.
function ServiceExecutable(name)
    local image = NonEmpty(installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, ServiceKey(name), "ImagePath"))
    if image == nil then return nil end
    local quoted = image:match('^%s*"([^"]+)"')
    if quoted then return quoted end
    return image:match("^%s*(.-%.[eE][xX][eE])") or image
end

-- A service of that name is fine when it does not exist or runs the KeelHost of this install path.
-- Anything else belongs to another installation, which this setup must neither stop nor replace.
function CheckServiceOwner()
    local exe = ServiceExecutable(_serviceName)
    if exe == nil then
        return true
    end
    for _, name in ipairs({"KeelHost.exe", "HostVM.exe"}) do
        if SamePath(exe, Join(_dirHost, name)) then return true end
    end
    return false, string.format(_strResource.SERVICE_TAKEN, _serviceName, exe)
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
    -- A service name other than the default (/service=) shows in the display name, so two FrontAPC
    -- services on one machine can be told apart.
    local display = SERVICE_DISPLAY_NAME
    if name ~= DEFAULT_SERVICE then
        display = display .. " (" .. name .. ")"
    end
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
function StopSelectedComponents()
    for _, key in ipairs({"FrontAPC.KeelDeck", "FrontAPC.Modeler", "FrontAPC.Tools"}) do
        if ComponentSelected(key) then
            local path = Join(_dirInstall, _items[key].marker)
            local stopped, code = installx.ProcessStopAtPath(path)
            if not stopped then
                return false, string.format(_strResource.PROCESS_NOT_STOPPED, path, code)
            end
        end
    end

    -- Stop the service and its workers, keeping the service configuration for the upgrade.
    if ComponentSelected("FrontAPC.Server") and ServiceRunning(_serviceName) then
        local keelhostExe = Join(_dirHost, HOST_EXE)
        local legacyExe = Join(_dirHost, "HostVM.exe")
        if installx.FilePathExists(keelhostExe) or not installx.FilePathExists(legacyExe) then
            HostCommand("service stop " .. _serviceName, 120)
        else
            installx.LogPrint("HostVM.exe service stop " .. _serviceName)
            installx.ProcessExecute("\"" .. legacyExe .. "\" service stop " .. _serviceName, true, 120)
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

-- Subvm names declared in keelhost.xml and in the XML fragments of keelhost.d\.
-- Returns nil and the file when one cannot be read: KeelHost would not start with it either.
function DeclaredSubvmNames()
    local declared = {}
    local mainConfig = Join(_dirHost, HOST_CONFIG)
    if installx.FilePathExists(mainConfig) then
        local names = installx.HostVMSubvmNames(mainConfig, false)
        if names == nil then return nil, mainConfig end
        for _, vmname in ipairs(names) do declared[vmname] = mainConfig end
    end
    local directory = Join(_dirHost, FRAGMENT_DIR)
    if installx.FilePathExists(directory) then
        local files = installx.FilePathListFiles(directory)
        if files == nil then return nil, directory end
        table.sort(files)
        for _, file in ipairs(files) do
            if file:lower():match("%.xml$") then
                local path = Join(directory, file)
                local names = installx.HostVMSubvmNames(path, true)
                if names == nil then return nil, path end
                for _, vmname in ipairs(names) do declared[vmname] = path end
            end
        end
    end
    return declared
end

-- The instance fs01 comes from keelhost.d\020-frontsensor.xml.template, copied to 020-frontsensor.xml
-- on the first install. An existing 020-frontsensor.xml is the site's (it may have been edited) and is kept.
-- When the site already declares every subvm of the template elsewhere (in keelhost.xml, say), the
-- fragment is not created: KeelHost refuses to start when a fragment repeats a declared name. Only
-- some of them declared is a conflict this setup cannot resolve. Returns false after showing the
-- error.
function InstallFrontSensorFragment()
    if not MigrateLegacyFragments() then
        return false
    end
    local fragment = Join(_dirHost, FS_FRAGMENT)
    local template = Join(_dirHost, FS_FRAGMENT_TEMPLATE)
    if installx.FilePathExists(fragment) then
        installx.LogPrint("Keep existing FrontSensor instance config: " .. fragment)
        return true
    end
    local names = installx.HostVMSubvmNames(template, true)
    if names == nil or #names == 0 then
        ErrorHint(_strResource.FRAGMENT_FAILED .. template)
        return false
    end
    local declared, unreadable = DeclaredSubvmNames()
    if declared == nil then
        ErrorHint(_strResource.FRAGMENT_FAILED .. unreadable)
        return false
    end
    local overlaps, where = 0, {}
    for _, vmname in ipairs(names) do
        if declared[vmname] then
            overlaps = overlaps + 1
            table.insert(where, vmname .. " (" .. declared[vmname] .. ")")
        end
    end
    if overlaps == #names then
        installx.LogPrint("FrontSensor instance already declared, not creating " .. fragment .. ": " .. table.concat(where, ", "))
        return true
    elseif overlaps > 0 then
        ErrorHint(_strResource.FRAGMENT_CONFLICT .. table.concat(where, ", "))
        return false
    end
    local ok, copyError = installx.FilePathCopy(template, fragment, true)
    if ok then
        installx.LogPrint("Created FrontSensor instance config " .. fragment)
        return true
    end
    -- CopyFile can leave a partial destination; one that already existed (ERROR_FILE_EXISTS,
    -- ERROR_ALREADY_EXISTS) was written by someone else and is not ours to delete.
    if copyError ~= 80 and copyError ~= 183 and installx.FilePathExists(fragment) then
        installx.FilePathDelete(fragment)
    end
    ErrorHint(_strResource.FRAGMENT_FAILED .. fragment)
    return false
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
        return
    end
    installx.ProcessExecute("\"" .. Join(_dirInstall, "Redist\\vc_redist.x64.exe") .. "\" /install /quiet /norestart", true, 300)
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

function InstallOpcCoreComponents()
    local opcDir = Join(_dirInstall, "Redist\\opc\\")
    if OpcProxiesUsable("") then
        installx.LogPrint("Skip OPC core components x64, already registered")
    else
        installx.ProcessExecute("\"" .. opcDir .. "GBDA_Install_Prereq_x64.msi\" /quiet /norestart", true, 300)
    end
    if OpcProxiesUsable("WOW6432Node\\") and OpcEnumUsable() then
        installx.LogPrint("Skip OPC core components x86, already registered")
    else
        installx.ProcessExecute("\"" .. opcDir .. "GBDA_Install_Prereq_x86.msi\" /quiet /norestart", true, 300)
    end
end

----------------------------------------------------------------------------------------------------
-- Post setup

local function Progress(percent)
	installx.DuiProgress("installprogress", percent, _strResource.LOADING  .. " " .. percent .. "%" )
end

-- The install and component records belong to FrontAPC.
function WriteRegistry()
    local function set(name, value)
        installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, PRODUCT_KEY, name, value)
    end
    set("InstallPath", _dirInstall)
    set("Version", _VERSION)
    set("ServiceName", _serviceName)
    for _, item in ipairs(_order) do
        if _selected[item.key] then
            installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, COMPONENTS_KEY, item.key, _VERSION)
        end
    end

    local uninstaller = Join(_dirInstall, UNINSTALL_EXE)
    local function uninst(name, value)
        installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, UNINST_KEY, name, value)
    end
    uninst("DisplayName", PRODUCT)
    uninst("DisplayVersion", _VERSION)
    uninst("Publisher", PUBLISHER)
    uninst("DisplayIcon", uninstaller)
    uninst("InstallLocation", _dirInstall)
    uninst("UninstallString", "\"" .. uninstaller .. "\"")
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
        installx.RegSetValue(hklm, PRODUCT_KEY, recordName, path)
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
        installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, PRODUCT_KEY, "StartMenuDir", menuDir)
    end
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

	Progress(94)
    InstallVcRuntime()

	Progress(95)
    if ComponentSelected("Common.OpcCore") then
        InstallOpcCoreComponents()
    end

	Progress(97)
    WriteRegistry()

	Progress(98)
    if server then
        local expectedExe = Join(_dirHost, HOST_EXE)
        if not ServiceExists(_serviceName) then
            HostCommand("service install " .. _serviceName, 60)
        elseif not SamePath(ServiceExecutable(_serviceName), expectedExe) then
            -- Owned service still registered to legacy Host\HostVM.exe: reconfigure binPath in
            -- place via sc.exe config to preserve logon account, recovery policy, start type, and
            -- description without deleting/recreating the service.
            local binPath = '\\"' .. expectedExe .. '\\" daemon ' .. _serviceName
            local cmd = 'sc.exe config ' .. _serviceName .. ' binPath= "' .. binPath .. '"'
            installx.LogPrint("Reconfigure service in place: " .. cmd)
            installx.ProcessExecute(cmd, true, 60)
        end
        if not SamePath(ServiceExecutable(_serviceName), expectedExe) then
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
            ErrorHint(string.format(_strResource.SERVICE_NOT_STARTED, _serviceName,
                                    tostring(installx.ServiceState(_serviceName)), Join(_dirHost, "log")))
            return false
        end
    end

    InstallShortcuts()

    -- The finish page only offers what was installed.
    if not ComponentPresent("FrontAPC.Tools") then
        installx.DuiOptionSelect("pathbtn", false, false)
        installx.DuiVisible("pathbtn", false)
    end

	Progress(100)
    return true
end

function _FinishInstall()
    if installx.DuiOptionSelect("pathbtn") then
        local ok, errdesc = installx.SysPathAdd(_dirTools)
        if not ok then
            installx.LogPrint(errdesc)
        end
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
