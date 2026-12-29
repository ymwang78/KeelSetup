# Windows MPC 组件检查

两版正式构建都从仓库同级的 KeelSetup/tools/mpc_components.py 检查发布源。使用 Python 3.13、7-Zip 和 Windows OpenSSH。在发布机为 121.40.220.135 配置可信主机密钥及已有只读登录权限，使用 SSH 配置的用户名，或在当前进程设置 TAIJI_RELEASE_USER。需要非交互读取 /root/downloads/windows 的 ls、sha256sum 和 cat 权限。不要把密码、私钥或登录令牌写入脚本。组件源是 download.tjcontrol.com 对应的正式下载目录。

每次先读远端目录和 SHA-256。本机缓存放在 %LOCALAPPDATA%/TaiJiMPC/component-cache，按内容哈希命名，命中时也重新校验。无网络、权限不足、缺少配对包、校验不通过时构建以非零状态停止。不要跳过检查或直接把独立版覆盖到打包目录。

- Tai-Ji Data 使用同日期最新 Windows integrated/standalone 配对。完整保留 integrated 的 19 个文件（含 6 个 VC DLL、配置模板和服务批处理），只从 standalone 选取 WinPy 发行包。首次转换只接受已知的 13 文件旧版。新增文件、同版异内容和未知本地输入需显式审核。两版在编译安装器前用 --verify-client 回读归档，逐文件核对官方包。安装时保留已有 config.ini。
- pySimulator 使用同版本 2.x 配对，只管理列出的启动器和服务二进制，保留 MPC 侧的配置和批处理。
- 对应独立包只提供 WinPy313 中的五个发行包。核对 METADATA、WHEEL、RECORD、PE 架构和依赖。保留较新本地版本，同版本代码不同、ABI 或依赖变化需人工审查。用临时副本更新 Install/res/WinPy313.7z，测试并回读后再替换。--rebuildAll 在 pip 步骤之后用 --rebuilt-candidate 比较暂存包、现有安装资源和服务端版本。拒绝降级、同版本代码差异或依赖变化。候选包检查成功后，调用方才原子替换原 WinPy313.7z。
- PostgreSQL 17.7 / TimescaleDB 2.24.0 和数据目录共同锁定，服务端 ZIP 与本地 7z 的哈希来自 3970 个解包文件逐一相同的快照。新数据库快照需单独验证迁移。HASP Tools 的 RUS 8.0 和 Sentinel 命令行 8.31 为已审基准。两版 Lua 要求的已签名 Thales 10.33 来自 TaiJiMPC5/bin/Win32/Common/hasp，禁止用 8.31 降级。
- 主程序、宿主、辨识 Worker、旧 OPC 模拟器按本地产品工程和清单构建。MPC 顶层的单独 CLI 工具、其他产品及独立版运行环境不得混入。微软运行库沿用 Stage-VcRedist.ps1 的签名和配对检查。

可在 apps 下单独运行检查。命令会更新本地打包输入，不上传文件。

    python KeelSetup/tools/mpc_components.py TaiJiMPC5/bin/Win32 KeelSetup/projects/TaijiMPC/Install/res
    python KeelSetup/tools/mpc_components.py KeelDeck/bin/x64 KeelSetup/projects/TaijiMPC6/Install/res
    python KeelSetup/tests/test_mpc_components.py

## 安装目录权限

