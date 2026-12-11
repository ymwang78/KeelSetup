-- HRootKey, CSIDL, RunBatchFile, ErrorHint are provided by the framework base library.

-- Resource ID constants (mirrors resource.h)
local RES = {
    LICENSE  = 133,  -- IDR_REGCONTENT1
    SOFT1    = 134,  -- IDR_INSTALLSOFT1 (Win32.7z)
    SOFT2    = 139,  -- IDR_INSTALLSOFT2 (WinPy313.7z)
    SOFT3    = 140,  -- IDR_INSTALLSOFT3 (TaiJiDataSvc.7z)
    BACKGROUND = 138, -- IDB_RES_BACKGROUND
}

local _VERSION = "5.2.41.3"
-- apps/TaiJiMPC5/build_package.py writes the file version of the Common\vcredist\vc_redist.x64.exe it
-- packs here at build time and restores it afterwards: the programs need at least the VC++ runtime of
-- the toolset that built them, which is the one bundled.
local VC_REDIST_VERSION = "14.51.36231.0"
local _dirCompany = "C:\\TaijiControl"
local _dirExeHomeDir = _dirCompany .. "\\TaiJiMPC5"
local _dirExeFullPath = _dirCompany .. "\\TaiJiMPC5\\TaiJiMPC.exe"
local _dirExe6HomeDir = _dirCompany .. "\\TaiJiMPC6"
local _dirExe6FullPath = _dirCompany .. "\\TaiJiMPC6\\TaiJiMPC.exe"

local _bCustomPath = false
local _installTaiJiDataSvc = false
local _installWinPy313 = true

local _strResourceCN = {
	SETUP = "泰极MPC安装程序",
	CHOOSE_INSTALL_PATH = "选择安装路径",
	LICENSE = "安装许可协议",
	SPACE_NOT_ENOUGH = "系统空间不足",
	SPACE_HINT = "系统空间不足，需要500M以上空间，请另外选择安装位置",
	MKDIR_FAILED = "创建目录失败: ",
	LOADING = "正在加载",
	HOSTVM5_CONFIG_FAILED = "无法迁移或生成 HostVM5 配置文件: ",
	HOSTVM5_STALE_FAILED = "无法删除旧版本留下的 HostVM5 文件: ",
	VC_RUNTIME_OLD = "VC++ 运行库升级失败：当前版本 %s，本程序需要 %s 或更新的版本，否则泰极MPC 和 HostVM5 无法启动。请重启计算机后以管理员身份运行 %s",
	VC_RUNTIME_NONE = "未安装",
}

local _strResourceEN = {
	SETUP = "Setup",
	CHOOSE_INSTALL_PATH = "Choose Install Path",
	LICENSE = "License Agreement",
	SPACE_NOT_ENOUGH = "System space is not enough",
	SPACE_HINT = "System space is not enough, need more than 500M, please choose another install path",
	MKDIR_FAILED = "Make dir failed: ",
	LOADING = "Loading",
	HOSTVM5_CONFIG_FAILED = "Failed to migrate or create the HostVM5 config: ",
	HOSTVM5_STALE_FAILED = "Failed to delete a legacy HostVM5 file: ",
	VC_RUNTIME_OLD = "Failed to update the VC++ runtime: it is %s, and Tai-Ji MPC and HostVM5 need %s or newer to start. Restart the computer and run %s as administrator",
	VC_RUNTIME_NONE = "not installed",
}

local _strResource = _strResourceCN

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

-- Executable path of a Windows service from its ImagePath registry value, or nil when absent.
local function ServiceExecutable(name)
    local image = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE,
        "SYSTEM\\CurrentControlSet\\Services\\" .. name, "ImagePath")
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

local function ServiceActiveUnderDir(serviceName, subdir)
    local exe = ServiceExecutable(serviceName)
    if exe == nil or not IsUnderDir(exe, _dirCompany .. "\\" .. subdir) then
        return false
    end
    local state = installx.ServiceState(serviceName)
    return state ~= nil and state ~= "stopped"
end

