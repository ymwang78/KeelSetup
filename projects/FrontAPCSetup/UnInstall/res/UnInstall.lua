-- FrontAPC UnInstall script.
-- HRootKey, CSIDL, RunBatchFile, ErrorHint are provided by the framework base library.
--
-- The native host (CUninstallMainFrame) drives the UI, then calls:
--   OnInitialize()  -- when the window is ready
--   PreSetup()      -- after the user confirms (at once for /s), on the worker thread
-- Before PreSetup() the native host checks QueryByKey("RecordError") and that it runs from the
-- recorded install path (QueryByKey("InstallPath"), "" without a record); after it, it removes the
-- directory of the running UnInstall.exe (<InstallPath>\Uninstall), and the install path if nothing
-- is left in it.
--
-- PreSetup() undoes projects/FrontAPCSetup/Install/Install.lua, and only for a record that is
-- complete: the install path, Common.Runtime (every install records it), the install id matching
-- the marker file Install.lua writes into the install path, and no service name other than
-- FrontAPC (the only one Install.lua installs). A record short of any of them, or one that cannot be read, deletes
-- nothing: running setup again repairs it. Then, for the recorded components only: their programs
-- are stopped (KeelDeck, the modeler, the command-line tools, what runs from Host\), FrontAPC's own
-- KeelHost service is stopped and removed, their program directories (Host\, Deck\, Modeler\,
-- Tools\, Redist\) deleted; then the shortcuts it recorded, the PATH entry when it added it, the
-- registry entries and the marker. Every step is checked; the first that fails stops PreSetup with
-- the registry, the uninstall entry and the uninstaller in place, and QueryByKey("UninstallError")
-- tells the native host, which reports it (exit code 1) instead of removing itself: running the
-- uninstaller again retries. The instances' projects and data in Data\ (KeelHost's projects_dir) are never deleted,
-- nor are the OPC Core Components and the VC++ runtime, which other software may use. Nothing outside
-- the install path is touched: a service of the recorded name that runs another installation's
-- KeelHost stays as it is, and so do other products' installations.

local DEFAULT_PATH = "C:\\FrontAPC"
local DEFAULT_SERVICE = "FrontAPC"
local PRODUCT = "FrontAPC"
local VENDOR_KEY = "Software\\FrontAPC"  -- FrontAPC's own vendor key (OEM), nothing else under it
local PRODUCT_KEY = VENDOR_KEY
-- The shortcuts Install.lua records under PRODUCT_KEY, by value name.
local SHORTCUT_VALUES = {"DesktopShortcut", "DesktopModelerShortcut", "StartMenuDeckShortcut",
                         "StartMenuModelerShortcut", "StartMenuUninstallShortcut"}
local COMPONENTS_KEY = PRODUCT_KEY .. "\\Components"
local UNINSTALL_KEY = "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall"
local INSTALL_MARKER = "FrontAPC.install"  -- written by Install.lua: "FrontAPC <InstallId>"
local ENV_KEY = "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment"

local _dirInstall = DEFAULT_PATH
local _dirHost = DEFAULT_PATH .. "\\Host"
-- The directory that holds the running UnInstall.exe; the native host removes it.
local _dirExeHome = DEFAULT_PATH .. "\\Uninstall"
local _serviceName = DEFAULT_SERVICE

