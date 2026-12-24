# FrontAPCSetup

FrontAPC 的 Windows 安装程序（InstallXpress 框架：DuiLib 界面 + Lua 脚本 + 内嵌 7z 组件包），
产物是单个 `FrontAPCSetup_<版本>.exe`。结构照 `projects/KeelBaseSetup` 抄，组件、名字、端口换成 FrontAPC 的。

FrontAPC 是 FrontSensor 软测量产品，装三样东西：

- **在线引擎**：FrontSensor 作为 KeelHost 的模块运行。KeelHost 是 LocalSystem 的 Windows 服务，
  `kh_frontsensor.dll` 由它的工作进程加载，实例脚本由 `frontsensor_scripthost.exe` 跑（Python 3.13 标准库）。
- **KeelDeck 客户端**：只带 SoftSensorPlugin（FrontSensor 插件），经 KeelHost 控制面管理实例。
- **离线建模工具**：`FrontSensor.exe`（Qt6 + Qwt）。

FrontAPC 用**自己的一份 KeelHost**：自己的 `KeelHost.exe` / `zce.dll`、自己的服务（默认 `FrontAPC`）、
自己的端口。它与 TaijiMPC6（`TaijiHost6`/`HostVM`）、KeelBaseSetup（`KeelBase`）等其他产品安装的 KeelHost
完全分开，安装、升级、卸载互不影响。这份 KeelHost 只带 FrontSensor 模块，不带 TaijiMPC、KeelBase、KeelSim 等。

## OEM 发布

FrontAPC 以独立 OEM 厂家的产品发布，不挂在 KeelCon 名下。安装包里面向用户的名字一律是 FrontAPC 的：

| 位置 | 值 |
|---|---|
| 默认安装目录 | `C:\FrontAPC` |
| 注册表 | `HKLM\Software\FrontAPC`（不在 `Software\TaijiControl` 下）、卸载项 `...\Uninstall\FrontAPC` |
| 卸载项 Publisher | `FrontAPC`（`Install.lua` 的 `PUBLISHER`，占位） |
| 安装/卸载程序的版本资源 | CompanyName `FrontAPC`、ProductName `FrontAPC`、`Copyright (C) 2026 FrontAPC` |
| 安装日志 | `%APPDATA%\FrontAPC\FrontAPC_install.log`（目录名取自版本资源的 CompanyName） |
| Windows 服务 | 名 `FrontAPC`，显示名 `FrontAPC Server`，描述 `FrontAPC soft-sensor online server (FrontSensor engine).` |
| 开始菜单 | `Programs\FrontAPC\`：FrontAPC、FrontSensor Modeler、Uninstall FrontAPC |
| 桌面 | `FrontAPC.lnk`（KeelDeck）、`FrontSensor Modeler.lnk` |
| KeelDeck 品牌（`dist/branding-frontapc.ini`） | 窗口标题 FrontAPC，QSettings 在 `HKCU\Software\FrontAPC\FrontAPC` |
| 安装界面 | 标题“FrontAPC 安装程序 / FrontAPC Setup”，图标和左上角 logo 暂用 FrontSensor 产品图标 |
| 许可协议 | `Install/res/License.txt`（中文，GBK）、`UserLicense.txt`（英文），**占位文本** |

- KeelDeck 的 `keeldeck_core.dll` 必须是关掉 KeelCon 账户登录的构建（`/p:KeelDeckEnableKeelConSignIn=false`
  或 `-DKEELDECK_ENABLE_KEELCON_SIGNIN=OFF`）。否则工具栏右上角会出现“KeelCon: Sign In”，并且会连
  keelcon.com。`build_FrontAPCSetup.py` 检查 DLL 里有没有这种构建才有的那句提示，没有就拒绝出包。
- 构建只在本地出包（`bin\x64\Release\FrontAPCSetup_<版本>.exe`），不上传，也不走 KeelCon 的发布渠道或下载站。
  KeelBaseSetup 本来就没有自动上传，这里也没加。
- 待 Owner 提供：OEM 正式名称（替换 Publisher、CompanyName、版权行）、产品图标（`Install/Install.ico`、
  `UnInstall/UnInstall.ico`、两处 `res/loginlogo.png`、`branding-frontapc.ini` 的图标）、正式许可协议文本，
  以及代码签名证书（现在不签名，与 TaijiMPC6 一致）。

## 目录与端口

首次安装默认使用 `C:\FrontAPC`。升级沿用已记录的安装目录，`/path=` 可显式指定目录。

```
<安装目录>\
  Host\                          KeelHost.exe、zce.dll 及其依赖（OpenSSL 3.6、libpq 等）
    keelhost.default.xml         配置种子（dist/keelhost.xml），首次安装复制成 keelhost.xml
    keelhost.d\020-frontsensor.xml  实例 fs01（首次安装从 .template 生成）
    modules\FrontSensor\         kh_frontsensor.dll、module.xml、frontsensor_scripthost.exe、python313.dll
    modules\WinPy313\python\     脚本宿主用的 Python 3.13 标准库（Lib\、DLLs\，不带 site-packages）
    log\
  Data\                          KeelHost 的 projects_dir：fs01\（_config.zssm 等）、subvm.db
  Deck\                          KeelDeck.exe、keeldeck_core.dll、Qt 运行时、plugins\SoftSensorPlugin.dll、branding.ini
  Modeler\                       FrontSensor.exe、Qt 运行时（windeployqt）、libQWT.dll、translations\
  Tools\                         frontsensorctrl.exe、frontsensor_paracmp.exe 及 zce 运行库
  Redist\                        vc_redist.x64.exe、opc\GBDA_Install_Prereq_x64/x86.msi
  Uninstall\UnInstall.exe
