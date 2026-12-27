# FrontAPCSetup

FrontAPC 的 Windows 安装程序（InstallXpress 框架：DuiLib 界面 + Lua 脚本 + 内嵌 7z 组件包），
产物是单个 `FrontAPCSetup_<版本>.exe`。结构照 `projects/KeelBaseSetup` 抄，组件、名字、端口换成 FrontAPC 的。

FrontAPC 是 FrontSensor 软测量产品，装这几样东西：

- **在线引擎**：FrontSensor 作为 KeelHost 的模块运行。KeelHost 是 LocalSystem 的 Windows 服务，
  `kh_frontsensor.dll` 由它的工作进程加载，实例脚本由 `frontsensor_scripthost.exe` 跑（Python 3.13 标准库）。
  `Host\kbase_client.dll` 随包放在 `KeelHost.exe` 旁边，供 FrontSensor 实例对接用户单独安装的外部 KeelBase
  （`kbase://...` 数据源或归档库）。
- **KeelDeck 客户端**：只带 SoftSensorPlugin（FrontSensor 插件），经 KeelHost 控制面管理实例。
- **离线建模工具**：`FrontSensor.exe`（Qt6 + Qwt）。

FrontAPC 用**自己的一份 KeelHost**：自己的 `KeelHost.exe` / `zce.dll`、自己的服务（默认 `FrontAPC`）、
自己的端口。它与 TaijiMPC6（`TaijiHost6`/`HostVM`）、KeelBaseSetup（`KeelBase`）等其他产品安装的 KeelHost
完全分开，安装、升级、卸载互不影响。这份 KeelHost 只带 FrontSensor 模块，不再内置 KeelBase（用户需要时序库时
单独安装官方 KeelBase，见“从内置 KeelBase 旧版升级”）。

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
| KeelDeck 品牌（`dist/branding-frontapc.ini`） | 主程序名 `FrontAPC.exe`（PE 版本属性同步改写为 `FrontAPC`），窗口标题 FrontAPC，QSettings 在 `HKCU\Software\FrontAPC\FrontAPC` |
| 安装界面 | 标题“FrontAPC 安装程序 / FrontAPC Setup”，图标和左上角 logo 暂用 FrontSensor 产品图标 |
| 许可协议 | `Install/res/License.txt`（中文，GBK）、`UserLicense.txt`（英文），**占位文本** |

- KeelDeck **零 KeelCon 登录露出、零 KeelCon 联网请求**。不再内置 KeelBasePlugin 后，`keeldeck_core.dll`
  重新使用无登录构建（`/p:KeelDeckEnableKeelConSignIn=false` / `-DKEELDECK_ENABLE_KEELCON_SIGNIN=OFF`），在编译期
  把 `KeelConAuthService` 和登录对话框整体移除，界面上没有任何 KeelCon 按钮、启动及正常使用时不会访问任何 KeelCon
  凭据或接口，SoftSensorPlugin 也不调用任何登录接口（不会出现“KeelCon sign-in disabled”提示）。同时
  `branding-frontapc.ini` 保留 `[KeelCon] AccountButton=false` 作为双保险。
  `build_FrontAPCSetup.py` 两项都查：DLL 必须带无登录构建标记（“KeelCon sign-in is disabled in this build.”）、
  branding 里 `[KeelCon] AccountButton` 必须是规范写法的 false，任一项不满足就拒绝出包。
  branding 只收一种 QSettings 不会另作解读的写法：除了第一列是 `;` 的注释行，每行都得是可打印 ASCII、首尾没有空白、
  没有 `%`、`\` 和 `"`；整份文件只能有一个 `[KeelCon]` 节、节里一行 `AccountButton=<词>`，别处只要提到 AccountButton
  就拒绝。检查的是 stage 里那份、也就是真正压进 KeelDeck.7z 的 `keeldeck_core.dll` 和 `branding.ini`。
  升级时 KeelDeck 在解压前就被关掉（`StopSelectedComponents`，关不掉就提示退出该程序后重试、安装失败，什么都没改，
  服务也没停）。出包时把 stage 里这两个文件的“大小:FNV-1a”写进 `Install.lua`，安装最后用 Lua 自己读文件比对：
  不一致或文件缺失只记日志（`[Warning]`）并在完成页提示关掉 KeelDeck 后重新运行安装程序；读不了文件只记“not
  checked”。这项比对不会让安装失败，也不影响服务启动，也不调用外部程序。
- 构建只在本地出包（`bin\x64\Release\FrontAPCSetup_<版本>.exe`），不上传，也不走 KeelCon 的发布渠道或下载站。
  KeelBaseSetup 本来就没有自动上传，这里也没加。
- 待 Owner 提供：OEM 正式名称（替换 Publisher、CompanyName、版权行）、产品图标（`Install/Install.ico`、
  `UnInstall/UnInstall.ico`、两处 `res/loginlogo.png`、`branding-frontapc.ini` 的图标）、正式许可协议文本，
  以及代码签名证书（现在不签名，与 TaijiMPC6 一致）。

## 目录与端口

首次安装默认使用 `C:\FrontAPC`。升级沿用已记录的安装目录，`/path=` 可显式指定目录。

