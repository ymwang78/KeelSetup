-- HRootKey, CSIDL, RunBatchFile, ErrorHint are provided by the framework base library.

-- Resource ID constants (mirrors resource.h)
local RES = {
    LICENSE  = 133,  -- IDR_REGCONTENT1
    SOFT1    = 134,  -- IDR_INSTALLSOFT1 (Win32.7z)
    SOFT2    = 139,  -- IDR_INSTALLSOFT2 (WinPy313.7z)
    SOFT3    = 140,  -- IDR_INSTALLSOFT3 (TaiJiDataSvc.7z)
    BACKGROUND = 138, -- IDB_RES_BACKGROUND
}

local _VERSION = "5.3.43.37"
-- apps/TaiJiMPC5/build_package.py writes the file version of the Common\vcredist\vc_redist.x64.exe it
-- packs here at build time and restores it afterwards: the programs need at least the VC++ runtime of
-- the toolset that built them, which is the one bundled.
local VC_REDIST_VERSION = "14.52.37029.0"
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
	MPC5_PYTHON_MISSING = "缺少 MPC5 专用 Python 文件: ",
	HOSTVM5_CONFIG_FAILED = "无法迁移或生成 TaijiHost5 配置文件: ",
	HOSTVM5_STALE_FAILED = "无法删除旧版本留下的 TaijiHost5 文件: ",
	HOSTVM5_SERVICE_FAILED = "TaijiHost5 服务配置未生效（当前指向 %s，期望 %s），请检查服务管理器是否占用并重试",
	WINPY_MISSING_RUNTIME = "共享 WinPy313 正在使用，缺少 python313.dll。请先修复 Python 3.13 运行环境。",
	VC_RUNTIME_OLD = "VC++ 运行库升级失败：当前版本 %s，本程序需要 %s 或更新的版本，否则泰极MPC 和 TaijiHost5 无法启动。请重启计算机后以管理员身份运行 %s",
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
	MPC5_PYTHON_MISSING = "Missing MPC5 private Python file: ",
	HOSTVM5_CONFIG_FAILED = "Failed to migrate or create the TaijiHost5 config: ",
	HOSTVM5_STALE_FAILED = "Failed to delete a legacy TaijiHost5 file: ",
	HOSTVM5_SERVICE_FAILED = "TaijiHost5 service configuration did not take effect (current %s, expected %s). Close Services MMC or resolve the conflict and retry",
	WINPY_MISSING_RUNTIME = "Shared WinPy313 is in use but python313.dll is missing. Repair the Python 3.13 runtime first.",
	VC_RUNTIME_OLD = "Failed to update the VC++ runtime: it is %s, and Tai-Ji MPC and TaijiHost5 need %s or newer to start. Restart the computer and run %s as administrator",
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
    return ServiceActiveUnderDir("TaijiHost6", "TaijiHost6")
        or ServiceActiveUnderDir("KeelHost", "KeelHost")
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
    installx.ProcessStopAtPath(_dirCompany .. "\\TaiJiOPCSim\\bin\\TaiJiOPCSim.exe")

	installx.LogPrint("Stop TaiJiMPC5 client: " .. _dirExeFullPath)
    installx.ProcessStopAtPath(_dirExeFullPath)

	local hostvm5Keel = _dirCompany .. "\\HostVM5\\KeelHost.exe"
	local hostvm5Legacy = _dirCompany .. "\\HostVM5\\HostVM.exe"
	local regExe = ServiceExecutable("HostVM5")
	if regExe ~= nil then
		if HostVM5ServiceIsOurs() then
			-- Keep the old registration until the replacement has started.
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
			else
				local state = installx.ServiceState("HostVM5")
				if state ~= nil and state ~= "stopped" then
					installx.ProcessExecute("net.exe stop HostVM5", true, 30)
				end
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

local pausedHost5
function OnInstallAborted()
    local paused = pausedHost5
    if not paused then return end
    local key = "SYSTEM\\CurrentControlSet\\Services\\" .. paused.name
    if installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, key, "ImagePath") == paused.image
        and installx.ServiceState(paused.name) == "stopped" then
        local other = installx.ServiceState(paused.name == "HostVM5" and "TaijiHost5" or "HostVM5")
        if not other or other == "stopped" then
            installx.ProcessExecute("net.exe start " .. paused.name, true, 60)
            if installx.ServiceState(paused.name) ~= "running" then
                ErrorHint(_strResource.HOSTVM5_CONFIG_FAILED .. paused.image)
                return
            end
        end
    end
    pausedHost5 = nil
