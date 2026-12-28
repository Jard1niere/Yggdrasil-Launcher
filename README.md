# Yggdrasil

Yggdrasil 是一款为 Apple 芯片 Mac 做的 Minecraft Java 版服务端面板。想把 Mac mini 放在桌角开服，平时只看一眼在线人数？从面板启动一次，退出 App 后朋友们也能继续玩。下次打开，面板会接回控制台。

[下载 macOS 版](https://github.com/Jard1niere/Yggdrasil-Launcher/releases/latest) · [Minecraft EULA](https://aka.ms/MinecraftEULA)

![正在运行的 Valhalla 实例，左侧为银色世界树，右侧为实时控制台](docs/screenshots/console.png)

## 第一次开服

1. 准备一台运行 macOS 14 或更新版本的 Apple 芯片 Mac。安装与核心匹配的 ARM64 JDK。常用组合是 Minecraft 1.20.1 配 Temurin 17，1.20.5 至 1.21.x 配 Temurin 21。NeoForge 安装器还需要 JDK 21。
2. 打开 DMG，把 Yggdrasil 拖进“应用程序”。发行包采用本地签名，尚未经过 Apple 公证。首次启动若被拦截，核对下载来源和发布页的 SHA-256 后，可在“系统设置 → 隐私与安全性”里选择“仍要打开”。
3. 在“服务端源”中点“新建实例”。已有服务器的话，先停服并做好备份，把整个实例目录放进 `~/Developer/MinecraftServer/instances/`，重新打开面板后从左上角切换。每个实例独占一个子目录，核心和 `server.properties` 放在该目录第一层。
4. 选核心、游戏版本和构建。装模组可选 NeoForge 或 Fabric，插件服可选 Paper 或 Purpur，混合服可选 Mohist。下载列表来自各项目的官方接口，离线时可查看已缓存的版本。切换核心前请核对模组和存档的兼容性。
5. 选好内存，点“启动服务器”，阅读并同意 EULA。等状态变成“运行中”，同一台 Mac 用 `127.0.0.1:25565` 加入，局域网里的朋友用控制台显示的地址。如果改过端口，请使用实际值。

## 日常管理

**开关服。** 要离开面板，直接退出 App 即可。服务器由独立进程托管，开服期间请让 Mac 保持唤醒。要关服，点“停止服务器”，等状态变为“已停止”。面板会先请求同步保存。大型模组服保存可能较慢，请给它时间完成。

**接管已有进程。** 打开相应实例后，面板会核对 Java 路径、工作目录、启动参数、世界锁和监听端口。手动启动的服务保留原控制台，面板能查看状态、停服和重启。需要输入指令时请用原控制台，或通过面板重启一次转为托管模式。

**查看玩家。** 点击菜单栏图标查看运行时间、Java 进程内存和在线名单。Java CPU 的 100% 代表一个逻辑核心，下方另列整机占比。点“踢出”或“封禁”可填写原因，外部服务可复制指令。玩家管理页还能查历史记录、设置限时封禁和解封。

<img src="docs/screenshots/menu-status.png" alt="菜单栏中的进程资源和在线名单" width="386">

**在线时长。** 打开“玩家管理 → 玩家列表”，每位在线玩家旁都会显示“本次在线”。重新打开面板时，Yggdrasil 会从日志找回进服时间。如果进服日志已经轮换，列表会用“至少”标出能确认的时长。

切到“累计时长”，在右上角选择 Minecraft 版本，就能按时长查看玩家排名和全服合计。开服期间也能查看其他版本。面板每 30 秒读取一次世界存档里的历史统计，同一版本下按玩家 UUID 汇总，刚玩过的时间会在服务器保存后计入。跨版本升级的世界按最后保存的版本归类。

**管理模组。** 停服后打开“模组管理”，搜索 Modrinth 或导入本地 JAR。搜索会按当前版本和加载器筛选。安装前先看依赖，客户端也要安装需要两端一致的模组。

**备份和恢复。** 停服后进入“世界与设置”，选中世界点“备份世界”。ZIP 在实例的 `backups/worlds/` 下。备注会替代列表里的文件名，原文件名保持原样。备注存为 macOS 扩展属性，拷到其他文件系统后可能丢失。恢复前面板会先备份当前世界。

![世界与设置中的备份、备注和恢复](docs/screenshots/worlds.png)

**公网连接。** 使用 SakuraFrp 时，请从服务商获取 macOS ARM64 版 frpc，把可执行文件放在 `~/Library/Application Support/Yggdrasil/frpc/frpc`。在“穿透设置 → 账号与选项”保存访问密钥，选择指向游戏端口的 TCP 隧道，启动后点“检测状态”。密钥以本地配置文件形式保存在这个目录中，分享日志或配置时请留意隐私。

<details>
<summary>更多界面截图</summary>

![玩家管理](docs/screenshots/players.png)
![服务端源](docs/screenshots/cores.png)
![本地模组](docs/screenshots/mods.png)
![穿透设置](docs/screenshots/tunnel.png)

</details>

截图采用演示实例、示例地址和模拟监控数据。发行包只含面板、托管进程、菜单栏助手和界面资源。Java、服务端核心、模组和穿透客户端需单独安装。

## 从源码构建

安装支持 Swift 5 模式和当前 macOS SDK 的 Xcode Command Line Tools，在仓库根目录运行以下命令。

    ./MohistControl/build.sh
    open MohistControl/Yggdrasil.app

构建脚本会编译三个可执行程序并进行本地签名。个人构建可用环境变量 `YGGDRASIL_FRPC` 指定已有的兼容客户端。需要制作带安装背景的磁盘映像时，在 Python 虚拟环境里运行以下命令，产物位于 `dist/`。

    python3 -m pip install dmgbuild==2.0.0
    python3 tools/package.py

可选的命令行工具读取面板当前选中的实例，支持 `python3 tools/modctl.py list` 和 `python3 tools/modctl.py search jei`。

项目源码和构建脚本采用 GPL-3.0。Minecraft、Java、服务端核心、模组和第三方客户端分别遵循各自的许可条款。[许可证](LICENSE)