```
<安装目录>\
  Host\                          KeelHost.exe、zce.dll、kbase_client.dll（供 FrontSensor 对接外部
                                 KeelBase 的 kbase:// 数据源/归档）及其依赖（OpenSSL 3.6、libpq 等）
    keelhost.default.xml         配置种子（dist/keelhost.xml），首次安装复制成 keelhost.xml
    keelhost.d\020-frontsensor.xml  实例 fs01（首次安装从 .template 生成，固定端口 7845）
    modules\FrontSensor\         kh_frontsensor.dll、module.xml、frontsensor_scripthost.exe、python313.dll
    modules\WinPy313\python\     脚本宿主用的 Python 3.13 标准库（Lib\、DLLs\，不带 site-packages）
    log\
  Data\                          KeelHost 的 projects_dir：fs01\（_config.zssm 等）、subvm.db
                                 （升级与卸载均保留；从旧版升级时已有的 Data\kbase01\ 也完整保留）
  Deck\                          FrontAPC.exe（由 KeelDeck.exe 按品牌改名并改写 PE 版本属性）、
                                 keeldeck_core.dll（无 KeelCon 登录）、Qt 运行时、
                                 plugins\SoftSensorPlugin.dll、branding.ini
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
| 7845/TCP | fs01 的实例 RPC（020 片段的 `vmport`；KeelDeck、frontsensorctrl 经控制面 7840 找到它） |
| 7842–7844、7846–7849/TCP | 预留给现场需要固定端口的实例 |

避开了 TaijiMPC6 的 22500/22501、KeelBaseSetup 的 7820–7829、KeelDeck/KeelCon 默认的 7830/7831，以及
Clash 默认代理端口 7890/7891。实例 fs01 的 RPC 端口固定为 7845。不用 `vmport="0"`：那样 KeelHost
从它的自动范围里挑，这个范围紧挨着 22500，和 HostVM/TaijiMPC6 的实例在同一段（实测本机分到 22509/22510 附近），
FrontAPC 先启动时可能占掉 HostVM 那边实例要用的端口。1.26.12.30 及以前的安装包给 fs01 写的是 `vmport="0"`，
升级时改成 7845（见“fs01 的实例端口”）。
安装程序不在安装前探测这些端口有没有被占用，靠 KeelHost 自己失败来暴露（实测）：
- 7840/7841 被占：服务起来后又停下，安装程序按“服务没有启动起来”报错，提示和安装日志列出 7840、7841 和 7845；
- 实例端口 7845 被占：服务照常运行，只是 fs01 起不来（日志 `Host\log\fs01-*.log` 里有
  `listen|0.0.0.0|7845|-4091|EADDRINUSE` 和 `VM fs01 listen failed`），KeelHost 不会自己重试，安装报成功（见
  “已知限制”）。释放端口后重启服务或重跑安装包即可。构建脚本核对随包的种子文件确实给出这组端口（`PORT_PLAN`），
  并把它记进构建清单的 `ports`。
命令行工具连这份 KeelHost 要带 `--host 127.0.0.1:7840`（frontsensorctrl 默认连 22500）。

## 组件

| 组件 | 资源 ID | 7z 包 | 内容 |
|---|---|---|---|
| Common.Runtime（必装） | 150 | Common.7z | `Redist\vc_redist.x64.exe`、`Uninstall\UnInstall.exe` |
| Common.OpcCore | 151 | OpcCore.7z | `Redist\opc\` 两个 Graybox OPC 核心组件安装包（`opc.da://` 数据源要用） |
| FrontAPC.Server | 160 | FrontAPCServer.7z | `Host\`：KeelHost、`kbase_client.dll`、配置种子、FrontSensor 模块与 fs01 实例模板 |
| FrontAPC.Python | 161 | FrontAPCPython.7z | `Host\modules\WinPy313\python\`（依赖 Server） |
| FrontAPC.KeelDeck | 162 | KeelDeck.7z | `Deck\`：KeelDeck 客户端（无 KeelCon 登录），只带 SoftSensorPlugin |
| FrontAPC.Modeler | 163 | Modeler.7z | `Modeler\`：离线建模工具 |
| FrontAPC.Tools | 164 | FrontAPCTools.7z | `Tools\`：frontsensorctrl、frontsensor_paracmp |

首次安装全部勾选。升级时默认选中上次装过的组件，KeelDeck 和 Modeler 总是默认勾选。“升级”指登记能被证明描述的就是
这个目录（标识相符，或登记的服务运行的是这里的 KeelHost）；同一目录的过期登记不算，按首次安装全部勾选。
`/components=` 和界面上的勾选照样优先。
选 Python 会带上 Server，取消 Server 会同时取消 Python。完成页的 Run 按钮打开本次安装目录里的 KeelDeck。
完成页还可以勾选“把命令行工具目录加入 PATH”（`<安装目录>\Tools`），只在装了 Tools 时显示。

## 只装一份，只装进属于 FrontAPC 的目录

FrontAPC 是单实例产品：一台机器上只有一个安装目录、一个服务、一套注册表项、快捷方式和卸载程序。
卸载程序会删除登记目录下的程序子目录，所以安装程序只往能证明属于 FrontAPC 的目录里装。在改目录权限、停进程、
解压之前先做下面这些检查，任何一项不过都直接失败，什么都不改：

- **与其他产品的目录重叠**：不论首次安装、升级还是修复，都拒绝与其他产品登记的安装目录相同、在它下面、或包含
  它的目录。这些登记包括 `Software\TaijiControl` 的 `InstallPath`（TaijiMPC 5/6，默认 `C:\TaijiControl`）、
  `Software\TaijiControl\KeelBase`（KeelBaseSetup）、`Software\ZJU`（Rto）。FrontAPC 自己的旧登记指向这些目录时同样拒绝。
- **安装标识**：每次全新安装生成一个安装 ID，登记在 `HKLM\Software\FrontAPC\InstallId`，同时写进安装目录顶层的
  `FrontAPC.install`（内容 `FrontAPC <ID>`），两处都在解压之前写好并读回核对。`Uninstall\UnInstall.exe` 不算证据，
  KeelBase 的卸载程序也叫这个名字。
- **已经装了一份**：登记了目录，并且那里的 `FrontAPC.install` 与登记的 ID 相符，或者登记的服务还在。这时只能装回
  同一个目录，换 `/path=` 或在界面上换目录都会被拒绝。装回同一目录时，还要标识相符，
  或者登记的服务运行的就是这个目录的 KeelHost，否则（目录里有东西却证明不了是 FrontAPC 的）拒绝。
- **全新安装**：没有登记，或者登记的那份已经不在了（标识和服务都没有）。目标目录可以不存在、是空的、或只有
  之前卸载留下的 `Data\` 和 `FrontAPC.install`；有别的文件或子目录就拒绝，提示里列出前几个。这样 KeelBase 的根目录
  （有 `Host\`、`Uninstall\`）即使没登记也装不进去。
- **旧登记换新**：全新安装前，先把已经不在的那份的登记整个清掉，再写本次的：
  - 只要 `Software\FrontAPC`、它的 `Components` 子键或卸载项还在（或读不出来），就算有旧登记，哪怕只剩
    `ToolsPathAdded` 或一条快捷方式记录；
  - 旧的组件记录、`ToolsPathAdded`、快捷方式记录都不继承；
  - 旧登记自己加的 PATH 项（`ToolsPathAdded=1` 时的 `<旧目录>\Tools`）和它登记的快捷方式（公共桌面、公共开始菜单下的）
    一并删掉，它们指向的安装已经不在了。旧登记没有安装目录时，不推断 PATH 里哪一项是它加的，只清掉标记；
  - 旧目录里剩下的文件不动，只记日志。

  清不掉就失败，程序文件一个都不动。
- **服务名固定为 `FrontAPC`**：FrontAPC 是单实例的 OEM 产品，不支持 `/service=`（写 `/service=FrontAPC` 照常接受，
  写别的名字直接失败）。框架取命令行参数时只看第一个同名参数（不分大小写，`/`、`-`、`--` 前缀都认），重复写的
  `/service=` 只检查第一个。
- **服务归属必须确定**：安装（含升级、修复、全新安装）和卸载在改动任何东西之前，都找出注册表里引用了
  `<安装目录>\Host` 的所有服务（`ImagePath` 或服务键及其子键下任何一个字符串值），再按下面的规则判断。归属不能
  确定就失败（退出码 1），登记、文件、服务都不动：
  - 登记里的 `ServiceName` 读不出来；
  - 登记的服务名不是 `FrontAPC`（只有本 PR 早期允许 `/service=` 的未发布版本会写出这种登记），不论那份安装是否还在；
  - 有名字不是 `FrontAPC` 的服务引用了本目录的 `Host\`：照原样写着的，或者把值里每一条路径单独按 Windows 的规则
    解析（合并重复的分隔符，消掉 `.`、`..`，`..` 不越过盘根，也够不着它前面另一条路径）之后指向 `Host\` 的，都算。
    解析只会多算、不会少算：原文写着 `Host\` 的，后面跟什么都算；
    别的服务里核实不了的值（未展开的环境变量后面跟着路径）不算引用，只把完整键名、值和原因写进日志
    （`Service scan: not checked ...`）：一个无关服务的日志路径里留着一个本进程没有的变量，不该挡住安装；
  - 登记里没有服务名，却有服务引用了本目录的 `Host\`（哪怕它叫 `FrontAPC`，要先恢复登记里的 `ServiceName`）；
  - `FrontAPC` 服务引用了本目录的 `Host\`，运行的却不是 `Host\KeelHost.exe`（或早期版本的 `Host\HostVM.exe`），
    例如包装程序、`Host\` 里别的程序、未展开的变量，或者要解析了才指向 `Host\`（带 `.`、`..`、重复分隔符）的写法：
    `FrontAPC` 自己的服务一律取安全的一边，判断不清就当它在用 `Host\`，卸载不删 `Host\`；
  - `FrontAPC` 服务的注册表键存在却打不开；
  - 列不出完整的服务清单（PowerShell 运行失败、退出码不是 0、超时、输出被截断、有解析不了的行、结尾的计数缺失或对不上）。

  只有确定除了 `FrontAPC` 之外没有服务引用 `Host\`（登记里缺服务名时，要确定没有任何服务引用它），才继续。

  服务清单由 System32 的 Windows PowerShell 跑一次 `-EncodedCommand` 脚本取得：用 .NET 的注册表接口遍历
  `HKLM\SYSTEM\CurrentControlSet\Services`（只读注册表，不用 WMI），对每个字符串值（不论 `REG_SZ`、`REG_EXPAND_SZ`
  还是 `REG_MULTI_SZ`，多匹配只会多拒绝）按 `REG_EXPAND_SZ` 的规则展开环境变量，把含有 `Host\` 上一级目录名（或其
  8.3 短名）的值连同 `Host\` 路径上各级已存在目录的 8.3 短名，按 UTF-8、制表符分隔、一行一条输出，最后一行是
  服务数和条数。Lua 再在每个值里按完整路径段找 `Host\`：斜杠方向、ASCII 大小写、8.3 短名、段尾的点和空格、
  `\\?\`、`\??\` 前缀、`C$` 管理共享、重复的分隔符、`.` 和 `..` 路径段都算同一个目录，而 `HostBackup\`、`Host.old\`、`Host.exe` 这类同前缀的名字不算。
  不用 `reg.exe`：它的输出按系统语言本地化、不展开变量，全部服务的值远超 `ProcessCaptureOutput` 的 64 KiB；也不用
  `sc.exe qc` 逐个查询：七百多个服务就要起七百多个进程，输出同样本地化，还看不到 `Parameters` 下包装程序的路径；
  `Win32_Service` 的 `PathName` 也只有 `ImagePath`。读不了的键或值（拒绝访问、读取出错、扫描期间被删掉）一律报出来，
  Lua 把完整键名和原因逐个写进安装 / 卸载日志（`Service scan: skipped ...`），然后跳过：是否有服务在用本目录，只看
  读得到的内容（`ImagePath`、`Parameters` 等值）是否指向本目录。管理员也打不开的键因机器而异（Windows 自己锁的
  防火墙缓存、蓝牙密钥、各服务的 `Security`，第三方软件锁的键），按名单放行在没见过的机器上会挡住安装。
  唯一的例外是 `FrontAPC` 服务自己的顶层键：它存在却打不开时，既判断不了它是不是跑本目录的 `KeelHost.exe`，安装
  也就没法决定替换还是保留它，卸载没法决定删不删它（删了 `Host\` 而服务还指着它）；这时安装和卸载都停下，界面
  只说 `FrontAPC` 服务的键读不了，原因写进日志。`FrontAPC` 的子键（如 `Security`）读不了，照样只记日志。
  扫描本身失败时界面只给一句短报错，具体原因（哪一步、退出码、哪一行解析不了）写进日志；装完后核对服务、卸载删
  `Host\` 前复查时的扫描失败也一样记下原因。

  这样放宽的代价：若真有别的服务在用本目录 `Host\` 里的程序，而指向它的那一处恰好在读不了的键里，或者写成了展开
  不了的变量，两次扫描都看不到它。这时按路径结束进程可能停掉那个实例，升级会覆盖文件，卸载会删掉文件、留下一个
  指向已删目录的服务。扫描证明不了“没有别的引用”，只能证明读得到的内容里没有。各产品分目录安装时不会碰到。

  归属只有一套判断：扫描同时取出 `FrontAPC` 服务展开后的 `ImagePath`，`ServiceRunsHost` 用与扫描相同的规范化规则
  判断它是不是本目录的 `KeelHost.exe`。安装的升级判断、停服前的归属检查、旧 `HostVM.exe` 的就地改配、装完后的核对，
  卸载的停服、删服，都只用这个结论，不再各自读 `ImagePath` 比字符串。卸载在删除 `Host\` 之前再扫描一次，只要还有
  任何服务（包括 `FrontAPC`）引用或可能引用 `Host\`，或者扫描失败，就不删 `Host\`，登记保留。
- **路径写法**：只接受本机盘符开头的绝对路径。不能有 `.`、`..`、空的一级（`\\`），不能有以点或空格结尾的目录名，
  也不能用 8.3 短文件名（如 `PROGRA~1`），保证同一个目录只有一种写法、按文本比较即按目录比较。

检查通过后，先写登记（安装目录、服务名、安装 ID、所选组件）和 `FrontAPC.install`，每一项写完都读回核对，再解压。
任何一项写不进去都在解压前失败。之后哪一步失败，目录都已经登记为 FrontAPC 的：重新运行安装包会按升级修复，
卸载程序也能把它卸掉。

## 安装做了什么

与 KeelBaseSetup 相同的部分（服务归属检查、`FilePathSecure` 加固目录、解压、`keelhost.xml` 种子与旧
`hostvm.xml` 迁移、启动后观察 5 秒）细节见 `projects/KeelBaseSetup/README.md`。FrontAPC 不同的地方：

1. **解压前停干净**：
   - 先结束本安装目录里要替换的程序：KeelDeck、FrontSensor.exe、frontsensorctrl、frontsensor_paracmp。
   - 再停服务，并向服务控制管理器确认它已经停下（最多等 30 秒）；状态查不到也算失败。
   - 最后结束 `Host\` 里残留的 KeelHost、HostVM 和 frontsensor_scripthost 进程。

   任何一步失败都会报错退出，这时还没有解压，文件都没动；关掉相关程序或停掉服务后重新运行即可。
2. 实例片段是 `keelhost.d\020-frontsensor.xml`（`vmtype="FrontSensor" vmname="fs01" vmpath="_config.zssm"`）。
   `vmpath` 必须有，现在的 KeelHost 不接受缺 `vmpath` 的 `subvm_info`。片段已存在，或者现场在主配置或别的
   片段里已经声明了 fs01，就不生成。新生成的片段里 fs01 是 `vmport="7845"`；已有片段里 fs01 还是早先安装包写的
   `vmport="0"` 时改成 7845，见下面“fs01 的实例端口”。从曾内置 KeelBase 的旧版升级时，启动服务前先清理旧版残留的
   KeelBase 程序与实例引用，同时保留 `Data\kbase01\`，见“从内置 KeelBase 旧版升级”。
3. 解压完先写版本和卸载项（读回核对，写不进去就失败，服务不启动），再装运行库：
   - VC++ 运行库：注册表里的版本低于随包版本才装，装完重读注册表，版本还不够就报失败。
   - OPC 核心组件：64 位、32 位两半分别检查，缺哪半装哪半，装完重新检查 COM 注册和文件，仍不可用就报失败。

   安装程序拿不到这些程序的退出码，所以以装完后的实际状态为准。需要重启（3010）时注册表照样会更新。
4. 装完服务、读回 `ImagePath` 核对后，用 `%SystemRoot%\System32\sc.exe` 设服务的显示名 `FrontAPC Server`
   和描述（KeelHost 注册服务时显示名就是服务名、没有描述），然后启动服务并观察。
5. 注册表只写 `HKLM\Software\FrontAPC` 和卸载项，`Software\TaijiControl` 不读也不写。登记的内容有：
   `InstallPath`、`Version`、`ServiceName`、`InstallId`、各快捷方式路径、`StartMenuDir`、`Components\<组件>`；
   本安装程序把 Tools 加进 PATH 时，再写 `ToolsPathAdded=1`。快捷方式和 PATH 项的记录写不进去时，把刚建的快捷方式、
   刚加的 PATH 项再撤掉，不留下卸载程序不认识的东西。
6. 快捷方式：公共桌面放 KeelDeck 和 Modeler 两个，公共开始菜单 `Programs\FrontAPC\` 放 KeelDeck、Modeler、
   卸载三个。只给本次安装后存在的组件建，路径记在注册表里。同名快捷方式已存在、又不是本安装程序建的，就不覆盖。
7. PATH：完成页勾选了才加 `<安装目录>\Tools`。PATH 里原来就有这一项时，安装程序不加也不登记，卸载时也不删。

失败与修复：上面任何一步失败，安装程序都如实报错，静默安装的退出码非 0。安装程序不会把文件回滚到旧版本，
修复方法是排除原因后重新运行同一个安装包（同一目录），它按升级流程重装并启动服务。

## fs01 的实例端口

1.26.12.30 及以前的安装包给 fs01 写的是 `vmport="0"`（自动端口，落在 HostVM 的 225xx 段）。`020-frontsensor.xml`
归现场，但这个 `0` 是安装包的默认值、不是现场的选择，所以升级和修复时：

- 只认安装包自己写出的形状：`keelhost.d\020-frontsensor.xml` 去掉注释、把空白规范化（标签之间不算、属性之间算一个、
  `=` 两边和 `/>` 前不算，UTF-8 BOM 不算）以后，必须正好是
  `<hostvm_fragment><subvm_info vmtype="FrontSensor" vmname="fs01" vmpath="_config.zssm" vmaddr="" vmport="0"/></hostvm_fragment>`，
  而且 KeelHost 自己的读取（`HostVMSubvmTypes`，只看根下的直接子元素）也只读到 fs01 一个、类型 FrontSensor。这时只把这个
  `0` 改成 `7845`，并在元素前加一行注释说明是安装程序改的，其余文字（包括注释、原注释里的 `vmport="0"`、缩进、换行符、
  BOM）一字不动；安装日志记一条 `fs01 port: changed vmport="0" (automatic) to vmport="7845" in ...`。在启动服务之前做，
  服务起来时就在 7845 上。
- 其它形状一律不动，日志记一条 `fs01 port: ... kept, <原因>`：`vmport` 是别的值（7846、22600、空值）或没有 `vmport`；
  属性顺序、引号、多出或重复的属性（如再写一个 `vmport`）、`vmaddr` 不同；声明放在 CDATA 里或嵌在别的元素里（KeelHost
  不认，不生效），或真实声明旁边还有这样的样例；fs01 声明了不止一次、类型不是 FrontSensor、片段里没有 fs01（现场在别的
  片段里声明了它）；多了 XML 声明、根元素不同、注释没闭合、片段读不懂；或者 KeelHost 的读取结果与文本不一致。
  不做通用的 XML 文本定位，所以不会去改不生效的文字；吃不准的一律留给现场。
  现场要让 fs01 用自动端口，把它声明在别的片段里（不是 `020-frontsensor.xml`）。
- 片段是整份改写的（同目录临时文件刷盘后改名覆盖），中断只会留下旧片段或新片段；重跑时旧的照样改、新的已是 7845
  不再动，所以不用另记迁移状态。
- 这一步不会让安装失败：片段读不出来或写不进去时只记日志，fs01 暂时还是自动端口，下次运行安装包再改。
- 从 `hostvm.d\` 迁过来的旧片段先照常迁到 `keelhost.d\`，再按上面处理。
- **升级验收**：端口改成固定的 7845 以后，fs01 在 7845 被别的程序占着时起不来，而迁移已做完的升级不会报错（见“已知限制”）。
  所以升级后请核验 fs01：`Tools\frontsensorctrl.exe fs01 project status --host 127.0.0.1:7840` 应报 `deployed`，并且
  7845 由 `Host\KeelHost.exe` 监听（`netstat -ano | findstr :7845`）。不是的话，看 `Host\log\fs01-*.log` 有没有
  `EADDRINUSE`；释放端口后重启 FrontAPC 服务（`sc.exe stop FrontAPC`、`sc.exe start FrontAPC`）或重跑安装包，再核验一次。

## 从内置 KeelBase 旧版升级（与外部 KeelBase 对接）

FrontAPC 不再内置 KeelBase（前后端与插件），需要时序历史库时由用户单独安装官方 KeelBase（默认端口 7820），
然后在 FrontSensor 实例里配置指向外部 KeelBase 的 `kbase://<主机>:<端口>/<实例名>`（例如
`kbase://127.0.0.1:7820/kbase01`）。