end

local function FailStartSetup(msg)
    installx.LogPrint(msg)
    ErrorHint(msg)
    if installx.SysGetArg and installx.SysGetArg("s") and installx.SetupFailed then
        installx.SetupFailed(msg)
    end
    return false
end

local function StartHostSetup()

	installx.LogPrint("Require Admin Promote ...")
    isAdmin = installx.RunAsAdmin()

	-- HostVM5 carries its own adapter, protocol and algorithm in Win32.7z.
	-- Check the shared runtime before touching processes, without requiring pykeelhost.
	local _dirTaiJiDataSvc = _dirCompany .. "\\TaiJiDataSvc"
	local hostvm6Running = IsTaijiMPC6HostVMRunning()
    local collector = DataCollectorState(_dirCompany)
    if collector == "conflict" then
        return FailStartSetup("TaiJiDataCollector: incompatible or unreadable service registration")
    end
    local dataCollectorRunning = collector == "running"
	local pySimRunning = ServiceActiveUnderDir("TaiJiOPCSim", "TaiJiPYSim")
	local _dirWinPy313 = _dirCompany .. "\\WinPy313"
	local _dirCommon = _dirCompany .. "\\Common"
	local _dirDataClient = _dirCompany .. "\\TaiJiDataClient"
	local _dirPYSim = _dirCompany .. "\\TaiJiPYSim"
	local skipWinPy313 = (hostvm6Running or dataCollectorRunning) and installx.FilePathExists(_dirWinPy313)
	if skipWinPy313 then
		local runtime = _dirWinPy313 .. "\\python\\python313.dll"
		if not installx.FilePathExists(runtime) then
			return FailStartSetup(_strResource.WINPY_MISSING_RUNTIME)
		end
	end

	installx.LogPrint("CheckDiskSpace ...")
    if ( not CheckDiskSpace() ) then 
        if installx.SysGetArg and installx.SysGetArg("s") and installx.SetupFailed then
            installx.SetupFailed(_strResource.SPACE_HINT)
        end
        return false
    end

    local current = _dirCompany .. "\\TaijiHost5\\TaijiHost.exe"
    local registered = ServiceExecutable("TaijiHost5")
    if (registered or installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE,
            "SYSTEM\\CurrentControlSet\\Services\\TaijiHost5", "") ~= nil) and not SamePath(registered, current) then
        return FailStartSetup(string.format(_strResource.HOSTVM5_SERVICE_FAILED, tostring(registered), current))
    end
    local skipDataClient = dataCollectorRunning and installx.FilePathExists(_dirDataClient)
    local skipPYSim = pySimRunning and installx.FilePathExists(_dirPYSim)
    local skipCommon = hostvm6Running and installx.FilePathExists(_dirCommon)
    -- Before the first FilePathSecure, which would create a missing root hardened.
    local own = {"Common", "WinPy313", "Tools", "TaiJiMPC5"}
    local rootOk, problem, code = PrepareInstallRoot(_dirCompany, own)
    if not rootOk then
        return FailStartSetup(_strResource.MKDIR_FAILED .. tostring(problem) .. " (" .. tostring(code) .. ")")
    end
    -- What TaijiHost5 loads and runs as SYSTEM: secured on every run, its content checked.
    rootOk, problem, code = installx.FilePathSecure(_dirCompany .. "\\TaiJiMPC5_Projects", true)
    if not rootOk then
        return FailStartSetup(_strResource.MKDIR_FAILED .. tostring(problem) .. " (" .. tostring(code) .. ")")
    end
    if not installx.FilePathSecure(_dirCompany .. "\\TaijiHost5", true, {"keelhost.d", "hostvm.d"}) then
        return FailStartSetup(_strResource.HOSTVM5_CONFIG_FAILED .. current)
    end
    local old, new = _dirCompany .. "\\HostVM5", _dirCompany .. "\\TaijiHost5"
    local migrating = installx.FilePathExists(old) and not installx.FilePathExists(current)
    if migrating and not installx.FilePathSecure(old, true, {"keelhost.d", "hostvm.d"}) then
        return FailStartSetup(_strResource.HOSTVM5_CONFIG_FAILED .. old)
    end
    -- Even an empty hostvm.d prevents KeelHost from starting.
    if not installx.FilePathSecure(new .. "\\keelhost.d", false)
        or (migrating and installx.FilePathExists(old .. "\\hostvm.d")
            and not installx.FilePathSecure(new .. "\\hostvm.d", false)) then
        return FailStartSetup(_strResource.HOSTVM5_CONFIG_FAILED .. new)
    end
    _installTaiJiDataSvc = not DataServiceInstalled(_dirCompany)
    local filled = {}
    if not skipDataClient then table.insert(filled, "TaiJiDataClient") end
    if not skipPYSim then table.insert(filled, "TaiJiPYSim") end
    local vendorOk, vendorProblem, vendorCode = PrepareVendorDirectories(_dirCompany, filled)
    if vendorOk then
        vendorOk, vendorProblem, vendorCode = PrepareDataServiceDirectory(_dirCompany)
    end
    if not vendorOk then
        return FailStartSetup(_strResource.MKDIR_FAILED .. tostring(vendorProblem) .. " (" .. tostring(vendorCode) .. ")")
    end
    RestoreVendorDirectories(_dirCompany)
    OpenProjectsDirectory(_dirCompany, true)
    -- Fail closed on any refusal (reparse point, file blocking dir, access/sharing violation, or
    -- nested link inside TaiJiOPCSim) before stopping services or extracting Win32.7z into it.
    local opcSimOk, opcSimProblem, opcSimCode = OpenOpcSimDirectory(_dirCompany, true)
    if not opcSimOk then
        return FailStartSetup(_strResource.MKDIR_FAILED .. tostring(opcSimProblem) .. " (" .. tostring(opcSimCode) .. ")")
    end
    pausedHost5 = nil
    local name = registered and installx.ServiceState("TaijiHost5") == "running" and "TaijiHost5"
        or (HostVM5ServiceIsOurs() and installx.ServiceState("HostVM5") == "running" and "HostVM5")
    if name then
        pausedHost5 = {name = name, image = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE,
            "SYSTEM\\CurrentControlSet\\Services\\" .. name, "ImagePath")}
    end
    if registered then
        installx.ProcessExecute("net.exe stop TaijiHost5", true, 60)
        if installx.ServiceState("TaijiHost5") ~= "stopped" then
            return FailStartSetup(_strResource.HOSTVM5_CONFIG_FAILED .. current)
        end
    end
    installx.ProcessStopAtPath(current)
    KillProcesses()
    if migrating then
        if not CopyHostSite(old, new) then
            return FailStartSetup(_strResource.HOSTVM5_CONFIG_FAILED .. old)
        end
    end

    CustomLayeroutHide()
    installx.DuiVisible("custombtn", false)
    installx.DuiVisible("errortiplab", false)

    installx.DuiEnable("closebtn", false)
    installx.DuiVisible("starinstallbtn", false)
    installx.DuiVisible("sureportlayout", false)
    installx.DuiVisible("installprogress", true)

	_installWinPy313 = not skipWinPy313

	-- The package carries only keelhost.default.xml. Existing site configuration wins.
	local resourceIDs = {RES.SOFT1}
	local skipPrefixes = {}
	if _installWinPy313 then
		table.insert(resourceIDs, RES.SOFT2)
	else
		table.insert(skipPrefixes, "WinPy313")
		installx.LogPrint("Skip WinPy313.7z, shared service is running and directory already exists: " .. _dirWinPy313)
	end
	if skipCommon then
        -- Preserve the loaded shared DLLs but refresh both runtime installers on upgrade.
        for _, name in ipairs({"hasp", "Ident32", "lib", "opc", "icu"}) do
            table.insert(skipPrefixes, "Common\\" .. name)
        end
	end
    if not skipDataClient and installx.FilePathExists(_dirDataClient .. "\\config.ini") then
        table.insert(skipPrefixes, "TaiJiDataClient\\config.ini")
    end
    -- The client's settings, changed by hand or by the client itself; the packaged file is for a
    -- first install. FinishHostSetup makes the one change an old file needs.
    if installx.FilePathExists(_dirExeHomeDir .. "\\TaiJiMPC.ini") then
        table.insert(skipPrefixes, "TaiJiMPC5\\TaiJiMPC.ini")
        installx.LogPrint("Keep the existing TaiJiMPC5\\TaiJiMPC.ini")
    end
	if skipDataClient then
		table.insert(skipPrefixes, "TaiJiDataClient")
		installx.LogPrint("Skip TaiJiDataClient entries, TaiJiDataCollector service is running: " .. _dirDataClient)
	end
	if skipPYSim then
		table.insert(skipPrefixes, "TaiJiPYSim")
		installx.LogPrint("Skip TaiJiPYSim entries, TaiJiOPCSim service is running: " .. _dirPYSim)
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