| 目录 | 归类 | 安装包的处理 |
|---|---|---|
| TaiJiDataSvc、TaiJiDataClient（含 log）、TaiJiPYSim | 第三方：发布服务器官方包原样打包 | 不设置权限，继承安装根目录 |
| TaiJiDataSvc\data | 数据库目录（密码哈希、pg_hba.conf） | 例外：首次安装时设为普通用户不可读；已有的保持现有权限（恢复加固过的根目录之前也会设为不可读） |
| Common、Uninstall、WinPy313、Tools、TaijiHost6、TaijiMPC6、迁移中的 HostVM / KeelHost、现场在 keelhost.xml 里改到安装根目录下其他位置的宿主工程目录 | 按自研处理（含混装目录） | MPC6 安装包加固：关闭继承，SYSTEM / Administrators 完全控制，Users 只读；keelhost.d、hostvm.d 不给 Users 任何权限 |
| TaiJiDataClient\config.ini | DataCollector 以当前用户身份保存采集配置 | 例外：两个安装包每次安装（不论选了哪些组件）都在解压后给 Users 加“修改”权限。只放开这一个文件，TaiJiDataClient 目录和其他文件仍按继承；文件不在时不新建，以免空文件被当成现场配置、下次安装不再放官方文件 |
| TaiJiMPC5\TaiJiMPC.ini、TaiJiMPC5\log | 客户端以当前用户身份写的配置和日志 | 例外：MPC5 安装包每次安装都给 Users 加“修改”权限，没有就新建。TaiJiMPC5 目录本身不放开，普通用户仍不能往里放 DLL |
| TaijiHost5、迁移中的 HostVM5 | 自研 | MPC5 安装包按同样方式加固 |
| TaiJiMPC5_Projects | TaijiHost5 以 SYSTEM 身份加载的工程 | MPC5 安装包每次安装时加固，里面有普通用户的文件就拒绝安装 |
| TaiJiMPC_Projects | 客户端默认的工程目录，TaijiHost6 以 SYSTEM 身份加载 | 例外：继承安装根目录，再给 Users 加“修改”权限（含已有的文件和子目录）。普通用户因此可以让 TaijiHost6 以 SYSTEM 身份加载自己的工程，这个风险主人已接受（2026-12-25） |
| TaiJiOPCSim | 旧 OPC 模拟器与示例 `.ojp` 工程目录（`ojp\Distillation.ojp`） | 例外：继承安装根目录，再给 Users 加“修改”权限（含已有的文件和子目录，跳过链接、硬链接和现场关闭继承的子项）。MPC5 安装包新建或升级时放开，MPC6 安装包在其已存在时放开（不新建空目录），两者均不再加固。安装器/卸载器不再以管理员身份执行 `TaiJiOPCSim.exe -RegServer/-UnRegServer`，改为直接读写/删除 COM/DCOM 注册表项；因 `TaiJiOPCSim.exe` 以 `Interactive User` 注册，管理员登录桌面并触发 COM 激活时仍存在普通用户替换该目录下程序/DLL 后的提权风险（需主人知悉并权衡）；另注意卸载最后一个产品时会删除整个 `TaiJiOPCSim` 目录（含用户保存在内的 `.ojp`，与卸载保留的 `TaiJiMPC_Projects` 不同） |
| 安装根目录 | 共用 | 不加固，新建时也保留 Windows 默认权限 |

实现在 libsrc/InstallXpress/install_base.lua。旧版安装包留下的加固，两个安装包每次运行（不论选了哪些组件）都会这样处理：

- 第三方目录（VENDOR_DIRECTORIES 及列出的子目录）：权限与旧安装包写入的完全一致、且所有者可信时，恢复继承。现场自己设置的权限不动，所有者仍是 Administrators，失败只记日志。
- 安装根目录：旧版 MPC5、MPC6 安装包新建它时都会加固。权限与之完全一致时恢复继承。恢复前先逐个加固已有的自研程序目录，并把 TaiJiDataSvc\data 设为普通用户不可读，因为它们可能只靠根目录保护；有一个加固失败，根目录就保持原样并记日志。
- 根目录下的其他目录（例如现场自建的目录），如果原来只靠根目录变成只读，会随根目录恢复为 Windows 默认权限。
- MPC5 安装包新建自己带的 Common、WinPy313、Tools、TaiJiMPC5 时会逐个加固。未加固的根目录下已有的这些目录保持原样，因为现场的普通用户可能在里面建过文件。
- 根目录不加固后，普通用户可以抢先在里面建同名目录。因此本次要写入的目录（自研和第三方）如果是链接，或所有者不是管理员、SYSTEM，两个安装包都会拒绝安装，不改动它。TaiJiMPC_Projects 与 TaiJiOPCSim 例外：不因普通用户所有者拒绝安装；但 MPC5 解压前若打开 `TaiJiOPCSim` 失败（含目录本身或内部存在重解析点、同名文件占坑或访问/共享冲突），会直接拒绝安装并在 `/s` 静默模式下以失败退出，且解压过程本身也会拒绝安装目录下的任何重解析点。
- TaiJiMPC_Projects：旧安装包留下的加固先恢复为继承，再放开给 Users；不存在时，MPC5 安装包和选了 TaijiHost6 或 TaijiMPC6 客户端的 MPC6 安装包会新建它。它是链接时不改权限，里面的链接、硬链接和现场单独关闭了继承的子项也不改；失败只记日志。
- TaiJiOPCSim：旧安装包留下的加固先恢复为继承，再放开给 Users（含已有与解压后的文件和子目录）；MPC5 安装包在解压前后都会处理，MPC6 安装包在其已存在时不论勾选了哪些组件都会放开（不存在时不新建）。它是链接时不跟随，里面的链接、硬链接和现场单独关闭了继承的子项也不改。
- 旧安装包加固 TaiJiDataSvc 中途中断、连 Users 只读都没有恢复的，保持原样，以免露出 data。

Windows Server 默认不允许普通用户修改管理员创建的文件，恢复继承后普通权限的 DataCollector 仍改不了安装包解压出来的 config.ini，因此两个安装包都单独放开它。TaiJiDataCollector 服务以 LocalSystem 身份读取同一个文件，也就是说普通用户可以改变服务的采集配置和日志目录。

官方 config.ini 没有填写 tag_csv_path，TaiJiDataCollector 服务注册后采集程序会立即退出，NSSM 随后把服务置为“已暂停”并定时重试。安装程序把这种状态视为服务已注册并运行，只在日志里提示；现场填好 tag_csv_path 并重启服务后即开始采集。