- **保留 `Host\kbase_client.dll`**：`kh_frontsensor.dll` 在运行时经 `ssmLoadDeployedLibrary` 动态加载
  `kbase_client.dll`（优先环境变量 `ZSSM_XDS_CLIENT`，其次 `KeelHost.exe` 同级目录）。将 `kbase_client.dll`
  放在 `Host\kbase_client.dll`（不装 `Host\modules\KeelBase\`），可确保 FrontSensor 实例无需手工配置环境变量
  即可直接读写外部独立安装的 KeelBase。`Deck\` 里的 `SoftSensorPlugin.dll` 与离线建模器 `FrontSensor.exe` 均不依赖
  `kbase_client.dll`，因此 `Deck\kbase_client.dll` 一并移除。
- **从 1.26.12.25–1.26.12.37 原地升级**：
  1. **升级前预检 `030-kbase.xml`（选中 Host 组件时）**：在停服、写登记、解压或删除任何旧 KeelBase 文件之前，
     用 `FilePathProbe` 和 `HostVMSubvmTypes` 检查 `Host\keelhost.d\030-kbase.xml`（旧布局下同步检查
     `Host\hostvm.d\030-kbase.xml`）。若文件存在且声明了非 `KeelBase` 实例（混合片段）、格式无法解析、不是普通文件
     或属性查询失败（如权限不足），则**直接安全中止升级**（静默安装非 0 退出、交互界面报错，不半装），原
     `Host\modules\KeelBase\`、`030-kbase.xml` 与 `Deck\plugins\KeelBasePlugin.dll` 均原封不动，并提示先将自定义
     实例迁至独立片段文件（如 `040-custom.xml`）或修复后重试。
  2. 解压前停服并按路径结束旧版残留的 `Host\modules\KeelBase\guarded\release\keelbaseguard.exe` / `KeelHost.exe`
     及 `Deck\FrontAPC.exe` / 旧版 `Deck\KeelDeck.exe`；
  3. 仅当 `030-kbase.xml` 不存在、为空、或只含 `vmtype="KeelBase"` 实例时，才进入清理阶段：
     - 清理前若检测到旧 `Host\modules\KeelBase\` 或 `030-kbase.xml` 存在，先在 `HKLM\Software\FrontAPC` 持久化
       待清理标记 `KeelBaseRetireArchive`（记录当时的控制端口），确保即便后续遇到锁文件中断、解锁重跑时仍能
       清空退役归档地址（仅 `Data\kbase01` 存在不会触发该标记）；
     - 清理前后一律用 `FilePathProbe` 确认路径状态（仅明确不存在时放行，属性查询报错时输出路径与 Win32 错误码），
       删除 `Host\modules\KeelBase\`、`Host\keelhost.d\030-kbase.xml`、`030-kbase.xml.template`、
       `030-kbase.xml.new`、`Host\kbase_server.json.template`，以及 `Deck\plugins\KeelBasePlugin.dll`、
       `Deck\kbase_client.dll`、旧版 `Deck\KeelDeck.exe`；若任一路径查询失败或删不掉则报错中止、不启动服务。删除 `030-kbase.xml` 后，
       KeelHost 启动时不再报缺少 KeelBase 模块，并自动从 `Data\subvm.db` 清除 `autoadd=1` 的旧 `kbase01` 记录。
  4. **完整保留用户数据**：`Data\kbase01\`（含 `data\`、`license\`、`kbase_server.json`）及 `Data\` 下的所有内容
     在升级和卸载时均不删除、不修改，并在安装日志里记录保留路径。
  5. 服务启动后：仅当存在 `KeelBaseRetireArchive` 或旧版 `KeelBaseArchivePending` 注册表标记时，
     查询 `fs01` 的 `archiveUri`；只有它仍指向本机已退役的内置实例（`kbase://127.0.0.1:<退役控制端口>/kbase01`）
     时才清空为空串，用户自行配置的外部归档地址（如 `kbase://127.0.0.1:7820/kbase01`、`tsdb://...`）一律原样保留；
     核查完成后删除 `KeelBaseRetireArchive` 与废弃的 `KeelBaseArchivePending`。该步为尽力清理（无 Tools 或 fs01
     暂未应答时只记警告并保留标记供下次重试，不导致安装失败）。全新安装和后续常规升级不调用 `frontsensorctrl`。