-- Registers TaiJiOPCSim.exe directly via registry keys (matching its ATL REGISTRY resource 202
-- plus DCOM Interactive User identity) instead of executing TaiJiOPCSim.exe -RegServer elevated:
-- TaiJiOPCSim\ is Users-writable so running binaries from it as Administrator would be a local
-- privilege escalation vector (and -RegServer also pops a modal MessageBox). With the default DCOM
-- identity (the launching user) HostVM, a SYSTEM service, gets its own TaiJiOPCSim.exe in session 0
-- that desktop OPC tools cannot see; as the Interactive User every client shares the one in the
-- console session. The flip side: with nobody logged on, activation fails. Skipped when TaiJiOPCSim
-- is not installed, so no COM keys point at a missing exe. UnInstall.lua deletes the same keys.
function RegisterTaiJiOPCSim()
    local exe = _dirCompany .. "\\TaiJiOPCSim\\bin\\TaiJiOPCSim.exe"
    if not installx.FilePathExists(exe) then
        installx.LogPrint("Skip TaiJiOPCSim registration, not installed: " .. exe)
        return
    end

    local HKLM = HRootKey.HKEY_LOCAL_MACHINE
    local progIdKey = "SOFTWARE\\Classes\\TaiJi.OPC.Sim"
    local clsidKey = "SOFTWARE\\Classes\\WOW6432Node\\CLSID\\" .. TAIJIOPCSIM_CLSID
    local appIdKey = "SOFTWARE\\Classes\\AppID\\" .. TAIJIOPCSIM_CLSID
    installx.RegSetValue(HKLM, progIdKey, "", "TaiJi OPCServerSim")
    installx.RegSetValue(HKLM, progIdKey .. "\\CLSID", "", TAIJIOPCSIM_CLSID)
    installx.RegSetValue(HKLM, progIdKey .. "\\OPC", "", "OPC")
    installx.RegSetValue(HKLM, clsidKey, "", "TaiJi OPCServerSim")
    installx.RegSetValue(HKLM, clsidKey .. "\\ProgID", "", "TaiJi.OPC.Sim")
    installx.RegSetValue(HKLM, clsidKey .. "\\LocalServer32", "", '"' .. exe .. '"')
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
-- than 14.40 the programs fail to start (0xc0000142): HostVM's and TaiJiMPC6's DLLs lock a
-- std::mutex while loading, which such a runtime cannot do. vc_redist itself does not downgrade a
-- newer runtime.
-- Returns false, after telling the user, when the runtime is still too old afterwards: neither the
-- clients nor HostVM would start.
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
            installx.LogPrint("Backed up legacy HostVM5 entry: " .. path .. " -> " .. candidate)
            return true
        end
        installx.LogPrint("Failed to move legacy HostVM5 entry " .. path .. " -> " .. candidate .. ": ", moveErr)
        return false
    end
    installx.FilePathCopy(path, candidate, true)
    return installx.FilePathDelete(path) == true