-- True when TaijiMPC6's host service (new "KeelHost" under KeelHost\, migrated legacy "HostVM"
-- under KeelHost\, or un-migrated legacy "HostVM" under HostVM\) is not stopped. Its processes
-- hold files in WinPy313 and Common open, so StartSetup skips those directories when they already
-- exist instead of stopping TaijiMPC6's host.
function IsTaijiMPC6HostVMRunning()
    return ServiceActiveUnderDir("KeelHost", "KeelHost")
        or ServiceActiveUnderDir("HostVM", "KeelHost")
        or ServiceActiveUnderDir("HostVM", "HostVM")
end

-- True when the HostVM5 Windows service points to this install root's HostVM5\KeelHost.exe
-- (current) or HostVM5\HostVM.exe (legacy pre-KeelHost MPC5 installation).
function HostVM5ServiceIsOurs()
    local exe = ServiceExecutable("HostVM5")
    if exe == nil then return false end
    return SamePath(exe, _dirCompany .. "\\HostVM5\\KeelHost.exe")
        or SamePath(exe, _dirCompany .. "\\HostVM5\\HostVM.exe")
end

function ResetInstallPath(installPath)
    _dirCompany = NormalizePath(installPath)
    _dirExeHomeDir = _dirCompany .. "\\TaiJiMPC5"
    _dirExeFullPath = _dirCompany .. "\\TaiJiMPC5\\TaiJiMPC.exe"
    _dirExe6HomeDir = _dirCompany .. "\\TaiJiMPC6"
    _dirExe6FullPath = _dirCompany .. "\\TaiJiMPC6\\TaiJiMPC.exe"
end

function OnInitialize()
    _dirCompany = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl", "InstallPath")
    if (_dirCompany == nil or _dirCompany == "") then
        _dirCompany = "C:\\TaijiControl"
    end
    ResetInstallPath(_dirCompany)
    installx.DuiText("pathedit", _dirCompany)
	local acp = installx.SysACP()
	if acp == 936 then
		_strResource = _strResourceCN
	else
		_strResource = _strResourceEN
	end
	installx.LogPrint("ACP: ", acp)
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
        installPath = installx.FilePathChoose(_strResource.CHOOSE_INSTALL_PATH, _dirCompany)
        installx.DuiText("pathedit", installPath)
        ResetInstallPath(installPath)
    elseif (btnName == "closebtn") then
        if (installx.DuiTabSelect("installlayout") > 0) then
            installx.DuiTabSelect("installlayout", 0)
            installx.DuiVisible("custombtn", true)
            installx.DuiText("titletext", _strResource.SETUP)
            installx.DuiTextColor("titletext", 0xFFFFFFFF)
            installx.DuiSetBkImage("mainlayout", "res='" .. RES.BACKGROUND .. "' restype='png' source='0,0,600,221' corner='300,208,5,5'")
        else
            installx.DuiMessage(0x10, 0, 0) -- WM_CLOSE
        end
    elseif (btnName == "lookprotbtn") then
        if (installx.DuiVisible("customlayout")) then
            CustomLayeroutHide()
        end
        installx.DuiTabSelect("installlayout", 1)
        installx.DuiVisible("custombtn", false)
        installx.DuiText("titletext", _strResource.LICENSE)
        installx.DuiTextColor("titletext", 0xFF5DA5FF)
        installx.DuiText("portcontent", RES.LICENSE)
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
        installx.DuiEnable("starinstallbtn", isSelected)
    end
end

local _image_index = 0
local _lastPercent = 0   -- prevents progress bar going backwards during parallel extraction

-- Progress ranges based on actual 7z file sizes (Win32:163MB, WinPy313:1121MB, TaiJiDataSvc:29MB, total ~1312MB)
-- SOFT1 (Win32.7z,  163MB): 5%~16%  (11 points, ~12%)
-- SOFT2 (WinPy313.7z, 1121MB): 16%~90% (74 points, ~85%)
-- SOFT3 (TaiJiDataSvc.7z, 29MB): 90%~92% (2 points, ~3%)