## 命令行

```
FrontAPCSetup_1.26.12.24.exe /s                                    静默安装，失败时退出码非 0
FrontAPCSetup_1.26.12.24.exe /s /path=D:\FrontAPC                  首次安装的目录（必须为空或不存在）
FrontAPCSetup_1.26.12.24.exe /s /components=FrontAPC.Modeler       只装指定的组/组件（及必装组件）
FrontAPCSetup_1.26.12.24.exe /s /components=FrontAPC.KeelDeck,FrontAPC.Tools
UnInstall.exe /s                                                   静默卸载，失败时退出码 1
```

服务名固定为 `FrontAPC`，没有 `/service=` 选项。FrontAPC 不支持同一台机器装第二份。

## 卸载

`<安装目录>\Uninstall\UnInstall.exe`（“应用和功能”里的 FrontAPC 指向它，需要管理员权限）。只删能证明属于
FrontAPC 的东西，每一步都核对结果：

1. 先核对登记，下面任何一项不满足就报错退出（静默卸载退出码 1），不结束任何程序、什么都不删，提示重新运行安装
   程序修复后再卸载：
   - 有 `HKLM\Software\FrontAPC` 的登记，而且读得出来（读不出来，例如权限不够，与“没有”分开报）；
   - 卸载程序就在登记的目录里；
   - 登记了必装的 `Common.Runtime`（每次安装都会登记它），登记的 `InstallId` 与安装目录里的 `FrontAPC.install` 相符；
   - 服务归属确定，规则与安装时相同（见“服务归属必须确定”）：读不出服务名、登记了别的服务名、有别的服务引用
     `Host\`、缺服务名却有服务引用 `Host\`、`FrontAPC` 引用 `Host\` 却不是运行本目录的 KeelHost、列不出服务，
     都不卸，否则删掉 `Host\` 会留下一个服务；
   - 本目录的服务存在时，必须登记了 Server。

   这一步在卸载确认框之前做。
2. 结束登记过的组件的程序：KeelDeck、FrontSensor.exe、frontsensorctrl、frontsensor_paracmp。没登记的组件的程序不碰。
3. 服务运行的是本安装目录的 KeelHost 时：
   - 停止它，并确认已经停下（最多等 30 秒）；
   - 结束 `Host\` 里残留的进程（登记了 Server/Python 时）；
   - 删除服务，并确认已经删掉（最多等 10 秒；如果“服务”管理工具开着，服务会停在“标记为删除”）。

   别处安装的同名服务、其他产品的服务都不碰。
4. 删 `Host\` 之前重新扫描一次服务，仍有服务引用或可能引用 `Host\`、或扫描失败时报错：程序目录一个都不删，登记
   保留，重新运行卸载即可。报错照实说明做过什么：上一步确实删掉了 `FrontAPC` 服务时说服务已删，没删（别处安装的
   同名服务、本来就没有服务）时不提。
   之后只删除登记过的组件对应的程序目录：Server/Python 对应 `Host\`，KeelDeck 对应 `Deck\`，Modeler 对应 `Modeler\`，
   Tools 对应 `Tools\`，运行库/OPC 对应 `Redist\`。`Host\keelhost.xml` 和 `keelhost.d\` 里现场改过的配置会随
   `Host\` 一起删掉，需要保留的话先备份。`Data\`（实例工程和数据）保留，安装目录空了才删。OPC Core Components
   和 VC++ 运行库不卸载。
5. 删除登记过的快捷方式（只删公共桌面和公共开始菜单下的），`Programs\FrontAPC\` 空了就删。
6. 只在登记了 `ToolsPathAdded=1` 时从 PATH 删去 `<安装目录>\Tools`，写回后再读一遍确认已经没有这一项。
7. 先删卸载项，最后删 `HKLM\Software\FrontAPC`，每个都确认已经删掉。
8. 删掉 `FrontAPC.install`。这一步删不掉只记日志：登记已经没了，它不再证明什么，也不妨碍以后装回这里。

失败与重试：第 1–7 步任何一步失败，卸载就停在那一步并报错，静默卸载的退出码为 1。登记（第 7 步删卸载项之后
失败时除外，那时只剩 `Software\FrontAPC`，卸载程序照样能再跑）和卸载程序本身都保留，排除原因后重新运行卸载程序
即可，已经完成的步骤会跳过。
KeelDeck 的用户设置（`HKCU\Software\FrontAPC\FrontAPC`，有子键）保留，与 KeelBaseSetup 相同。

## 构建

打包机需要 Visual Studio（v145 工具集）、7-Zip（在 PATH 里）、Windows x64 Python 3.13、Qt 6.10.3 msvc2022_64。
先编好下面这些（x64 Release）：

| 输入 | 来源 | 参数（默认值） |
|---|---|---|
| KeelHost.exe、zce.dll 及依赖 | `hosts/KeelHost/KeelHost.sln` | `--host-dir`（`hosts/KeelHost/bin/x64/Release`） |
| `kbase_client.dll` | `hosts/KeelHost/KeelHost.sln` 编出的 `modules/KeelBase/kbase_client.dll`（放进 `Host\`，供 FrontSensor 对接外部 KeelBase） | `--kbase-client`（`<host-dir>/modules/KeelBase/kbase_client.dll` 或 `<host-dir>/kbase_client.dll`） |
| FrontSensor 模块 | `modules/FrontSensor/backend/libsoftsensor_module.vcxproj`、`frontsensor_scripthost` | `--module-dir`：`kh_frontsensor.dll`、`module.xml`、`frontsensor_scripthost.exe` |
| 命令行工具 | `backend/cli`、`backend/tools` 的 vcxproj | `--fs-bin`：`frontsensorctrl.exe`、`frontsensor_paracmp.exe` |
| Python 标准库 | python.org 的 Python 3.13 x64 | `--python-dir`（运行本脚本的 Python） |
| KeelDeck 部署目录 | `apps/KeelDeck`：`keeldeck_core` 必须关掉 KeelCon 登录（`/p:KeelDeckEnableKeelConSignIn=false` / `-DKEELDECK_ENABLE_KEELCON_SIGNIN=OFF`）；`SoftSensorPlugin` 由 `modules/FrontSensor/plugin` 编；再用 `tools/package_windows.ps1 -Branding <本目录>/dist/branding-frontapc.ini` 装配（只带 `SoftSensorPlugin`，不带 `KeelBasePlugin` 和 `Deck\kbase_client.dll`） | `--deck-dir` |
| 离线建模工具 | `cmake -S modules/FrontSensor/modeler`（Ninja，Release，链 KeelDeck 的 libQWT） | `--modeler-exe`（必填）、`--modeler-ts` |
| Modeler 的 Qt | Qt 6.10.3 msvc2022_64 | `--qt-dir`（默认 `C:\Qt\6.10.3\msvc2022_64`） |
| OPC 核心组件 | `apps/KeelDeck/bin/x64/Common/opc` | `--opc-dir` |
| VC++ 运行库 | Visual Studio 自带的 `vc_redist.x64.exe` | `--vc-redist` |

```
python build_FrontAPCSetup.py --version 1.26.12.41 --module-dir <...> --fs-bin <...> --deck-dir <...> ^
    --modeler-exe <...>\FrontSensor.exe --modeler-ts <...>\FrontSensor_zh_CN.ts --platform-toolset v145