end

-- Legacy files in HostVM5\ (binaries, old VC CRT DLLs, obsolete scripts, stale libraries) that
-- earlier copytree-based Win32.7z packages shipped and the strict TaijiMPC5#95 whitelist removed.
-- App-local VC CRT DLLs (e.g. 14.40) would shadow System32's newer vc_redist runtime.
local HOSTVM5_LEGACY_DELETE_FILES = {
    "HostVM.exe",
    "hostctrl.exe",
    "hostvm.default.xml",
    "xds_client.dll",
    "openblas_xoptcon.dll",
    "install_python_env.bat",
    "uninstall_python_env.bat",
    "msvcp140.dll",
    "msvcp140_1.dll",
    "msvcp140_2.dll",
    "msvcp140_atomic_wait.dll",
    "msvcp140_codecvt_ids.dll",
    "vcruntime140.dll",
    "vcruntime140_1.dll",
    "vcruntime140_threads.dll",
    "concrt140.dll",
    "vcomp140.dll",
    "vccorlib140.dll",
}

local HOSTVM5_LEGACY_EXTRA_MODULES = {
    "TaijiMPC", "KeelBase", "FrontSensor", "ident", "coin", "fgw", "rto",
    "KeelSim", "KeelTrace", "KeelTask",
}

local function IsAppLocalVcCrtDll(name)
    local low = tostring(name or ""):lower()
    return low:match("^msvcp140.*%.dll$") ~= nil
        or low:match("^vcruntime140.*%.dll$") ~= nil
        or low == "concrt140.dll"
        or low == "vcomp140.dll"
        or low == "vccorlib140.dll"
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