```

| 端口 | 用途 |
|---|---|
| 7840/TCP | KeelHost 控制面（zmis，KeelDeck 连这里；`branding.ini` 的 `DefaultLinkPort`） |
| 7840/UDP | KeelHost 日志收集 |
| 7841/TCP | KeelHost 事件（storm） |
| 7842–7849/TCP | 预留给现场需要固定端口的实例 |

避开了 TaijiMPC6 的 22500/22501、KeelBaseSetup 的 7820–7829、KeelDeck/KeelCon 默认的 7830/7831，以及
Clash 默认代理端口 7890/7891。fs01 的实例 RPC 端口由 KeelHost 分配（片段里 `vmport="0"`）。
命令行工具连这份 KeelHost 要带 `--host 127.0.0.1:7840`（frontsensorctrl 默认连 22500）。

## 组件

| 组件 | 资源 ID | 7z 包 | 内容 |
|---|---|---|---|
| Common.Runtime（必装） | 150 | Common.7z | `Redist\vc_redist.x64.exe`、`Uninstall\UnInstall.exe` |
| Common.OpcCore | 151 | OpcCore.7z | `Redist\opc\` 两个 Graybox OPC 核心组件安装包（`opc.da://` 数据源要用） |
| FrontAPC.Server | 160 | FrontAPCServer.7z | `Host\`：KeelHost、配置种子、FrontSensor 模块、实例片段模板 |
| FrontAPC.Python | 161 | FrontAPCPython.7z | `Host\modules\WinPy313\python\`（依赖 Server） |
| FrontAPC.KeelDeck | 162 | KeelDeck.7z | `Deck\`：KeelDeck 客户端，只带 SoftSensorPlugin |
| FrontAPC.Modeler | 163 | Modeler.7z | `Modeler\`：离线建模工具 |
| FrontAPC.Tools | 164 | FrontAPCTools.7z | `Tools\`：frontsensorctrl、frontsensor_paracmp |

首次安装全部勾选。升级时默认选中上次装过的组件，KeelDeck 和 Modeler 总是默认勾选。
选 Python 会带上 Server，取消 Server 会同时取消 Python。完成页的 Run 按钮打开本次安装目录里的 KeelDeck。
完成页还可以勾选“把命令行工具目录加入 PATH”（`<安装目录>\Tools`），只在装了 Tools 时显示。

## 安装做了什么

与 KeelBaseSetup 相同的部分（服务归属检查、`FilePathSecure` 加固目录、停服务、解压、`keelhost.xml`
种子与旧 `hostvm.xml` 迁移、VC++ 运行库和 OPC 核心组件按需安装、启动后观察 5 秒）细节见
`projects/KeelBaseSetup/README.md`。FrontAPC 不同的地方：

1. 实例片段是 `keelhost.d\020-frontsensor.xml`（`vmtype="FrontSensor" vmname="fs01" vmpath="_config.zssm"`）。
   `vmpath` 必须有，现在的 KeelHost 不接受缺 `vmpath` 的 `subvm_info`。片段已存在，或者现场在主配置或别的
   片段里已经声明了 fs01，就不生成。
2. 没有数据库默认端口这一步（KeelBase 的 `kbase_server.json`）。
3. 装完服务、读回 `ImagePath` 核对后，用 `%SystemRoot%\System32\sc.exe` 设服务的显示名和描述。KeelHost 注册
   服务时显示名就是服务名、没有描述。用 `/service=` 装的第二份，显示名带上服务名，比如
   `FrontAPC Server (FrontAPC2)`。
4. 注册表只写 `HKLM\Software\FrontAPC`（`InstallPath`、`Version`、`ServiceName`、各快捷方式路径、
   `StartMenuDir`、`Components\<组件>`）和卸载项。`Software\TaijiControl` 不读也不写。
5. 快捷方式：公共桌面放 KeelDeck 和 Modeler 两个，公共开始菜单 `Programs\FrontAPC\` 放 KeelDeck、Modeler、
   卸载三个。只给本次安装后存在的组件建。路径记在 `HKLM\Software\FrontAPC` 里。同名快捷方式已存在、又不是
   本安装程序建的，就不覆盖。

## 命令行

```
FrontAPCSetup_1.26.12.24.exe /s                                    静默安装，失败时退出码非 0
FrontAPCSetup_1.26.12.24.exe /s /path=D:\FrontAPC                  安装目录
FrontAPCSetup_1.26.12.24.exe /s /service=FrontAPC2                 服务名（同一台机器装第二份时用）
FrontAPCSetup_1.26.12.24.exe /s /components=FrontAPC.Modeler       只装指定的组/组件（及必装组件）
FrontAPCSetup_1.26.12.24.exe /s /components=FrontAPC.KeelDeck,FrontAPC.Tools
UnInstall.exe /s                                                   静默卸载
```

同一台机器装第二份时，除了 `/service=`，还要在它的 `Host\keelhost.xml` 里换端口。

## 卸载

`<安装目录>\Uninstall\UnInstall.exe`（“应用和功能”里的 FrontAPC 指向它，需要管理员权限）：

- 服务运行的是本安装目录的 KeelHost 时，停止并删除它；别处安装的同名服务不碰，其他产品的服务也不碰。
- 先结束本安装目录里的 KeelDeck、FrontSensor.exe、frontsensorctrl，再删除 `Host\`、`Deck\`、`Modeler\`、
  `Tools\`、`Redist\`、`Uninstall\`。
- `Data\`（实例工程和数据）保留；安装目录空了才删除。OPC Core Components 和 VC++ 运行库不卸载。
- 删除记录过的快捷方式（只删公共桌面和公共开始菜单下的），`Programs\FrontAPC\` 空了就删。
- 删除 `HKLM\Software\FrontAPC`、卸载项，以及 PATH 里的 `<安装目录>\Tools`。
- KeelDeck 的用户设置（`HKCU\Software\FrontAPC\FrontAPC`，有子键）保留，与 KeelBaseSetup 相同。

## 构建

打包机需要 Visual Studio（v145 工具集）、7-Zip（在 PATH 里）、Windows x64 Python 3.13、Qt 6.10.3 msvc2022_64。
先编好下面这些（x64 Release）：

| 输入 | 来源 | 参数（默认值） |
|---|---|---|
| KeelHost.exe、zce.dll 及依赖 | `hosts/KeelHost/KeelHost.sln` | `--host-dir`（`hosts/KeelHost/bin/x64/Release`） |
| FrontSensor 模块 | `modules/FrontSensor/backend/libsoftsensor_module.vcxproj`、`frontsensor_scripthost` | `--module-dir`：`kh_frontsensor.dll`、`module.xml`、`frontsensor_scripthost.exe` |
| 命令行工具 | `backend/cli`、`backend/tools` 的 vcxproj | `--fs-bin`：`frontsensorctrl.exe`、`frontsensor_paracmp.exe` |
| Python 标准库 | python.org 的 Python 3.13 x64 | `--python-dir`（运行本脚本的 Python） |
| KeelDeck 部署目录 | `apps/KeelDeck`：`keeldeck_core` **加 `/p:KeelDeckEnableKeelConSignIn=false`**；`SoftSensorPlugin` 由 `modules/FrontSensor/plugin` 编；再用 `tools/package_windows.ps1 -Branding <本目录>/dist/branding-frontapc.ini` 装配 | `--deck-dir` |
| 离线建模工具 | `cmake -S modules/FrontSensor/modeler`（Ninja，Release，链 KeelDeck 的 libQWT） | `--modeler-exe`（必填）、`--modeler-ts` |
| OPC 核心组件 | `apps/KeelDeck/bin/x64/Common/opc` | `--opc-dir` |
| VC++ 运行库 | Visual Studio 自带的 `vc_redist.x64.exe` | `--vc-redist` |

```
python build_FrontAPCSetup.py --version 1.26.12.24 --module-dir <...> --fs-bin <...> --deck-dir <...> ^
    --modeler-exe <...>\FrontSensor.exe --modeler-ts <...>\FrontSensor_zh_CN.ts --platform-toolset v145