local _strResourceCN = {
    SETUP        = "FrontAPC 卸载程序",
    UNINSTALLING = "正在卸载",
    NO_RECORD    = "系统里没有 FrontAPC 的安装登记，卸载程序不删除任何东西",
    SERVICE_NOT_STOPPED = "FrontAPC 服务 %s 没有停下来（状态 %s），没有删除任何文件。请停止该服务后重新运行卸载",
    SERVICE_NOT_REMOVED = "无法删除 FrontAPC 服务 %s（状态 %s）。请关闭“服务”管理工具等打开它的程序后重新运行卸载",
    PROCESS_NOT_STOPPED = "无法关闭 %s（错误 %s）。请退出该程序后重新运行卸载",
    DELETE_FAILED = "无法删除 %s，可能有文件正被使用。请关闭相关程序后重新运行卸载",
    READ_FAILED  = "无法读取 FrontAPC 的安装登记 %s（错误 %s），卸载程序不删除任何东西。请以管理员身份重新运行卸载",
    INCOMPLETE   = "FrontAPC 的安装登记不完整或与安装目录不符（%s），卸载程序不删除任何东西。请重新运行 FrontAPC 安装程序修复后再卸载",
    SERVICE_OTHER_RECORDED = "FrontAPC 登记的服务名是 %s，本卸载程序只管理名为 FrontAPC 的服务，无法确定服务的归属，不删除任何东西。请用安装它的那个版本的卸载程序卸载",
    SERVICE_UNCERTAIN = "无法确定哪个 Windows 服务在用本安装目录，卸载程序不删除任何东西。原因见卸载日志，排除后重新运行卸载",
    SERVICE_OWN_UNREADABLE = "无法读取 Windows 服务 %s 的注册表键，无法确定它是否属于本安装，卸载程序不删除任何东西。请检查该键的权限后重新运行卸载",
    SERVICE_OTHER = "Windows 服务 %s 的配置（%s）指向 %s，而 FrontAPC 的服务只叫 FrontAPC，无法确定它的归属，卸载程序不删除任何东西。请检查该服务：它若是 FrontAPC 早期安装留下的，先用原来的程序卸载它，再重新运行卸载",
    SERVICE_RESCAN_FAILED = "删除 Host 之前复查时无法确定还有没有 Windows 服务在用它：没有删除程序目录，安装登记保留。原因见卸载日志，排除后重新运行卸载",
    SERVICE_RESCAN_UNCERTAIN = "FrontAPC 服务已删除，但删除 Host 之前复查时无法确定还有没有别的 Windows 服务在用它：没有删除程序目录，安装登记保留。原因见卸载日志，排除后重新运行卸载",
    SERVICE_STILL_REFERS = "删除 Host 之前复查：Windows 服务 %s 的配置（%s）仍指向 %s，没有删除 Host，登记保留。请处理该服务后重新运行卸载",
    SERVICE_UNVERIFIED = "无法核实 Windows 服务 %s 的配置（%s）是否指向 %s（未展开的环境变量、. / .. 路径段，或同名服务运行的不是本目录的 KeelHost.exe），卸载程序不删除任何东西。请检查该服务的配置后重新运行卸载",
    SERVICE_UNRECORDED = "FrontAPC 的登记里没有服务名，而服务 %s 指向 %s，无法确定它的归属，卸载程序不删除任何东西。请恢复 HKLM\\Software\\FrontAPC 的 ServiceName 后重新运行卸载",
    PATH_NOT_REMOVED = "无法从系统 PATH 中删除 %s。请检查权限后重新运行卸载",
    REGISTRY_NOT_REMOVED = "无法删除注册表 HKLM\\%s。请以管理员身份重新运行卸载",
}