-- Returns true (and reason) when another un-upgraded product or Python script under _dirCompany
-- still requires the legacy `pyhostvm` package in shared WinPy313.
local function HasLegacyPyHostVMConsumer()
    local legacyMpc6Dir = _dirCompany .. "\\HostVM"
    local legacyMpc6Exe = legacyMpc6Dir .. "\\HostVM.exe"
    if installx.FilePathExists(legacyMpc6Exe) then
        return true, "un-upgraded TaijiMPC6 binary " .. legacyMpc6Exe
    end
    local hostvmSvcExe = ServiceExecutable("HostVM")
    if hostvmSvcExe ~= nil and IsUnderDir(hostvmSvcExe, legacyMpc6Dir) then
        return true, "un-upgraded TaijiMPC6 service HostVM -> " .. hostvmSvcExe
    end
    if installx.FileReadText then
        for _, dir in ipairs({_dirCompany .. "\\TaijiHost6", _dirCompany .. "\\TaijiHost5", _dirCompany .. "\\KeelHost", _dirCompany .. "\\HostVM5"}) do
            if installx.FilePathExists(dir) then
                local files = installx.FilePathListFiles(dir)
                if files then
                    table.sort(files)
                    for _, name in ipairs(files) do
                        if name:lower():match("%.py$") then
                            local p = dir .. "\\" .. name
                            local body = installx.FileReadText(p)
                            if ScriptImportsPyHostVM(body) then
                                return true, "script " .. p .. " still imports pyhostvm"
                            end
                        end
                    end
                end
            end
        end
    end
    return false, nil
end

-- Removes legacy pyhostvm package and metadata (pyhostvm/, pyhostvm*.dist-info, pyhostvm*.egg-info,
-- pyhostvm.py, pyhostvm*.pth, pyhostvm*.egg-link) from shared WinPy313 site-packages ONLY when no
-- coexisting un-upgraded product or script still needs pyhostvm.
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
        if dirs then
            table.sort(dirs)
            for _, name in ipairs(dirs) do
                local lower = name:lower()
                if lower == "pyhostvm"
                   or lower:match("^pyhostvm[%._%-].*%.dist%-info$")
                   or lower:match("^pyhostvm[%._%-].*%.egg%-info$") then
                    addTarget(sitePkgs .. "\\" .. name)
                end
            end
        end
    end
    if installx.FilePathListFiles then
        local files = installx.FilePathListFiles(sitePkgs)
        if files then
            table.sort(files)
            for _, name in ipairs(files) do
                local lower = name:lower()
                if lower == "pyhostvm.py"
                   or lower:match("^pyhostvm.*%.pth$")
                   or lower:match("^pyhostvm.*%.egg%-link$") then
                    addTarget(sitePkgs .. "\\" .. name)
                end
            end
        end
    end
    if #targets == 0 then
        return true
    end
    local keep, reason = HasLegacyPyHostVMConsumer()
    if keep then
        installx.LogPrint("Keep legacy pyhostvm in shared WinPy313 (coexistence): " .. tostring(reason))
        return true
    end
    for _, path in ipairs(targets) do
        if not installx.FilePathDelete(path) then
            ErrorHint(_strResource.HOSTVM5_STALE_FAILED .. path)
            return false
        end
        installx.LogPrint("Removed legacy pyhostvm entry from WinPy313: " .. path)
    end
    return true
end