```

脚本依次做这些事：

1. 编 UnInstall.exe。
2. 把各组件暂存到 `bin\stage\<包>\`，Modeler 用 windeployqt 部署，编译 `.qm`。
3. 检查以下各项，有一项不过就失败：
   - OpenSSL 成对、同版本、不低于 3.5.6；
   - 所有 EXE/DLL 的导入都能解析；
   - `module.xml`；
   - `Host\modules\` 里只有 FrontSensor 和 WinPy313；
   - `KeelHost.exe module check` 要输出 `ok FrontSensor` 和 `ok instance fs01 (FrontSensor)`；
   - KeelDeck 只带 SoftSensorPlugin，`keeldeck_core.dll` 已关掉 KeelCon 登录。
4. 打 7z 包，编 Install.exe，核对内嵌的 Server 包，再把安装包放到 `bin\x64\Release\`。

7z 包、暂存目录和安装包都不入库。

## 测试

```
lua tests/test_frontapc_setup.lua
```

用桩替代 `installx.*`（桩沿用 `tests/test_keelbase_setup.lua`）。覆盖的内容：

- 默认选择与组件依赖；
- 默认目录 `C:\FrontAPC`，并且另一厂商的 `Software\TaijiControl` 不影响默认目录；
- 服务归属检查；
- fs01 片段的生成与跳过；
- 服务装好后用 System32 的 sc.exe 设显示名和描述，第二份服务的显示名；
- 注册表只写 `Software\FrontAPC`，Publisher 是 FrontAPC；
- 五个快捷方式及其记录、开始菜单目录，不覆盖别人的快捷方式；
- 卸载：服务、目录、快捷方式、注册表、PATH，`Data\` 保留，其他产品的服务和键不碰。

## 已知限制

- `keeldeck_core.dll` 里还留着一些不显示的 KeelCon/TaijiMPC 字样：内嵌翻译里的原文、TaijiMPC 专用菜单
  （`Export TaijiMPC5 Project`，FrontAPC 的品牌下不显示）、`keelcon.com` 常量。`Deck\license\SOURCE_DOWNLOADS.md`
  提到 `bin/x64/TaijiMPC6`，这是 KeelDeck 仓库的合规说明。这几处都要改 KeelDeck，安装包没动。
- `Host\` 和 `Tools\` 里的 `libpq.dll`、`libintl-9.dll`、`libiconv-2.dll`（zce.dll 依赖）带着杭州泰极豫才软件有限公司的
  Authenticode 签名，文件属性的“数字签名”页能看到。KeelHost.exe、zce.dll、KeelDeck.exe 等其余二进制不签名；
  KeelDeck.exe 的版本资源是 KeelDeck，FrontSensor.exe 的是 ZJU / FRONT-Sensor。
- FrontSensor 插件的“归档数据库”可以选 KeelBase（`kbase://`），但 `kbase_client.dll` 没随包，FrontAPC 不带 KeelBase。
- Python 只有标准库：脚本沙箱只允许标准库模块，所以不带 TaijiMPC6 那份 WinPy313 的第三方包。
- 不签名，也不接 KeelLock，与 TaijiMPC6 相同。FrontSensor 没有授权检查。
- 建模器主线上的 `FrontSensor_zh_CN.ts` 还没有译文，界面是英文。