local _strResourceEN = {
    SETUP        = "FrontAPC Uninstall",
    UNINSTALLING = "Uninstalling",
    NO_RECORD    = "FrontAPC has no installation record on this machine; the uninstaller deletes nothing",
    SERVICE_NOT_STOPPED = "The FrontAPC service %s did not stop (state %s); no file was deleted. Stop the service and run the uninstaller again",
    SERVICE_NOT_REMOVED = "Could not delete the FrontAPC service %s (state %s). Close programs that hold it open, such as the Services console, and run the uninstaller again",
    PROCESS_NOT_STOPPED = "Could not stop %s (error %s). Close the program and run the uninstaller again",
    DELETE_FAILED = "Could not delete %s; files may be in use. Close the programs and run the uninstaller again",
    READ_FAILED  = "Could not read the FrontAPC installation record %s (error %s); the uninstaller deletes nothing. Run it again as an administrator",
    INCOMPLETE   = "The FrontAPC installation record is incomplete or does not match the install path (%s); the uninstaller deletes nothing. Run FrontAPC setup again to repair it, then uninstall",
    SERVICE_OTHER_RECORDED = "FrontAPC is recorded with the service name %s, but this uninstaller only manages a service named FrontAPC, so it deletes nothing. Uninstall with the uninstaller of the version that installed it",
    SERVICE_UNCERTAIN = "Cannot tell which Windows services use this install path. The uninstaller deletes nothing; see the uninstall log for the cause, remove it and run it again",
    SERVICE_OWN_UNREADABLE = "Cannot read the registry key of the Windows service %s, so it cannot be told to be this installation's; the uninstaller deletes nothing. Check that key's permissions and run it again",
    SERVICE_OTHER = "The Windows service %s (%s) refers to %s, but FrontAPC's service is only ever named FrontAPC, so it cannot be told to be FrontAPC's; the uninstaller deletes nothing. Check that service: if an early FrontAPC installation left it, uninstall that with its own setup, then run this uninstaller again",
    SERVICE_RESCAN_FAILED = "Checking again before deleting Host could not tell whether a Windows service still uses it: the program directories were not deleted and the installation record stays. See the uninstall log for the cause, remove it and run the uninstaller again",
    SERVICE_RESCAN_UNCERTAIN = "The FrontAPC service was removed, but checking again before deleting Host could not tell whether another Windows service still uses it: the program directories were not deleted and the installation record stays. See the uninstall log for the cause, remove it and run the uninstaller again",
    SERVICE_STILL_REFERS = "Checked again before deleting Host: the Windows service %s (%s) still refers to %s, so Host was not deleted and the record stays. Deal with that service and run the uninstaller again",
    SERVICE_UNVERIFIED = "Cannot verify whether the Windows service %s (%s) refers to %s (an unexpanded environment variable, a . or .. component, or the FrontAPC service running something other than this KeelHost.exe); the uninstaller deletes nothing. Check that service's configuration and run the uninstaller again",
    SERVICE_UNRECORDED = "FrontAPC's record has no service name while the service %s refers to %s, so it cannot be told to be FrontAPC's; the uninstaller deletes nothing. Restore ServiceName under HKLM\\Software\\FrontAPC and run the uninstaller again",
    PATH_NOT_REMOVED = "Could not remove %s from the system PATH. Check the permissions and run the uninstaller again",
    REGISTRY_NOT_REMOVED = "Could not delete HKLM\\%s. Run the uninstaller again as an administrator",
}

local _strResource = _strResourceCN

local function NonEmpty(value)
    if value == nil or value == true or value == false then return nil end
    value = tostring(value)
    if value == "" then return nil end
    return value
end

local function NormalizePath(path)
    local value = tostring(path or ""):gsub("/", "\\")
    value = value:gsub("\\+$", "")
    return value
end

local function SamePath(a, b)
    return a ~= nil and b ~= nil and NormalizePath(a):lower() == NormalizePath(b):lower()
end

local function Join(dir, name)
    if dir:sub(-1) == "\\" then return dir .. name end
    return dir .. "\\" .. name
end

local function resetInstallPath(installPath)
    _dirInstall = NormalizePath(NonEmpty(installPath) or DEFAULT_PATH)
    if _dirInstall:match("^%a:$") then _dirInstall = _dirInstall .. "\\" end
    _dirHost = Join(_dirInstall, "Host")
    _dirExeHome = Join(_dirInstall, "Uninstall")
end

local function regGet(path, name)
    return installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, path, name)
end

-- The value (non-empty, as a string); nil and false when it is not there; nil and the Win32 error
-- when it cannot be read (it may be there).
local function regQuery(path, name)
    local value, code = installx.RegQueryValue(HRootKey.HKEY_LOCAL_MACHINE, path, name)
    if value ~= nil then return NonEmpty(value), nil end
    if code == 2 then return nil, false end
    return nil, code or "?"
end

-- True when path is gone afterwards.
local function deleteIfExists(path)
    if path ~= nil and path ~= "" and installx.FilePathExists(path) then
        installx.LogPrint("Delete: " .. path)
        installx.FilePathDelete(path)
        return not installx.FilePathExists(path)
    end
    return true
end

local function pathHasEntry(dir)
    for entry in tostring(regGet(ENV_KEY, "Path") or ""):gmatch("([^;]+)") do
        if SamePath(entry, dir) then return true end
    end
    return false
end