function OnUnzipProgress(nNotifyID, nTotalFileNum, nCurFileIndex, nTotalSize, nCurrentSize)
	-- If this is the callback with completion values (-1), skip updating progress here
	if nCurFileIndex == -1 or nTotalFileNum == -1 then
		return
	end

	local percent

	if nNotifyID == RES.SOFT1 then
		local span = _installWinPy313 and 11 or 85
		percent = 5 + math.floor(span * nCurFileIndex / nTotalFileNum)
	elseif nNotifyID == RES.SOFT2 then
		percent = 16 + math.floor(74 * nCurFileIndex / nTotalFileNum)
	elseif nNotifyID == RES.SOFT3 then
		percent = 90 + math.floor(2 * nCurFileIndex / nTotalFileNum)
	else
		return
	end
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

function CheckDiskSpace()
    freeSystemSpace = installx.DiskFreeSpace("")
    if (freeSystemSpace <= 10*1024*1024) then
        ErrorHint(_strResource.SPACE_NOT_ENOUGH)
        return false
    end
    freeSpace = installx.DiskFreeSpace(_dirCompany) or 500 * 1024 * 1024
    if (freeSpace < 500 * 1024 * 1024) then
        ErrorHint(_strResource.SPACE_HINT)
        return false
    end
    return true
end

function CustomLayeroutHide()
    installx.DuiVisible("customlayout", false)
    installx.DuiWindowPos("_MainFrame", 0, 0, 600, 380)
end

function KillProcesses()

	installx.LogPrint("KillProcesses TaiJiOPCSim.exe ...")
    installx.ProcessKill("TaiJiOPCSim.exe")

	installx.LogPrint("Stop TaiJiMPC5 client: " .. _dirExeFullPath)
    installx.ProcessStopAtPath(_dirExeFullPath)

	local hostvm5Keel = _dirCompany .. "\\HostVM5\\KeelHost.exe"
	local hostvm5Legacy = _dirCompany .. "\\HostVM5\\HostVM.exe"
	local regExe = ServiceExecutable("HostVM5")
	if regExe ~= nil then
		if HostVM5ServiceIsOurs() then
			local ctrlExe
			if installx.FilePathExists(regExe) then
				ctrlExe = regExe
			elseif installx.FilePathExists(hostvm5Keel) then
				ctrlExe = hostvm5Keel
			elseif installx.FilePathExists(hostvm5Legacy) then
				ctrlExe = hostvm5Legacy
			end
			if ctrlExe then
				if SamePath(ctrlExe, hostvm5Legacy) then
					installx.ProcessExecute("\"" .. ctrlExe .. "\" --stop HostVM5")
				end
				installx.ProcessExecute("\"" .. ctrlExe .. "\" service stop HostVM5")
				if SamePath(ctrlExe, hostvm5Legacy) then
					installx.ProcessExecute("\"" .. ctrlExe .. "\" --uninstall HostVM5")
				end
				installx.ProcessExecute("\"" .. ctrlExe .. "\" service remove HostVM5")
			else
				local state = installx.ServiceState("HostVM5")
				if state ~= nil and state ~= "stopped" then
					installx.ProcessExecute("net.exe stop HostVM5", true, 30)
				end
				installx.ProcessExecute("sc.exe delete HostVM5", true, 15)
			end
		else
			installx.LogPrint("Skip HostVM5 service: belongs to another installation (" .. regExe .. ")")
		end
	end

	installx.LogPrint("Stop HostVM5 process: " .. hostvm5Keel)
    installx.ProcessStopAtPath(hostvm5Keel)
	if installx.FilePathExists(hostvm5Legacy) or (regExe ~= nil and SamePath(regExe, hostvm5Legacy)) then
		installx.LogPrint("Stop legacy HostVM5 process: " .. hostvm5Legacy)
		installx.ProcessStopAtPath(hostvm5Legacy)
	end

	installx.LogPrint("Leave TaijiMPC6 KeelHost/HostVM running")

end