```

不再需要 KeelBase Guard 加壳、`KEELBASE_BUILD_ROOT_DER` 根密钥、liblock 或 Node.js。

脚本依次做这些事：

1. 编 UnInstall.exe，并检查它的调试记录只写 `UnInstall.pdb`，不带打包机上的目录（Release 链接加了
   `/PDBALTPATH:%_PDB%`；Install.exe 同样处理）。
2. 把各组件暂存到 `bin\stage\<包>\`，Modeler 用 windeployqt 部署，编译 `.qm`。收集范围是固定的：
   - Python 只收 `Lib\`、`DLLs\` 下的标准库，不收 site-packages、test 等；
   - Deck 只收 package_windows.ps1 部署出来的那几个子目录，拒绝 `KeelBasePlugin.dll`、`Deck\kbase_client.dll`
     及多余目录，并检查敏感后缀与 `Deck\license\` 白名单。
3. 检查以下各项，有一项不过就失败：
   - OpenSSL 成对、同版本、不低于 3.5.6；
   - 所有 EXE/DLL（含 `Host\kbase_client.dll`）的导入都能解析；
   - `module.xml`；
   - `Host\modules\` 里只有 FrontSensor 和 WinPy313；
   - 种子端口符合 `PORT_PLAN`（控制面 7840、事件 7841、fs01 7845）；
   - `KeelHost.exe module check` 要输出 FrontSensor 模块和 fs01 实例均 `ok`；
   - KeelDeck 只带 SoftSensorPlugin，`keeldeck_core.dll` 已编译期关闭 KeelCon 登录，`branding-frontapc.ini` 里
     `[KeelCon] AccountButton=false`；查的是 stage 里那两份（就是要压进 KeelDeck.7z 的），再把它们的“大小:FNV-1a”
     写进 `Install.lua`，供安装最后的提醒用。
4. 打 7z 包并核对包内成员。编 Install.exe，在它的临时副本上做三项核对：版本号、调试记录、**全部 7 个**内嵌包
   与本次打出的包逐个比 SHA-256。核对都通过后，再把安装包放到 `bin\x64\Release\`。
5. 在安装包旁边写 `FrontAPCSetup_<版本>.manifest.json`，内容包括：
   - 本次用到的各输入的路径、文件版本、SHA-256；
   - 7 个包和安装包的 SHA-256；
   - 打包仓的提交号，以及整个仓库（不只本工程，安装程序也编 `libsrc\`）有没有未提交的改动，有就列出文件。发布用的
     安装包必须从干净工作树构建，`setup_tree_modified` 为 `false`；
   - 其他构建产出的二进制里，调试记录带打包机目录的那些。

   这份清单不随包发布。

导入检查是静态的，查的是导入表在打包机上能否解析。打包机上有的 System32、Python、Qt、VC 运行库，在目标机器上
未必一样，动态加载的依赖也查不到（外部 `kbase://` 要的 `kbase_client.dll` 显式放进 `Host\`）。这些还要靠在干净机器上实装验收。
7z 包、暂存目录、安装包和清单都不入库。