-- Removes dir from the system PATH (reverse of Install's SysPathAdd); true when it is gone
-- afterwards. RegSetValue keeps PATH a REG_EXPAND_SZ.
local function removePathEntry(dir)
    local pathValue = regGet(ENV_KEY, "Path")
    if type(pathValue) ~= "string" then return not pathHasEntry(dir) end
    local kept, removed = {}, false
    for entry in pathValue:gmatch("([^;]+)") do
        if SamePath(entry, dir) then
            removed = true
        else
            table.insert(kept, entry)
        end
    end
    if removed then
        installx.LogPrint("Remove " .. dir .. " from PATH")
        installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, ENV_KEY, "Path", table.concat(kept, ";"))
    end
    return not pathHasEntry(dir)
end

local function serviceKey(name)
    return "SYSTEM\\CurrentControlSet\\Services\\" .. name
end

-- What the service is to this install path's Host\, by ServiceRunsHost on readRecord's scan: the one
-- judgement setup uses as well.
local _serviceRun = "unknown"

-- The service runs the KeelHost of this install path (and not another installation's).
function ServiceIsOurs()
    return _serviceRun == "keelhost" or _serviceRun == "hostvm"
end

-- Polls the service control manager until done(state) or about `seconds` have passed.
local function waitService(name, seconds, done)
    local state
    for _ = 1, seconds do
        state = installx.ServiceState(name)
        if done(state) then return true, state end
        installx.Sleep(1000)
    end
    state = installx.ServiceState(name)
    return done(state), state
end

local function hostCommand(args, waitSec)
    local keelhost = Join(_dirHost, "KeelHost.exe")
    local legacy = Join(_dirHost, "HostVM.exe")
    local exe = installx.FilePathExists(keelhost) and keelhost
        or (installx.FilePathExists(legacy) and legacy)
        or keelhost
    installx.LogPrint(exe .. " " .. args)
    installx.ProcessExecute("\"" .. exe .. "\" " .. args, true, waitSec)
end

-- Program directories by the component that puts them there. Uninstall\ is the native host's.
local COMPONENT_DIRS = {
    {"FrontAPC.Server", "Host"}, {"FrontAPC.Python", "Host"}, {"FrontAPC.KeelDeck", "Deck"},
    {"FrontAPC.Modeler", "Modeler"}, {"FrontAPC.Tools", "Tools"},
    {"Common.Runtime", "Redist"}, {"Common.OpcCore", "Redist"},
}
-- The programs of a component that may run from the install path; Host\'s once the service has
-- stopped.
local CLIENT_PROGRAMS = {
    {"FrontAPC.KeelDeck", "Deck\\FrontAPC.exe"}, {"FrontAPC.KeelDeck", "Deck\\KeelDeck.exe"},
    {"FrontAPC.Modeler", "Modeler\\FrontSensor.exe"},
    {"FrontAPC.Tools", "Tools\\frontsensorctrl.exe"}, {"FrontAPC.Tools", "Tools\\frontsensor_paracmp.exe"},
}
-- Also stop legacy KeelBase guarded worker processes in case an installation predates the removal
-- of the built-in KeelBase bundle.
local HOST_PROGRAMS = {"KeelHost.exe", "HostVM.exe", "modules\\FrontSensor\\frontsensor_scripthost.exe",
                       "modules\\KeelBase\\guarded\\release\\keelbaseguard.exe",
                       "modules\\KeelBase\\guarded\\release\\KeelHost.exe"}

local _recordPath = nil   -- the recorded install path, nil without a record
local _recordError = nil  -- why the record cannot be used, nil when it is complete
local _components = {}    -- recorded component keys -> true

-- Reads the record and checks that it is complete and describes the install path: the install
-- path, Common.Runtime, the install id matching the marker in the install path, and no service
-- name other than FrontAPC. Sets _recordError otherwise.
local function readRecord()
    _recordPath, _recordError, _components, _serviceRun = nil, nil, {}, "unknown"
    local path, code = regQuery(PRODUCT_KEY, "InstallPath")
    if code then
        _recordError = string.format(_strResource.READ_FAILED, "InstallPath", tostring(code))
        return
    end
    if path == nil then
        _recordError = _strResource.NO_RECORD
        return
    end
    _recordPath = path
    resetInstallPath(path)

    for _, entry in ipairs(COMPONENT_DIRS) do
        local value, err = regQuery(COMPONENTS_KEY, entry[1])
        if err then
            _recordError = string.format(_strResource.READ_FAILED, "Components\\" .. entry[1], tostring(err))
            return
        end
        _components[entry[1]] = value ~= nil
    end
    if not _components["Common.Runtime"] then
        _recordError = string.format(_strResource.INCOMPLETE, "Components\\Common.Runtime")
        return
    end

    local id, idError = regQuery(PRODUCT_KEY, "InstallId")
    if idError then
        _recordError = string.format(_strResource.READ_FAILED, "InstallId", tostring(idError))
        return
    end
    local marker = Join(_dirInstall, INSTALL_MARKER)
    if id == nil or installx.FileReadText(marker) ~= PRODUCT .. " " .. id .. "\n" then
        _recordError = string.format(_strResource.INCOMPLETE, id == nil and "InstallId" or marker)
        return
    end

    -- The service is always FrontAPC (Install.lua refuses /service=), but an early build allowed
    -- other names: removing Host\ while such a service may run it would leave the service behind.
    -- See ServiceOwnershipProblem: any doubt deletes nothing.
    _serviceName = DEFAULT_SERVICE
    local serviceProblem, scan = ServiceOwnershipProblem(PRODUCT_KEY, _dirHost, _strResource)
    _serviceRun = ServiceRunsHost(scan)
    if serviceProblem then
        _recordError = serviceProblem
        return
    end
    if ServiceIsOurs() and not _components["FrontAPC.Server"] then
        _recordError = string.format(_strResource.INCOMPLETE, "Components\\FrontAPC.Server")
    end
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

function OnInitialize()
    local acp = installx.SysACP()
    if acp == 936 then
        _strResource = _strResourceCN
    else
        _strResource = _strResourceEN
    end
    readRecord()
    installx.LogPrint("UnInstall OnInitialize, install path: " .. tostring(_recordPath) .. ", service: "
                      .. _serviceName .. (_recordError and (", " .. _recordError) or ""))
end

local _failure = nil  -- the message of the step that failed, for the native host

local function fail(message)
    _failure = message
    installx.LogPrint("UnInstall failed: " .. message)
end

local function stopProgram(path)
    local stopped, code = installx.ProcessStopAtPath(path)
    if not stopped then
        return false, string.format(_strResource.PROCESS_NOT_STOPPED, path, tostring(code))
    end
    return true
end

function PreSetup()
    installx.LogPrint("UnInstall PreSetup begin")
    _failure = nil
    readRecord()
    if _recordError then
        return fail(_recordError)
    end

    -- 1. The client programs of the recorded components.
    for _, entry in ipairs(CLIENT_PROGRAMS) do
        if _components[entry[1]] then
            local stopped, problem = stopProgram(Join(_dirInstall, entry[2]))
            if not stopped then return fail(problem) end
        end
    end

    -- 2. FrontAPC's KeelHost service: stopped, each confirmed by the service control manager. A
    --    service of the recorded name that runs another installation stays.
    if ServiceIsOurs() then
        local state = installx.ServiceState(_serviceName)
        if state ~= nil and state ~= "stopped" then
            if state ~= "unknown" then hostCommand("service stop " .. _serviceName, 120) end
            local stopped, now = waitService(_serviceName, 30, function(s) return s == nil or s == "stopped" end)
            if not stopped then
                return fail(string.format(_strResource.SERVICE_NOT_STOPPED, _serviceName, tostring(now)))
            end
        end
    end

    -- 3. Whatever still runs from Host\ (a worker or script host left behind), then the service.
    local dirs, seen = {}, {}
    for _, entry in ipairs(COMPONENT_DIRS) do
        if _components[entry[1]] and not seen[entry[2]] then
            seen[entry[2]] = true
            table.insert(dirs, Join(_dirInstall, entry[2]))
        end
    end
    if seen["Host"] then
        for _, relative in ipairs(HOST_PROGRAMS) do
            local stopped, problem = stopProgram(Join(_dirHost, relative))
            if not stopped then return fail(problem) end
        end
    end
    local serviceRemoved = false
    if ServiceIsOurs() then
        hostCommand("service remove " .. _serviceName, 60)
        local removed, now = waitService(_serviceName, 10, function(s) return s == nil end)
        if not removed then
            return fail(string.format(_strResource.SERVICE_NOT_REMOVED, _serviceName, tostring(now)))
        end
        serviceRemoved = true
    end

    -- 4. The program directories of the recorded components. Data\ stays. Host\ only once a fresh
    --    scan finds no service (FrontAPC included) referring to it any more.
    if seen["Host"] then
        local served = HostStillServed(_dirHost, _strResource, serviceRemoved)
        if served then return fail(served) end
    end
    for _, dir in ipairs(dirs) do
        if not deleteIfExists(dir) then
            return fail(string.format(_strResource.DELETE_FAILED, dir))
        end
    end

    -- 5. The shortcuts this setup recorded (a file of the same name it did not create stays), the
    --    Start menu folder once it is empty. A shortcut is only deleted when the recorded path still
    --    is the standard one, under the public desktop or Start menu.
    local desktop = NonEmpty(installx.FilePathGetSpecialLocation(CSIDL.COMMON_DESKTOPDIRECTORY))
    local startMenu = NonEmpty(installx.FilePathGetSpecialLocation(CSIDL.COMMON_STARTMENU))
    local function underShellFolder(path)
        for _, folder in ipairs({desktop, startMenu}) do
            if folder and NormalizePath(path):lower():sub(1, #NormalizePath(folder) + 1) == NormalizePath(folder):lower() .. "\\" then
                return true
            end
        end
        return false
    end
    for _, value in ipairs(SHORTCUT_VALUES) do
        local path = NonEmpty(regGet(PRODUCT_KEY, value))
        if path and path:lower():match("%.lnk$") and underShellFolder(path) and not deleteIfExists(path) then
            return fail(string.format(_strResource.DELETE_FAILED, path))
        end
    end
    local menuDir = NonEmpty(regGet(PRODUCT_KEY, "StartMenuDir"))
    if menuDir and startMenu and SamePath(menuDir, Join(startMenu, "Programs\\" .. PRODUCT)) then
        local left = installx.FilePathListFiles(menuDir)
        local subdirs = installx.FilePathListDirs and installx.FilePathListDirs(menuDir) or {}
        if left ~= nil and #left == 0 and (subdirs == nil or #subdirs == 0) then
            deleteIfExists(menuDir)
        end
    end

    -- 6. PATH, only when this setup added the entry.
    local tools = Join(_dirInstall, "Tools")
    if regGet(PRODUCT_KEY, "ToolsPathAdded") == "1" and not removePathEntry(tools) then
        return fail(string.format(_strResource.PATH_NOT_REMOVED, tools))
    end

    -- 7. The registration: the uninstall entry first, FrontAPC's key last, so that a failure leaves
    --    the record that lets the uninstaller run again. Each is confirmed gone.
    local hklm = HRootKey.HKEY_LOCAL_MACHINE
    local entryKey = UNINSTALL_KEY .. "\\" .. PRODUCT
    installx.RegDeleteKey(hklm, UNINSTALL_KEY, PRODUCT)
    local _, entryLeft = regQuery(entryKey, "UninstallString")
    if entryLeft ~= false then
        return fail(string.format(_strResource.REGISTRY_NOT_REMOVED, entryKey))
    end
    installx.RegDeleteKey(hklm, "Software", PRODUCT)
    local _, productLeft = regQuery(PRODUCT_KEY, "InstallPath")
    local _, componentsLeft = regQuery(COMPONENTS_KEY, "Common.Runtime")
    if productLeft ~= false or componentsLeft ~= false then
        return fail(string.format(_strResource.REGISTRY_NOT_REMOVED, PRODUCT_KEY))
    end

    -- 8. The install marker, last: once the record is gone it proves nothing, and a marker left
    --    behind does not keep setup from installing here again.
    if not deleteIfExists(Join(_dirInstall, INSTALL_MARKER)) then
        installx.LogPrint("Could not delete " .. Join(_dirInstall, INSTALL_MARKER))
    end

    installx.LogPrint("UnInstall PreSetup done, exe home left for native cleanup: " .. _dirExeHome)
end

function PostSetup()
end

function OnButtonClick(btnName)
end

function QueryByKey(keyName)
    if keyName == "InstallPath" then
        return _recordPath and _dirInstall or ""  -- the native host reads a string: never nil
    elseif keyName == "AppHome" then
        return _dirExeHome
    elseif keyName == "RecordError" then
        return _recordError or ""
    elseif keyName == "UninstallError" then
        return _failure or ""
    end
end