function StartSetup()

	installx.LogPrint("Require Admin Promote ...")
    isAdmin = installx.RunAsAdmin()

    KillProcesses()

	installx.LogPrint("CheckDiskSpace ...")
    if ( not CheckDiskSpace() ) then 
        return
    end

	installx.LogPrint("Check Exists " .. _dirCompany .. " ...")
	if not installx.FilePathExists(_dirCompany) then
		installx.LogPrint("Makedir " .. _dirCompany .. " ...")
		if (not installx.FilePathMkdir(_dirCompany)) then
			ErrorHint(_strResource.MKDIR_FAILED .. _dirCompany)
			return
		end
	end

    CustomLayeroutHide()
    installx.DuiVisible("custombtn", false)
    installx.DuiVisible("errortiplab", false)

    installx.DuiEnable("closebtn", false)
    installx.DuiVisible("starinstallbtn", false)
    installx.DuiVisible("sureportlayout", false)
    installx.DuiVisible("installprogress", true)

	local _dirTaiJiDataSvc = _dirCompany .. "\\TaiJiDataSvc"
	_installTaiJiDataSvc = not installx.FilePathExists(_dirTaiJiDataSvc)

	local hostvm6Running = IsTaijiMPC6HostVMRunning()
	local dataCollectorRunning = ServiceActiveUnderDir("TaiJiDataCollector", "TaiJiDataClient")
	local pySimRunning = ServiceActiveUnderDir("TaiJiOPCSim", "TaiJiPYSim")
	local _dirWinPy313 = _dirCompany .. "\\WinPy313"
	local _dirCommon = _dirCompany .. "\\Common"
	local _dirDataClient = _dirCompany .. "\\TaiJiDataClient"
	local _dirPYSim = _dirCompany .. "\\TaiJiPYSim"
	local skipWinPy313 = (hostvm6Running or dataCollectorRunning) and installx.FilePathExists(_dirWinPy313)
	local skipCommon = hostvm6Running and installx.FilePathExists(_dirCommon)
	local skipDataClient = dataCollectorRunning and installx.FilePathExists(_dirDataClient)
	local skipPYSim = pySimRunning and installx.FilePathExists(_dirPYSim)
	_installWinPy313 = not skipWinPy313

	local resourceIDs = {RES.SOFT1}
	local skipPrefixes = {}
	if _installWinPy313 then
		table.insert(resourceIDs, RES.SOFT2)
	else
		table.insert(skipPrefixes, "WinPy313")
		installx.LogPrint("Skip WinPy313.7z, shared service is running and directory already exists: " .. _dirWinPy313)
	end
	if skipCommon then
		table.insert(skipPrefixes, "Common")
		installx.LogPrint("Skip Common entries, TaijiMPC6 host service is running and directory already exists: " .. _dirCommon)
	end
	if skipDataClient then
		table.insert(skipPrefixes, "TaiJiDataClient")
		installx.LogPrint("Skip TaiJiDataClient entries, TaiJiDataCollector service is running: " .. _dirDataClient)
	end
	if skipPYSim then
		table.insert(skipPrefixes, "TaiJiPYSim")
		installx.LogPrint("Skip TaiJiPYSim entries, TaiJiOPCSim service is running: " .. _dirPYSim)
	end
	if installx.FilePathExists(_dirCompany .. "\\HostVM5\\keelhost.xml")
		or installx.FilePathExists(_dirCompany .. "\\HostVM5\\hostvm.xml") then
		-- Keep existing site keelhost.xml or give PostSetup a chance to migrate legacy hostvm.xml
		-- before Win32.7z's bundled HostVM5\keelhost.xml overwrites it.
		table.insert(skipPrefixes, "HostVM5\\keelhost.xml")
		installx.LogPrint("Preserve existing/legacy HostVM5 config during extraction")
	end
	if _installTaiJiDataSvc then
		installx.LogPrint("Include Resource ID " .. RES.SOFT3 .. " (TaiJiDataSvc.7z)...")
		table.insert(resourceIDs, RES.SOFT3)
	else
		table.insert(skipPrefixes, "TaiJiDataSvc")
		installx.LogPrint("Skip TaiJiDataSvc.7z, directory already exists: " .. _dirTaiJiDataSvc)
		installx.LogPrint("Skip TaiJiDataSvc entries from bundled archives as well")
	end

	installx.LogPrint("Unzip selected resources in one pass...")
	installx.FilePathUnzip(resourceIDs, _dirCompany, #skipPrefixes > 0 and skipPrefixes or nil)
end

-- OPC core components come in two Graybox packages, one per bitness, and each carries what the
-- other lacks:
--   x86: OpcEnum.exe (the OPC server browser, which only exists as 32-bit) and the 32-bit
--        proxy/stubs. Needed by the 32-bit DA servers TaiJiOPCSim and TaiJiPYSim\opcserver_win_i386,
--        and by every client that browses servers through OpcEnum.
--   x64: the 64-bit proxy/stubs only. Needed by HostVM's DA client (libidh, x64) to talk to DA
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

function InstallOpcCoreComponents()
    local opcDir = _dirCompany .. "\\Common\\opc\\"
    if OpcProxiesUsable("WOW6432Node\\") and OpcEnumUsable() then
        installx.LogPrint("Skip OPC core components x86, already registered")
    else
        installx.ProcessExecute("\"" .. opcDir .. "GBDA_Install_Prereq_x86.msi\" /quiet")
    end
    if OpcProxiesUsable("") then
        installx.LogPrint("Skip OPC core components x64, already registered")
    else
        installx.ProcessExecute("\"" .. opcDir .. "GBDA_Install_Prereq_x64.msi\" /quiet")
    end
end

-- TaiJi.OPC.Sim, the 32-bit DA server TaiJiOPCSim.exe. Its CLSID is in the 32-bit registry view;
-- AppID keys are shared by both views, so they are written without WOW6432Node.
local TAIJIOPCSIM_CLSID = "{A48A6241-A024-4F99-B105-5DF8CCEA66BA}"

-- Registers TaiJiOPCSim.exe and runs it as the Interactive User. With the default DCOM identity (the
-- launching user) HostVM, a SYSTEM service, gets its own TaiJiOPCSim.exe in session 0 that desktop
-- OPC tools cannot see; as the Interactive User every client shares the one in the console session.
-- The flip side: with nobody logged on, activation fails. Skipped when TaiJiOPCSim is not installed,
-- so no COM keys point at a missing exe. UnInstall.lua deletes the same keys.
function RegisterTaiJiOPCSim()
    local exe = _dirCompany .. "\\TaiJiOPCSim\\bin\\TaiJiOPCSim.exe"
    if not installx.FilePathExists(exe) then
        installx.LogPrint("Skip TaiJiOPCSim registration, not installed: " .. exe)
        return
    end
    installx.ProcessExecute("\"" .. exe .. "\" -RegServer", false, 10)

    -- After -RegServer, which writes the CLSID key but no AppID.
    local HKLM = HRootKey.HKEY_LOCAL_MACHINE
    local clsidKey = "SOFTWARE\\Classes\\WOW6432Node\\CLSID\\" .. TAIJIOPCSIM_CLSID
    local appIdKey = "SOFTWARE\\Classes\\AppID\\" .. TAIJIOPCSIM_CLSID
    installx.RegSetValue(HKLM, clsidKey .. "\\Implemented Categories", "", "")
    installx.RegSetValue(HKLM, clsidKey .. "\\Implemented Categories\\{63D5F430-CFE4-11d1-B2C8-0060083BA1FB}", "", "")
    installx.RegSetValue(HKLM, clsidKey .. "\\Implemented Categories\\{63D5F432-CFE4-11d1-B2C8-0060083BA1FB}", "", "")
    installx.RegSetValue(HKLM, clsidKey, "AppID", TAIJIOPCSIM_CLSID)
    installx.RegSetValue(HKLM, appIdKey, "", "TaiJiOPCSim")
    installx.RegSetValue(HKLM, appIdKey, "RunAs", "Interactive User")
    installx.RegSetValue(HKLM, "SOFTWARE\\Classes\\AppID\\TaiJiOPCSim.exe", "AppID", TAIJIOPCSIM_CLSID)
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

-- Runs haspdinst unless the installed run-time is already HASP_RUNTIME_VERSION or newer. Treating an
-- unreadable version as too old is safe: haspdinst itself does not downgrade a newer run-time.
function InstallHaspRuntime()
    local installed = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, "SOFTWARE\\Aladdin Knowledge Systems\\HASP\\Driver\\Installer", "DrvPkgVersion")
    if not VersionOlderThan(installed, HASP_RUNTIME_VERSION) then
        installx.LogPrint("Skip Sentinel run-time, " .. installed .. " already installed")
        return
    end
    installx.ProcessExecute("\"" .. _dirCompany .. "\\Common\\hasp\\haspdinst.exe\" -install -nomsg")