-- Prepares HostVM5\ for KeelHost.exe:
--   1. Ensures HostVM5\keelhost.xml exists (Win32.7z ships it as product config; seeds from
--      keelhost.default.xml if absent).
--   2. Backs up legacy HostVM5\hostvm.xml -> HostVM5\legacy-backup-hostvm.xml (so KeelHost.exe
--      never refuses to start while preserving operator history).
--   3. Migrates any *.xml fragments from HostVM5\hostvm.d\ into HostVM5\keelhost.d\ without
--      overwriting existing files, then moves HostVM5\hostvm.d\ to legacy-backup-hostvm.d.
--   4. Deletes all legacy HostVM5 binaries, app-local VC CRT DLLs, stale modules\py\zcepy.dll
--      (when HostVM5\zcepy.dll is present), extra module dirs under modules\ besides py, and
--      legacy pyhostvm inside WinPy313\ (when WinPy313 was upgraded).
function PrepareHostVM5Config()
    local dir = _dirCompany .. "\\TaijiHost5"
    local siteConfig = dir .. "\\keelhost.xml"
    local defaultConfig = dir .. "\\keelhost.default.xml"
    local legacyConfig = dir .. "\\hostvm.xml"
    local legacyFragmentDir = dir .. "\\hostvm.d"
    local fragmentDir = dir .. "\\keelhost.d"

    if not installx.FilePathExists(siteConfig) and installx.FilePathExists(defaultConfig) then
        local seed = installx.FilePathExists(legacyConfig) and legacyConfig or defaultConfig
        if not installx.FilePathCopy(seed, siteConfig, true) then
            ErrorHint(_strResource.HOSTVM5_CONFIG_FAILED .. siteConfig)
            return false
        end
        installx.LogPrint("Created HostVM5 config from " .. defaultConfig)
    end

    if installx.FilePathExists(legacyConfig) then
        if not MoveToLegacyBackup(legacyConfig, dir, "hostvm.xml") then
            ErrorHint(_strResource.HOSTVM5_STALE_FAILED .. legacyConfig)
            return false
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
        if not MoveToLegacyBackup(legacyFragmentDir, dir, "hostvm.d") then
            ErrorHint(_strResource.HOSTVM5_STALE_FAILED .. legacyFragmentDir)
            return false
        end
    end

    -- Delete known legacy binaries, scripts, libraries, and app-local VC CRT DLLs.
    local toDelete, seenDelete = {}, {}
    local function queueDelete(path)
        local key = NormalizePath(path):lower()
        if not seenDelete[key] then
            seenDelete[key] = true
            table.insert(toDelete, path)
        end
    end
    for _, entry in ipairs(HOSTVM5_LEGACY_DELETE_FILES) do
        queueDelete(dir .. "\\" .. entry)
    end
    if installx.FilePathExists(dir) then
        local rootFiles = installx.FilePathListFiles(dir)
        if rootFiles then
            for _, name in ipairs(rootFiles) do
                if IsAppLocalVcCrtDll(name) then
                    queueDelete(dir .. "\\" .. name)
                end
            end
        end
    end
    for _, path in ipairs(toDelete) do
        if installx.FilePathExists(path) then
            if not installx.FilePathDelete(path) then
                ErrorHint(_strResource.HOSTVM5_STALE_FAILED .. path)
                return false
            end
            installx.LogPrint("Removed legacy TaijiHost5 file: " .. path)
        end
    end

    -- Stale HostVM5\modules\py\zcepy.dll shadows HostVM5\zcepy.dll (KeelHost#81).
    local staleZcepy = dir .. "\\modules\\py\\zcepy.dll"
    if installx.FilePathExists(staleZcepy) and installx.FilePathExists(dir .. "\\zcepy.dll") then
        if not installx.FilePathDelete(staleZcepy) then
            ErrorHint(_strResource.HOSTVM5_STALE_FAILED .. staleZcepy)
            return false
        end
        installx.LogPrint("Removed stale HostVM5\\modules\\py\\zcepy.dll")
    end

    -- Only retire known product modules. Unknown modules belong to the site.
    local modulesDir = dir .. "\\modules"
    if installx.FilePathExists(modulesDir) then
        local extraMods = {}
        for _, name in ipairs(HOSTVM5_LEGACY_EXTRA_MODULES) do
            if installx.FilePathExists(modulesDir .. "\\" .. name) then
                table.insert(extraMods, name)
            end
        end
        for _, name in ipairs(extraMods) do
            local modPath = modulesDir .. "\\" .. name
            if installx.FilePathExists(modPath) then
                if not installx.FilePathDelete(modPath) then
                    ErrorHint(_strResource.HOSTVM5_STALE_FAILED .. modPath)
                    return false
                end
                installx.LogPrint("Removed extra legacy module from HostVM5: " .. modPath)
            end
        end
    end

    -- Clean leftover pyhostvm only when this run upgraded WinPy313 and no legacy consumer remains.
    if _installWinPy313 then
        if not CleanupLegacyPyHostVMInSitePackages() then
            return false
        end
    end

    return true
end

-- The shared interpreter may belong to a running MPC6. Never install into its
-- site-packages or rely on its version of pykeelhost when WinPy313 is skipped.
local function CheckMpc5Python()
    local host = _dirCompany .. "\\TaijiHost5\\"
    for _, name in ipairs({
        "start_tjmpc5.py",
        "mpc5_python\\tj010_0432_start.py",
        "mpc5_python\\tj010.ptl",
        "mpc5_python\\tj010_0432\\__init__.py",
        "mpc5_python\\tj010_0432\\tj007pyInterface\\Controller007.cp313-win_amd64.pyd",
    }) do
        if not installx.FilePathExists(host .. name) then
            local msg = _strResource.MPC5_PYTHON_MISSING .. host .. name
            installx.LogPrint(msg)
            ErrorHint(msg)
            return false
        end
    end
    return true
end

-- TaiJiMPC.exe runs as an ordinary user and writes these beside itself: its settings (recent
-- projects, language) and log\TaijiMPC-*.log. Only they are opened, after the archive has written
-- the .ini; in the directory itself users still cannot place a DLL.
local function AllowClientWrites()
    AllowClientWrite(_dirExeHomeDir .. "\\TaiJiMPC.ini", false)
    AllowClientWrite(_dirExeHomeDir .. "\\log", true)
end

-- Installers before TaijiHost5 shipped TaiJiMPC.ini with the host's port at 36001; TaijiHost5
-- listens on 22551. An ini kept from then would leave the client without its host, so that one
-- default is moved. Every other key the client reads has a default of its own when it is missing, and
-- a port or a remote host someone set stays. Only the value is replaced: the client writes the file
-- in the ANSI code page, so the rest is passed through as bytes. Lines are read as Windows' own
-- GetPrivateProfileInt reads them. Runs once TaijiHost5 is up: until then a failed setup may still
-- bring the old HostVM5 back, on the old port. Returns whether the file was replaced.
local function UpdateClientPort()
    local path = _dirExeHomeDir .. "\\TaiJiMPC.ini"
    local text, readError = installx.FileReadText(path)
    if type(text) ~= "string" then
        if readError ~= 2 then
            installx.LogPrint("WARNING: cannot read " .. path .. ", error " .. tostring(readError))
        end
        return false
    end
    if text:sub(1, 2) == "\255\254" then
        installx.LogPrint("WARNING: " .. path .. " is UTF-16, its [HostVM] Port is not checked")
        return false
    end
    local section, seen, host, port, from = false, false, nil, nil, nil
    for start, line in text:gmatch("()([^\r\n]+)") do
        if line:match("^%s*%[") then
            -- A "[" ends the section, closed or not; only the first section of a name counts.
            local name = line:match("^%s*%[%s*([^%]]-)%s*%]")
            section = name ~= nil and name:lower() == "hostvm" and not seen
            seen = seen or section
        elseif section then
            local key, at, value = line:match("^%s*([^=]-)%s*=%s*()(.-)%s*$")
            key = key and key:lower()
            local quoted = value and value:match("^([\"']).*%1$") ~= nil
            if key == "host" and not host then
                host = (quoted and value:sub(2, -2) or value):lower()
            elseif key == "port" and not port then
                port = value
                -- The number may be quoted, signed, zero-padded and followed by anything.
                local digits = value:match(quoted and "^.%s*%+?0*()36001%f[%D]" or "^%+?0*()36001%f[%D]")
                from = digits and start + at - 1 + digits - 1
            end
        end
    end
    if not from or (host and host ~= "" and host ~= "127.0.0.1" and host ~= "localhost") then
        return false
    end
    local ok, code = installx.FileWriteText(path, text:sub(1, from - 1) .. "22551" .. text:sub(from + 5))
    installx.LogPrint(ok and "TaiJiMPC5\\TaiJiMPC.ini: [HostVM] Port 36001 -> 22551 (TaijiHost5)"
                      or "WARNING: cannot update [HostVM] Port in " .. path .. ", error " .. tostring(code))
    return ok == true
end

local function FinishHostSetup()
    AllowClientWrites()
    AllowDataClientWrites(_dirCompany)
    OpenOpcSimDirectory(_dirCompany)
    if not _installWinPy313 and not CheckMpc5Python() then
        return false
    end

	local percent = 94
	installx.DuiProgress("installprogress", percent, _strResource.LOADING  .. " " .. percent .. "%" )
    if not InstallVcRuntime() or not InstallVcRuntime("x86") then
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
    if _installWinPy313 then
        installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl\\PythonEnv", "InstallPath", pythonDir)
        installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl\\PythonEnv", "PythonPath", pythonDir)
        installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\TaijiControl\\PythonEnv", "Version", "3.13")
    end

	installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node\\TaijiControl", "InstallPath", _dirCompany)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node\\TaijiControl\\TaiJiMPC5", "APPPath", _dirExeFullPath)
    installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node\\TaijiControl\\TaiJiMPC5", "Version", _VERSION)
    if _installWinPy313 then
        installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node\\TaijiControl\\PythonEnv", "InstallPath", pythonDir)
        installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node\\TaijiControl\\PythonEnv", "PythonPath", pythonDir)
        installx.RegSetValue(HRootKey.HKEY_LOCAL_MACHINE, "Software\\WOW6432Node\\TaijiControl\\PythonEnv", "Version", "3.13")
    end

    -- Register only after PythonEnv is available. Keep existing owned services as found.
    local collector = DataCollectorState(_dirCompany)
    if collector == "conflict" or (collector == "absent" and not RunDataCollectorBatch(_dirCompany, false)) then
        ErrorHint("TaiJiDataCollector: installation or startup verification failed")
        return false
    end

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
    local exe = _dirCompany .. "\\TaijiHost5\\TaijiHost.exe"
    local function hostFailure()
        ErrorHint(string.format(_strResource.HOSTVM5_SERVICE_FAILED, tostring(ServiceExecutable("TaijiHost5")), exe))
        return false
    end
    if not installx.FilePathExists(exe) then return hostFailure() end
    if not ServiceExecutable("TaijiHost5") then
        installx.ProcessExecute('"' .. exe .. '" service install TaijiHost5', true, 60)
    end
    if not SamePath(ServiceExecutable("TaijiHost5"), exe) then return hostFailure() end
    local key = "SYSTEM\\CurrentControlSet\\Services\\TaijiHost5"
    local image = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, key, "ImagePath")
    if not image or not image:lower():match("%sdaemon%s+taijihost5%s*$") then return hostFailure() end
    installx.ProcessExecute("sc.exe config TaijiHost5 DisplayName= TaijiHost5", true, 30)
    local display = installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, key, "DisplayName")
    if (display and display ~= "TaijiHost5")
        or installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, key, "ImagePath") ~= image then return hostFailure() end
    installx.ProcessExecute('"' .. exe .. '" service start TaijiHost5', true, 60)
    for _ = 1, 60 do
        if installx.ServiceState("TaijiHost5") ~= "start_pending" then break end
        installx.Sleep(500)
    end
    if installx.RegGetValue(HRootKey.HKEY_LOCAL_MACHINE, key, "ImagePath") ~= image or installx.ServiceState("TaijiHost5") ~= "running" then
        return hostFailure()
    end
    pausedHost5 = nil
    -- Writing replaces the file, and with it the users' access.
    if UpdateClientPort() then AllowClientWrites() end
    if HostVM5ServiceIsOurs() then
        if installx.ServiceState("HostVM5") ~= "stopped" then return hostFailure() end
        installx.ProcessExecute("sc.exe delete HostVM5", true, 30)
        if HostVM5ServiceIsOurs() then return hostFailure() end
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

local function RunHostStep(step)
    local ok, result = pcall(step)
    if not ok or result == false then OnInstallAborted() end
    if not ok then error(result) end
    return result
end

function StartSetup() return RunHostStep(StartHostSetup) end
function PostSetup() return RunHostStep(FinishHostSetup) end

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
    if setPyEnv and _installWinPy313 then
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