## 实测（2026-12-24，Windows Server 2025，本机另有 HostVM、KeelBase、KeelRto 服务在跑）

输入：KeelHost 3.26.7.1（OpenSSL 3.6.1）、KeelDeck 5.3.42.1（`keeldeck_core` 重编、关掉 KeelCon 登录）、
FrontSensor origin/main 432acb4（后端、插件、建模器）、Python 3.13.17、vc_redist 14.52.37029.0。

- `/s`：10 秒装完，退出码 0。
  - 服务 `FrontAPC`（显示名 FrontAPC Server，带描述）自动启动、Running，监听 7840（TCP、UDP）和 7841，fs01 起来了。
  - `frontsensorctrl fs01 project status --host 127.0.0.1:7840` 报 `deployed`；Python 脚本试算输出正确。
  - 注册表只有 `HKLM\Software\FrontAPC` 和卸载项（Publisher FrontAPC），`Software\TaijiControl\FrontAPC` 不存在。
  - 日志在 `%APPDATA%\FrontAPC\`，桌面和开始菜单的快捷方式都在。
  - 安装目录 ACL：SYSTEM / Administrators 完全控制、Users 读和执行；`Data\` 只有 SYSTEM / Administrators。
- KeelDeck：
  - `--self-check-icons` 通过，只加载 SoftSensorPlugin，注册了 FrontSensor 工程类型。
  - 界面上窗口标题是 FrontAPC，没有 KeelCon 登录按钮，Tools 菜单里没有 TaijiMPC5 导出。
  - 打开指向 127.0.0.1:7840 的工作区后自动连上，看到 `fs01(Deployed)`，双击打开插件页。
- 建模器：`--smoke-test` 通过，界面能打开。
- 再装一遍（升级路径，旧默认目录时测的）：服务停→替换→启，改过的 020 片段和 `Data\fs01` 保留。
- `UnInstall.exe /s`：退出码 0。
  - 服务删除，端口释放，只剩 `Data\`。
  - 注册表、快捷方式、开始菜单目录、PATH 都清掉。
  - HostVM、KeelBase 服务不受影响。
- 安装界面：首页标题、FrontSensor 图标、默认目录 `C:\FrontAPC` 显示正常（截图核对）。在首页点 Install，
  按默认组件装完，服务起来，完成后自动打开 KeelDeck；之后用 `UnInstall.exe /s` 卸干净。
- 没测：
  - 全新机器上真正安装 VC++ 运行库和 OPC 核心组件（本机已有，按检查跳过）；
  - 界面上的自定义安装页（组件勾选）和卸载确认框；
  - 以普通用户身份写安装目录。