end

-- The x64 VC++ runtime this machine has, as "major.minor.build", or nil when it has none or the
-- version cannot be read.
local VC_RUNTIME_KEY = "SOFTWARE\\Microsoft\\VisualStudio\\14.0\\VC\\Runtimes\\x64"
function InstalledVcRuntime()
    local function value(name)
        return tonumber(installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, VC_RUNTIME_KEY, name))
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
-- than 14.40 the programs fail to start (0xc0000142): HostVM's and TaiJiMPC6's DLLs lock a
-- std::mutex while loading, which such a runtime cannot do. vc_redist itself does not downgrade a
-- newer runtime.
-- Returns false, after telling the user, when the runtime is still too old afterwards: neither the
-- clients nor HostVM would start.
function InstallVcRuntime()
    -- The registry keeps three fields, the redist's file version four.
    local required = VC_REDIST_VERSION:match("^(%d+%.%d+%.%d+)") or VC_REDIST_VERSION
    local installed = InstalledVcRuntime()
    if installed ~= nil and not VersionOlderThan(installed, required) then
        installx.LogPrint("Skip VC++ runtime, " .. installed .. " already installed")
        return true
    end
    local redist = _dirCompany .. "\\Common\\vcredist\\vc_redist.x64.exe"
    installx.LogPrint("Install VC++ runtime " .. VC_REDIST_VERSION .. ", installed " .. tostring(installed))
    installx.ProcessExecute("\"" .. redist .. "\" /install /quiet /norestart", true, 300)
    installed = InstalledVcRuntime()
    if installed == nil or VersionOlderThan(installed, required) then
        ErrorHint(string.format(_strResource.VC_RUNTIME_OLD, installed or _strResource.VC_RUNTIME_NONE,
                                required, redist))
        return false
    end
    return true