## 测试

```
lua tests/test_frontapc_setup.lua
```

用桩替代 `installx.*`（桩沿用 `tests/test_keelbase_setup.lua`），共 686 个用例。另有：

```
python tests/test_build_frontapc_setup.py     构建脚本：Deck 只带 SoftSensorPlugin（拒绝 KeelBasePlugin 和
                                              Deck/kbase_client.dll）、无登录 keeldeck_core.dll 与 branding.ini
                                              规范校验（含 PySide6 QSettings 差分）、stage 指纹、Host/kbase_client.dll
                                              与 Host/modules 模块限制、敏感后缀与 license 白名单、PORT_PLAN（20 个用例）
tests/test_hostvm_config.cpp                  框架的 HostVMSubvmTypes（gtest，与其他 C++ 用例一样单独编）
```

覆盖的内容：

- 默认选择与组件依赖；
- 目录归属：
  - 只装建模器、选 KeelBase 根目录时直接失败，不改权限、不停进程、不写注册表；
  - 拒绝其他产品目录下的路径和有外来文件的目录，只有 `Data\`（和卸载留下的标识）的目录可以装；
  - FrontAPC 的旧登记指向其他产品的目录时，不论有没有标识都拒绝；登记目录里没有相符标识、服务又不在这里时拒绝；
    标识丢了但登记的服务运行的是本目录时按升级处理并补写标识；
  - 解压前就写好登记和标识，中断后可以修复；标识写不进去不解压；
- 服务名固定：`/service=` 写别的名字直接失败；登记了别的服务名时安装和卸载都拒绝；登记了 FrontAPC 的安装先修复
  再卸载，会删掉 FrontAPC 服务，不留服务；
- 服务归属：早期版本的 FA2 服务在登记里丢了名字时，修复和卸载连续运行都拒绝、FA2 不受影响；FrontAPC 与 FA2
  同时引用 `Host\`、包装服务在参数里引用 `Host\`、服务名读不出（有没有服务都一样）、缺服务名而 FrontAPC 引用
  `Host\`、列不出服务、过期登记写着 FA2、全新安装的目标被 FA2 引用，都在改动任何东西之前失败；缺服务名且没有
  任何服务引用 `Host\` 时照常卸载；
- 服务路径的写法：`%SystemDrive%` 等环境变量、带引号和参数、不带引号带参数、只在参数里出现、`Parameters` 子键、
  正斜杠和大小写、8.3 短名、段尾的点、`\\?\` 与 `\??\` 前缀、`C$` 管理共享、`REG_MULTI_SZ`、非 ASCII 服务名都算引用，
  安装和卸载都拒绝；`.`/`..` 路径段（含紧跟盘符的 `..`、连续两个 `..`）、重复分隔符、目录名里的空格和单引号解析后
  指向 `Host\` 的拒绝；原文写着 `Host\` 的，后面再用 `..` 退出去也拒绝（只多算不少算）；程序路径后面跟着
  `--log ..\..\..\Logs` 这类相对参数、一个值里有多条路径时，每条路径单独解析，参数里的 `..` 抹不掉前面的程序路径；
  解析后落到 `HostBackup\` 的、后面相对参数里出现 `Host` 的不算；别的服务里的未展开变量（包括别的盘上的日志路径 `D:\Vendor\%VENDOR_INSTANCE%\Logs`）不算引用、写进日志，
  同一个值里另有指向 `Host\` 的路径时照样拒绝；`HostBackup\`、`Host.old\`、`Host-2\`、
  `Host.exe`、别的目录下的 `FrontAPC\Host`、别的盘、显示名里的 `%变量%` 都不算，照常卸载、升级，那个服务不动；
  服务清单输出有多余行、计数不对、缺结尾、结尾后还有行、被截断、超时、退出码非 0、缺或多出 `FrontAPC` 记录时都拒绝；
- 同名服务：`FrontAPC` 的 `ImagePath` 写成 `%SystemDrive%`（带不带引号）、8.3 短名、正斜杠加大小写、`\\?\` 前缀
  或普通路径时，卸载（停着的和运行中的）都停服、删服、再删 `Host\`，升级照常；`%SystemDrive%` 的服务能证明登记；
  `%SystemDrive%` 写法的旧 `HostVM.exe` 服务就地改配；`FrontAPC` 指向 `Host\` 里别的程序、经 `cmd.exe` 间接运行、
  未展开变量、`..`、重复分隔符、目录名里带单引号再 `..` 回来、引号不配对、没有 `.exe` 时，经包装程序在 `Parameters`
  里指向 `Host\` 时，以及 `Parameters` 里有 `..` 路径（哪怕解析到别处）时，安装和卸载都拒绝，卸载不删 `Host\`；
  指向别的目录的 `FrontAPC` 不停不删、`Host\` 照删，安装则拒绝；删 `Host\` 前的复查失败或仍有服务引用时不删程序目录、
  保留登记，复查失败的报错只在确实删了服务时说服务已删；装完后最后一次核对的扫描失败时安装报错，日志写明原因，同一次失败只记一次；
- 读不了的键：别的服务的服务键本身、`Parameters` 及其子键、自定义子键、`Security`，拒绝访问、读取出错、扫描期间
  消失，一律跳过并把完整键名和原因写进日志，安装和卸载照常；同一个服务读得到的值指向 `Host\` 时照样拒绝；
  `FrontAPC` 服务自己的顶层键拒绝访问或出错时，升级、全新安装、卸载都拒绝，界面是一句短报错，原因在日志里；
带单引号、中文和
  BMP 以外字符的安装目录也能正确传给扫描脚本；
- 组件默认值：同目录的过期登记不缩小默认选择，证明过的登记升级时保留原选择，`/components=` 优先；
- 只剩 `ToolsPathAdded` 或快捷方式记录的登记照样按旧登记清掉，PATH 里原有的那一项不被认领、卸载也不删；
- 单实例：已有一份时换目录被拒绝，第一份的登记保持不变；登记的安装已被手工删掉时不阻止新安装；
- 旧登记换新：新记录只有本次的组件，不继承旧的 Server 和 PATH 归属，旧的 PATH 项和快捷方式删掉，换一个安装 ID；
  之后卸载不删没登记的 `Host\`、不删不是自己加的 PATH 项、不结束没登记组件的程序；
- 登记写入：服务名、组件、卸载项写不进去时失败；PATH 记录写不进去时撤掉刚加的 PATH 项；
- 解压前停干净：服务停不下、脚本宿主或 paracmp 关不掉时不解压；
- VC++ 运行库、OPC 核心组件装完仍不可用时报失败，此时安装已登记、可修复；
- PATH 只登记本安装程序新加的那一项；
- 路径写法：短文件名、`..`、`.`、结尾点或空格、`\\`、UNC 都拒绝；
- 服务归属检查、fs01 片段、服务显示名和描述、注册表只写 `Software\FrontAPC`、快捷方式及其记录；
- fs01 的固定端口：新装和修复生成的片段是 7845（随包模板）；升级时早先的 `vmport="0"` 改成 7845、记日志、在服务启动前、
  其余文字不变（CRLF / LF、制表符缩进、BOM、现场加的注释、属性跨行和 `=` 两边的空白都不影响）；只认安装包写出的形状：
  现场改过的值（7846、22600、空值）、没有 vmport、重复的 vmport、单引号、属性顺序不同、多出属性、CDATA 或嵌套元素里的
  声明、XML 声明、别的根元素、没有 fs01、fs01 重复、类型不对、注释没闭合、片段读不懂、KeelHost 的读取结果不一致、
  fs01 在现场别的片段里都不动、记原因；重跑不再改写；写不进去、读不出来只记日志、安装照常，重跑补上；`hostvm.d\` 迁来的旧片段同样改；
  端口被占（服务起来后又停下）时报错，提示和日志列出 7840、7841 和 7845，安装程序不自己探测端口；
- 无内置 KeelBase 及旧版升级退役：首次安装不生成 030 片段、不写 `kbase_server.json`、不写 `KeelBaseArchivePending`、
  不调用 `frontsensorctrl`，`Host\kbase_client.dll` 就位；从内置 KeelBase 旧版升级时清理 `Host\modules\KeelBase\`、
  只含 KeelBase 实例的 `030-kbase.xml`、旧模板及 `Deck\plugins\KeelBasePlugin.dll`、`Deck\kbase_client.dll`，完整保留
  `Data\kbase01\`，含非 KeelBase 实例或不可解析的 `030-kbase.xml` 保留并记警告，清理失败在启服前报错，仍结束残留的
  `keelbaseguard.exe`；仅清空指向本机退役 `kbase01` 的 `archiveUri` 并删除旧 `KeelBaseArchivePending`，用户外接的
  `kbase://` / `tsdb://` 地址原样保留，后续常规升级不再查询 `frontsensorctrl`；
