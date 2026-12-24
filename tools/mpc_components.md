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