end

-- Prepares HostVM5\ for KeelHost.exe:
--   1. When upgrading an older HostVM5 site (HostVM5\hostvm.xml exists and HostVM5\keelhost.xml
--      does not), migrates hostvm.xml -> keelhost.xml to preserve site edits; if neither exists
--      yet, seeds keelhost.xml from keelhost.default.xml when present.
--   2. Migrates any *.xml fragments from HostVM5\hostvm.d\ into HostVM5\keelhost.d\ without
--      overwriting existing files.
--   3. Removes legacy HostVM5 binaries/configs (HostVM.exe, hostctrl.exe, hostvm.xml,
--      hostvm.default.xml, hostvm.d) so KeelHost.exe never refuses to start.
local HOSTVM5_LEGACY_ENTRIES = {
    "HostVM.exe",
    "hostctrl.exe",
    "hostvm.xml",
    "hostvm.default.xml",
    "hostvm.d",
}

function PrepareHostVM5Config()
    local dir = _dirCompany .. "\\HostVM5"
    local siteConfig = dir .. "\\keelhost.xml"
    local defaultConfig = dir .. "\\keelhost.default.xml"
    local legacyConfig = dir .. "\\hostvm.xml"
    local legacyFragmentDir = dir .. "\\hostvm.d"
    local fragmentDir = dir .. "\\keelhost.d"

    if not installx.FilePathExists(siteConfig) then
        if installx.FilePathExists(legacyConfig) then
            if not installx.FilePathCopy(legacyConfig, siteConfig, true) then
                ErrorHint(_strResource.HOSTVM5_CONFIG_FAILED .. siteConfig)
                return false
            end
            installx.LogPrint("Migrated legacy HostVM5 config: " .. legacyConfig .. " -> " .. siteConfig)
        elseif installx.FilePathExists(defaultConfig) then
            if not installx.FilePathCopy(defaultConfig, siteConfig, true) then
                ErrorHint(_strResource.HOSTVM5_CONFIG_FAILED .. siteConfig)
                return false
            end
            installx.LogPrint("Created HostVM5 config from " .. defaultConfig)
        end
    end

    if installx.FilePathExists(legacyFragmentDir) then
        local legacyFiles = installx.FilePathListFiles(legacyFragmentDir)
        if legacyFiles == nil then
            ErrorHint(_strResource.HOSTVM5_CONFIG_FAILED .. legacyFragmentDir)
            return false
        end
        table.sort(legacyFiles)
        for _, name in ipairs(legacyFiles) do
            if name:lower():match("%.xml$") then
                if not installx.FilePathExists(fragmentDir) then
                    installx.FilePathMkdir(fragmentDir)
                end
                local dst = fragmentDir .. "\\" .. name
                if not installx.FilePathExists(dst) then
                    local ok, copyErr = installx.FilePathCopy(legacyFragmentDir .. "\\" .. name, dst, true)
                    if not ok and copyErr ~= 80 and copyErr ~= 183 then
                        ErrorHint(_strResource.HOSTVM5_CONFIG_FAILED .. dst)
                        return false
                    end
                    if ok then
                        installx.LogPrint("Migrated legacy HostVM5 fragment: " .. dst)
                    end
                end
            end
        end
    end

    for _, entry in ipairs(HOSTVM5_LEGACY_ENTRIES) do
        local path = dir .. "\\" .. entry
        if installx.FilePathExists(path) then
            if not installx.FilePathDelete(path) then
                ErrorHint(_strResource.HOSTVM5_STALE_FAILED .. path)
                return false
            end
            installx.LogPrint("Removed legacy HostVM5 entry: " .. path)
        end
    end
    return true