- 卸载：
  - 只删登记过的组件的目录，只结束登记过的组件的程序；
  - 没有登记、登记读不出、缺 `Common.Runtime`、登记了别的服务名、标识不符时什么都不删、什么都不结束；
  - 服务停不下、删不掉、残留进程或 KeelDeck 关不掉、目录删不掉、PATH 写不回、注册表键删不掉时都报错，登记保留，
    重跑一次能卸完；
  - PATH 只删自己加的那一项，`Data\` 保留，其他产品的服务和键不碰。

## 已知限制

- `keeldeck_core.dll` 里还留着一些不显示的 KeelCon/TaijiMPC 字样：内嵌翻译里的原文、TaijiMPC 专用菜单
  （`Export TaijiMPC5 Project`，FrontAPC 的品牌下不显示）、`keelcon.com` 常量。`Deck\license\SOURCE_DOWNLOADS.md`
  提到 `bin/x64/TaijiMPC6`，这是 KeelDeck 仓库的合规说明。这几处都要改 KeelDeck，安装包没动。
- `Host\` 和 `Tools\` 里的 `libpq.dll`、`libintl-9.dll`、`libiconv-2.dll`（zce.dll 依赖）带着杭州泰极豫才软件有限公司的
  Authenticode 签名，文件属性的“数字签名”页能看到。KeelHost.exe、zce.dll、FrontAPC.exe 等其余二进制不签名；
  FrontAPC.exe 的版本资源由 KeelDeck 的 `tools/package_windows.ps1` 在打包时按 `branding-frontapc.ini`
  改写为 FrontAPC，FrontSensor.exe 的是 ZJU / FRONT-Sensor。
- 实例端口 7845 被别的程序占着时，KeelHost 服务照常运行、fs01 起不来，也不会自己重试，安装仍报成功，只有实例日志里有
  `EADDRINUSE`。按 Owner 的决定，安装程序不加端口探测、不加新的失败条件；升级后按“fs01 的实例端口”里的“升级验收”核验 fs01。
- Python 只有标准库：脚本沙箱只允许标准库模块，所以不带 TaijiMPC6 那份 WinPy313 的第三方包。
- 不签名，也不接 KeelLock，与 TaijiMPC6 相同。FrontSensor 没有授权检查。
- 建模器主线上的 `FrontSensor_zh_CN.ts` 还没有译文，界面是英文。
- 路径比较在 Lua 里按文本做，大小写只按 ASCII 折叠。短文件名、`..` 等写法已经在入口拒掉，但只差非 ASCII 字母
  大小写的两个写法仍会被当成两个目录：升级时会被误拒（安全的方向）；与其他产品目录的重叠检查也可能漏掉
  这种写法。要彻底统一，需要框架提供按 Windows 规则规范化路径的接口（`GetFinalPathNameByHandle`），本次没改框架。
  原生卸载程序判断自己是否在登记目录里时用的是 `std::filesystem::equivalent`，不受影响。
- 服务归属检查认不出经由目录联接（junction）、符号链接或 `SUBST` 盘指向 `Host\` 的服务；环境变量按安装程序自己的
  进程环境展开，与服务控制管理器用的系统环境只在用户级变量上可能不同。PowerShell 不可用的系统上安装和卸载都会
  按“列不出服务”拒绝。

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

### 评审 Round 1 修复后复测（2026-12-24，同一台机器，HostVM、KeelBase 服务全程 Running）

- **拒绝不属于 FrontAPC 的目录**：以下三种都是退出码 1，注册表不写，目标目录不建：
  - `/s /path=C:\KeelCon\KeelBase /components=FrontAPC.Modeler`：KeelBase 根目录的 ACL 和文件列表（含修改时间）前后一致，没有建 `Modeler\`；
  - 装进有外来文件的目录；
  - 装进 `C:\TaijiControl\FrontAPC`：日志提示与 `C:\TaijiControl` 重叠。
- **首次安装**：先在系统 PATH 里加了 `C:\FrontAPC\Tools`，再 `/s` 安装。退出码 0，服务 Running，fs01 deployed。
  7 个组件都登记了；PATH 那一项原来就有，所以没有登记 `ToolsPathAdded`。
- **单实例**：
  - `/s /path=<另一目录>`：退出码 1，目录没建，登记仍是 `C:\FrontAPC`；
  - `/s /service=FrontAPC2`：退出码 1，没有 FrontAPC2 服务，原服务照常 Running（Round 3 起服务名固定，
    这个参数总是失败）。
- **升级**：`/s` 退出码 0，服务进程换了（PID 35160 → 15332），Running。日志里 VC++ 运行库、OPC 两半都按检查跳过。
- **卸载失败与重试**：
  - 另一进程独占打开 `Deck\branding.ini` 时 `UnInstall.exe /s` 退出码 1。服务已删、`Host\` 已删，`Deck\`
    删不掉就停在这一步，登记、卸载项、快捷方式、卸载程序都还在。
  - 释放文件后再运行卸载，退出码 0，只剩 `Data\`，登记、卸载项、快捷方式、开始菜单目录都清掉。
  - 原来就有的 PATH 项没有被删。
- **构建**：
  - UnInstall.exe、Install.exe 的调试记录只写文件名（`UnInstall.pdb`、`Install.pdb`）；
  - 7 个内嵌包逐个核对 SHA-256 一致，清单里列出了 94 个带打包机目录的外来二进制。
- **没测**：
  - 服务停不下、服务删不掉（标记为删除）、VC/OPC 装完仍不可用：本机造不出这些情况，只有 Lua 用例覆盖；
  - 干净机器上的实装。

### 评审 Round 2、Round 3 修复后复测

结果和最终安装包的清单（打包提交号、各包 SHA-256）不写进本文件：安装包从提交后的干净工作树构建，复测结果
写回本文件会让 HEAD 与打包提交不一致。

### 自带 KeelBase 的实测（2026-12-24，同一台机器，HostVM、KeelBase、KeelRto 服务全程 Running、PID 不变）

用受保护包（`keelbase_engine: protected`）测安装、升级、卸载；KeelBase 读写和 fs01 归档用同一提交的开发包
（`-dev`，普通引擎）测，原因见下。

- **从 #38 的 1.26.12.24 升级**（本机原有的安装，和另起的干净目录各一次）：退出码 0；生成 `030-kbase.xml` 和
  `Data\kbase01\kbase_server.json`；fs01 的归档地址从空变成 `kbase://127.0.0.1:7840/kbase01`，待办标记清掉；
  KeelHost 起在 7840/7841，kbase01 起在 7844；没有授权时守护程序停在激活等待（“cannot identify license directory”）。