end

function PostSetup()

	local percent = 94
	installx.DuiProgress("installprogress", percent, _strResource.LOADING  .. " " .. percent .. "%" )
    if not InstallVcRuntime() then
        return false
    end

    if not PrepareHostVM5Config() then
        return false
    end

	local percent = 95
	installx.DuiProgress("installprogress", percent, _strResource.LOADING  .. " " .. percent .. "%" )
    InstallOpcCoreComponents()

	local percent = 96
	installx.DuiProgress("installprogress", percent, _strResource.LOADING  .. " " .. percent .. "%" )

    RegisterTaiJiOPCSim()

    InstallHaspRuntime()

	-- Do not run HostVM5\install_python_env.bat: the bundled script targets the removed WinPy312
	-- directory and ends with pause (leaving a visible cmd window open). watchdog 6.0.0 is
	-- already bundled in WinPy313, and PythonEnv is written directly to the registry below.
	if _installTaiJiDataSvc then
		RunBatchFile(_dirCompany .. "\\TaiJiDataSvc\\install_TaiJiDataSvc.bat", 30)
	else
		installx.LogPrint("Skip install_TaiJiDataSvc.bat, TaiJiDataSvc already exists")
	end
	RunBatchFile(_dirCompany .. "\\TaiJiDataClient\\install_TaiJiDataClient.bat", 30)
	if installx.ServiceState("TaiJiOPCSim") == nil then
		RunBatchFile(_dirCompany .. "\\TaijiPYSim\\install_taijiopcsim.bat", 30)
	else
		installx.LogPrint("Skip install_taijiopcsim.bat, TaiJiOPCSim service already exists")
	end

	local percent = 97
	installx.DuiProgress("installprogress", percent, _strResource.LOADING  .. " " .. percent .. "%" )

    local pythonDir = _dirCompany .. "\\WinPy313\\python"
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl", "InstallPath", _dirCompany)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl\\TaiJiMPC5", "APPPath", _dirExeFullPath)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl\\TaiJiMPC5", "Version", _VERSION)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl\\PythonEnv", "InstallPath", pythonDir)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl\\PythonEnv", "PythonPath", pythonDir)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl\\PythonEnv", "Version", "3.13")

	installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node\\TaijiControl", "InstallPath", _dirCompany)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node\\TaijiControl\\TaiJiMPC5", "APPPath", _dirExeFullPath)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node\\TaijiControl\\TaiJiMPC5", "Version", _VERSION)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node\\TaijiControl\\PythonEnv", "InstallPath", pythonDir)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node\\TaijiControl\\PythonEnv", "PythonPath", pythonDir)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node\\TaijiControl\\PythonEnv", "Version", "3.13")

    local desktopDir = installx.FilePathGetSpecialLocation(CSIDL.COMMON_DESKTOPDIRECTORY)
    installx.FilePathCreateShortCut(desktopDir .. "\\TaiJiMPC5.lnk", _dirExeFullPath, _dirExeHomeDir, "TaiJiMPC5")
    -- TaiJiMPC5 封版包不带 TaiJiMPC6 客户端，exe 不在就不建它的快捷方式。
    local hasExe6 = installx.FilePathExists(_dirExe6FullPath)
    if hasExe6 then
        installx.FilePathCreateShortCut(desktopDir .. "\\TaiJiMPC6.lnk", _dirExe6FullPath, _dirExe6HomeDir, "TaiJiMPC6")
    else
        installx.LogPrint("Skip TaiJiMPC6 shortcuts, not found: " .. _dirExe6FullPath)
    end

    local startMenuDir = installx.FilePathGetSpecialLocation(CSIDL.COMMON_STARTMENU)
    installx.FilePathMkdir(startMenuDir .. "\\Programs\\TaijiControl")
    installx.FilePathCreateShortCut(startMenuDir .. "\\Programs\\TaijiControl\\TaiJiMPC5.lnk", _dirExeFullPath, _dirExeHomeDir, "TaiJiMPC5")
    if hasExe6 then
        installx.FilePathCreateShortCut(startMenuDir .. "\\Programs\\TaijiControl\\TaiJiMPC6.lnk", _dirExe6FullPath, _dirExe6HomeDir, "TaiJiMPC6")
    end

	local percent = 98
	installx.DuiProgress("installprogress", percent, _strResource.LOADING  .. " " .. percent .. "%" )
	local hostvm5Exe = _dirCompany .. "\\HostVM5\\KeelHost.exe"
	local regExe = ServiceExecutable("HostVM5")
	if regExe == nil then
		installx.ProcessExecute("\"" .. hostvm5Exe .. "\" service install HostVM5")
		installx.ProcessExecute("\"" .. hostvm5Exe .. "\" service start HostVM5")
	elseif HostVM5ServiceIsOurs() then
		if not SamePath(regExe, hostvm5Exe) then
			installx.ProcessExecute("\"" .. hostvm5Exe .. "\" service remove HostVM5")
			installx.ProcessExecute("\"" .. hostvm5Exe .. "\" service install HostVM5")
		end
		installx.ProcessExecute("\"" .. hostvm5Exe .. "\" service start HostVM5")
	else
		installx.LogPrint("Skip HostVM5 service registration: belongs to another installation (" .. regExe .. ")")
	end

	local percent = 99
	installx.DuiProgress("installprogress", percent, _strResource.LOADING  .. " " .. percent .. "%" )

    -- The first RegSetValue below creates the TaiJiMPC5 key.
    local UNINST_KEY = "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\TaiJiMPC5"
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, UNINST_KEY, "DisplayIcon", _dirExeFullPath)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, UNINST_KEY, "DisplayName", "Tai-Ji MPC5")
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, UNINST_KEY, "DisplayVersion", _VERSION)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, UNINST_KEY, "Publisher", "Tai-Ji Soft")
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, UNINST_KEY, "UninstallString", _dirCompany .. "\\TaiJiMPC5\\UnInstall.exe")

	local percent = 100
	installx.DuiProgress("installprogress", percent, _strResource.LOADING  .. " " .. percent .. "%" )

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
        local currentRun = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run", "TaijiMPC")
        if currentRun == nil or SamePath(currentRun, _dirExeFullPath) then
            installx.RegDeleteValue(HRootKey.HKEY_LOCAL_MACHINE, "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run", "TaijiMPC")
        end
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
    end
end