- **再跑一次同一个包（修复）**：保留已有的 030 片段；现场把归档地址清空后修复，仍是空的，不再改。
- **全新安装**（空目录、`/path=`）：同上，030 片段 `vmport="7844"`，端口种子、默认归档都对。
- **卸载**：退出码 0；服务、`HKLM\Software\FrontAPC`、`Host\`、`Deck\`、`Modeler\`、`Tools\` 都删掉，
  `Data\`（含 `kbase01\`）保留，没有残留进程，PATH 没有 FrontAPC 的项。
- **KeelDeck**：`--self-check-icons` 加载 2 个插件（KBase、SoftSensor），注册 FrontSensor 和 KeelBase 两种工程类型。
  没有工程时，菜单、工具栏都没有 KeelCon 登录或授权入口；连上 127.0.0.1:7840 后看到 `fs01(已部署)` 和
  `kbase01`，打开 kbase01 显示“待激活”，“设置 → 授权管理”里才有“登录 KeelCon 账号”和导出申请 / 导入授权。
- **授权**：按 Owner 的安排，测试时把官方 kbase01 的授权文件复制到 FrontAPC 的 `Data\kbase01\license\`，测完立即删除，
  官方文件的 SHA-256 前后一致。受保护引擎不认这份授权：当前 KeelBase Guard 要求软件授权带 CRL 锚点
  （`kbase.crl.state`），只能经 keelcon.com 签发的 `.kbas` 回执重新激活后生成；官方实例跑的是更早的 Guard，没有这个文件。
  所以 KeelBase 读写和 fs01 归档改用开发包测：普通引擎认这份授权（tier=Pro、source=software），REST 7842、数据 7843 起来。
- **KeelBase 读写**：`kbasecli --zmis-host 127.0.0.1:7840 kbase01` 写 3 个点、flush、按时间段查询和 latest 都读回原值。
- **fs01 经 kbase 读写**：fs01 加一个软测量（ANN 模型，3 个输入），数据源和归档都指向 kbase01，输入绑 kbase01 的位号；
  运行后 `datasource : ok (kbase://kbase01 @ 127.0.0.1:7840)`、`archive : online (written 88, dropped 0)`，kbase01 的位号
  目录里出现 `ss.fs01.t1.*`，`his export` 读回 40 个点。测完停掉运行、恢复 fs01 原配置。
- **没测**：带有效授权的受保护引擎（需要在 keelcon.com 上重新激活）、离线激活的完整流程、干净机器上的实装。
