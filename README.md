# 酒鬼女神修改器 · Pukey Goddess Trainer

**0.4.4 预览版**，用于《PUKEY GODDESS SHOT TRICK / 酒鬼女神的酒诡》的本地单人游戏。
提供 Windows Win32 界面、macOS 原生面板与共用 UE4SS Lua 后端。

[下载预览版](https://github.com/zengyiqian2014-boop/pukey-goddess-trainer/releases) ·
[版本限制](docs/LIMITATIONS.md) · [发布说明](docs/RELEASE_NOTES_0.4.4.md) · [许可](LICENSE)

Mac 版原生部分是控制面板；游戏仍通过 Wine/Sikarugir 运行，**不是游戏的 macOS 移植版**。
本包不包含游戏、Wine、D3DMetal、Steam 或玩家存档。Windows 一键包附官方 UE4SS v4.0.0 最小离线前置及原许可；安装前校验固定文件清单与 SHA256。

## 验证范围

| 项目 | 当前状态 |
| --- | --- |
| 游戏构建 | Steam app `4150720`、public build `27229662`、UE `5.8.4`、Windows x86_64 Shipping |
| 后端现场 | Apple Silicon M1、Wine/Sikarugir 11、D3DMetal 4 环境验证过本文列明的读回；其它环境未保证 |
| macOS 面板 | macOS 14.6+，universal `arm64 + x86_64`；完成隔离界面/IPC 自测 |
| Windows 面板 | Windows 10 1703+ / Windows 11 x64；通过原生 MSVC 构建、原生界面检查及独立进程热键/单实例检查，**尚无真实 Windows 游戏实机验收** |
| Intel Mac 游戏 | 面板包含 x86_64 架构；游戏兼容层未在 Intel Mac 现场验证 |

Windows 安装器在原生 WinPS 5.1 和 PowerShell 7 各通过 55 项临时目录测试；见 [安装验收](docs/validation-windows-setup.json)。
Windows [原生界面验收](docs/validation-windows-ui.json)使用自有窗口及隔离模拟状态；CI 检查不代表实际 Windows 游戏运行验证。
Mac 隔离界面报告见 [validation-macos.json](docs/validation-macos.json)，其中游戏请求数为零。

## 功能

| 功能 | 实际范围 |
| --- | --- |
| 查看三杯酒度 | 在面板与胶囊显示当前左/中/右杯数值，不消耗卡牌 |
| 修改酒度 | 所选当前杯的基础值 `-99…99`，使用独立酒品副本；既有倍率仍参与实际结算 |
| 发卡、手牌上限 | 已启用的内置玩家卡牌白名单；每次新增 `1…99` 张，有效手牌上限 `1…1000` |
| 双方耐受 | 分别设置玩家/女神的 `AlcoholMax`，范围 `1…1000000` |
| 鬼币 | 设置后通过原生 getter 读回，界面以游戏实际接受值为准 |
| 酒鬼规则 | 显式读取 19 个已确认内置资源，报告可用/停用/失败；最多同时两条，关闭会结束原效果 |
| 规则数值 | 只显示已映射到实际活动能力、且经过审查的参数；不是每条规则的任意字段都可编辑 |
| 卡牌最高等级 | 当前已启用玩家卡牌升至游戏最高 3 阶；关闭模式后已升级等级保留 |
| 概率增强 | 只修改已核验的四类持有卡牌效果实例；错乱之钟使用已有女神双杯效果，不保证其它随机事件 |
| 醉酒度使用门槛 | 只覆盖三项酒精条件，逐张读回真实手牌原生阈值；保留封印、目标、费用、卡类型及行动阶段检查 |
| 选关 | 受支持构建可随时选择目标关卡；存取或切场时排队，普通模式执行原生剧情终止与重开链 |

`AlcoholMax` 是酒精耐受。独立生命 LP 仅在游戏提供有效玩家 LP 时开放；未找到女神独立 LP 支持。
最高等级会修改游戏进度；运行时概率/醉酒门槛开关关闭时只恢复仍属于本修改器的有效原值。
游戏更新或场景未就绪时，相关控件会灰显，并显示具体原因。

## 界面示意

胶囊中的 `12 / 34 / 56` 是离线演示值，不是游戏现场读数。

![Mac 胶囊离线演示](docs/capsule-macos.png)

面板图为离线未连接状态；可用功能由实际游戏状态决定。

![Mac 面板离线状态](docs/panel-macos.png)

`F5` 完全隐藏/恢复为收起胶囊，`F6` 展开/收起；Mac 媒体键模式可能需要配合 `Fn`。
收起胶囊大小为 72 × 228；隐藏或收起时释放展开面板的键盘焦点。
Mac 上 F6 只显示不激活应用的浮窗，点击输入框后才按需接收键盘；收起／隐藏通过 AppKit 释放焦点。
展开面板顶部、连接状态及“允许修改”下方固定显示三杯酒度横幅；滚动功能内容时仍可见。
横幅与收起胶囊使用同一份实时值，保留负数；缺杯、未连接或状态过期时显示“—”。

后端实际数值目标每 200ms 采样，面板每 200ms 更新；操作待确认时每 50ms 单独检查 ACK。
当前 Mac/Wine 的三次只读通信往返为 99～181ms，20 次状态发布间隔为 230～270ms。
这是一次现场测量，受游戏帧、文件 IO 和调度影响，不能当作操作完成或画面显示的延迟保证。
完整测量范围见 [validation-latency.json](docs/validation-latency.json)。

## 安装前

1. 确认游戏本身能够运行，并自行保留需要的存档备份。安装/更新后端前退出游戏。
2. Windows 请完整解压一键包，保留 `scripts`、`backend`、`third-party` 文件夹，不要只取 EXE。向导可发现 Steam 库，也可选择 Steam 库或游戏安装目录；**无需 Python**。
3. Mac/Wine 或 Python 安装方式需已有 [官方 UE4SS v4.0.0](https://github.com/UE4SS-RE/RE-UE4SS/releases/tag/v4.0.0)，并找到 Shipping.exe 所在的 **Win64 文件夹**。该目录应有 `dwmapi.dll` 与 `ue4ss/UE4SS.dll`；Wine 中常用代理覆盖为 `dwmapi=n,b`。
4. 只有 Mac/Python 命令安装方式需要 Python 3.9+；路径请替换为自己的目录。

后端安装器复制固定白名单 Lua、许可说明并启用 `BacchusTrainer`，创建通信目录；受支持构建另写选关版本标记。
Windows 向导只在前置缺失时从本包已校验清单安装 UE4SS；已有完整运行时和配置保留。它不下载软件、不启动/结束进程，不修改游戏画质、Wine 配置、注册表或存档。

## Windows

完整解压 Windows 下载包后，双击 **安装修改器.cmd**。向导发现游戏后可直接安装；没有自动发现时，选择自己的 Steam 库或游戏文件夹即可，无需手工拼 Win64 长路径。
已有不同版本或其它 Mod 的 `dwmapi.dll` 会明确报告冲突，向导不会覆盖它。写入前按完整 Shipping 路径检查游戏是否运行；运行中会停止配置，请自行退出该游戏后重试。
必需 VC DLL 优先检查游戏 Win64，再检查系统目录；缺失时明确报告“配置未完成”，请自行打开 [Microsoft 官方 v14 x64 安装器](https://aka.ms/vc14/vc_redist.x64.exe)补齐组件。仅缺注册记录而 DLL 齐全时不阻止安装。本向导不下载或静默安装组件，不更改安全软件；[微软说明](https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist/)。

启动游戏，先双击 **检查连接.cmd** 确认握手，再打开 `PukeyGoddessTrainer.exe`。诊断检查新鲜状态、后端版本及功能开关，在支持时发送只读 `ping`，等同 ID 的 `pong` 确认游戏循环确实响应；不执行调酒、发卡或进度写入。面板正在运行或刚退出、以及用户操作尚未确认时均不发 ping；如需重新握手，从修改器托盘菜单选择“退出修改器”，保留游戏运行，稍等 5 秒重试；F5 隐藏或收起面板仍会保持修改器运行。旧后端只检查状态并提示更新，超时不会当成成功。

需要命令行只读检查时，在解压目录的 PowerShell 运行：

```powershell
$GameFolder = 'D:\SteamLibrary'
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\setup_windows.ps1 -GameDir $GameFolder -DryRun
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\setup_windows.ps1 -GameDir $GameFolder -Check
```

默认连接 `C:\codex_trainer`。`-DryRun` / `-Check` 不写文件，也不发送 ping。
外置胶囊建议配合游戏的**无边框窗口/窗口化全屏**使用；独占全屏可能盖住外置窗口。
Windows EXE 是未商业代码签名的预览构建。
如果安装目录权限不足，先确认自己对游戏 Mod 目录和通信目录具有写入权限。

Windows 界面支持 `--ipc-dir <目录>`，但它不会修改 Lua 后端路径；本安装器安装的后端固定使用
`C:\codex_trainer`，两端必须一致。

## Mac / Wine

`--wine-prefix` 指向含 `drive_c` 的实际 prefix，不是 Steam 游戏目录。
常见包装器将它放在 `.app/Contents/SharedSupport/prefix`。

```sh
GAME_PREFIX="/path/to/your/prefix"
GAME_WIN64="$GAME_PREFIX/drive_c/Program Files (x86)/Steam/steamapps/common/PUKEY_GODDESS_SHOT_TRICK/PUKEY_GODDESS_SHOT_TRICK/Binaries/Win64"
python3 scripts/install_backend.py --game-dir "$GAME_WIN64" --wine-prefix "$GAME_PREFIX" --dry-run
python3 scripts/install_backend.py --game-dir "$GAME_WIN64" --wine-prefix "$GAME_PREFIX"
python3 scripts/install_backend.py --game-dir "$GAME_WIN64" --wine-prefix "$GAME_PREFIX" --check
```

游戏在同一 `drive_c` 下时可省略 `--wine-prefix`；游戏位于外部 Steam 库时请明确指定。
实际通信目录是该 prefix 内的 `drive_c/codex_trainer`。

打开 Mac 面板后，从菜单栏选择 **“选择游戏连接目录…”**，选择自己的 Wine 包装器、prefix、
`drive_c` 或 `codex_trainer`，界面会保存连接位置。也可首次从终端启动：

```sh
"./Pukey Goddess Trainer.app/Contents/MacOS/Trainer" --prefix "$GAME_PREFIX"
```

以上路径用于下载包；从源码构建时，应用位于 `macos/dist/Pukey Goddess Trainer.app`。

面板也支持 `--ipc-dir` 和环境变量 `BACCHUS_TRAINER_IPC_DIR`。
应用为本地 ad-hoc 签名，不等同于 Developer ID 签名或 Apple 公证；首次打开如被拦截，请按 macOS 提供的本地打开流程确认来源。

## 规则、开关与选关限制

- **读取规则目录**是显式操作；日常快照不会加载全部资源，也不会因读取目录改变活动规则。停用或读取失败资源会单独报告。
- 数值编辑只开放经过审查的原生活动能力。不能凭 Blueprint 父类名称就把其覆盖逻辑当作已验证。
- 概率增强与醉酒度解限约每两秒检查新手牌；关闭时若字段已被游戏改动，不覆盖该改动。
- 醉酒度解限的恢复备份保留在同一 Lua VM 内；正常脚本刷新可保留，完整重启 Mod/游戏不等价。更新或完整重启前先关闭运行时开关。
- 载入进度后可随时选择已识别的目标关卡；存取存档或切场时保留目标排队。执行限普通模式且须有普通存档，会结束当前剧情，走原生重试、进度初始化和场景重载链来重开目标关卡；“已排队”不代表已经切换完成。
- 房间中尚未坐下、以及 CBS 剧情正在运行时，均已实际切到第 3 关的新世界；剧情链确认旧脚本停止，新场景为关卡内第 1 轮。早先 Boot 入口还读回了第 3 关对手耐受 66。第 1、2、4、5 关尚未逐关现场验收，也没有任意回合编号选择功能。
- 安装器以 Shipping.exe 大小与 SHA256 双重识别，仅精确匹配本发布版已批准的 build `27229662` 才生成 `level-flow-verified.txt`；未知指纹不自动启用。具体指纹见[限制说明](docs/LIMITATIONS.md)。游戏更新后，旧标记不会自动失效或被删除，须移除旧标记并人工重新核验支持范围，不能把旧标记视为新构建支持证明。

## 更新、停用与排查

重复运行安装器会保留其他 Mod 项目与未知文件；被替换的原文件备份在
`Win64/ue4ss/BacchusTrainer-backups/<时间>/`。`--dry-run` 与 `--check` 均不写文件。
停用后端可在游戏退出后将 `ue4ss/Mods/mods.txt` 的 `BacchusTrainer : 1` 改成 `0`。
完整卸载时只移除自己安装的 `Mods/BacchusTrainer`，不要删除其他 Mod 或 UE4SS 本体。

未连接时依次检查：游戏进程是否正常、UE4SS 是否加载、`mods.txt` 是否启用、
两端是否指向同一通信目录。不要用旧状态文件判断当前游戏已连接。
如果界面仍灰显，保留错误文字与游戏 build 编号即可；报告问题时不要上传存档、注册表或完整 Wine prefix。

## 从源码构建与验证

```sh
python3 -m unittest discover -s tests -p 'test_*.py' -v
bash macos/build_macos.sh
```

Mac 构建需要 Apple Command Line Tools/Xcode。Windows 可使用
`windows/build_windows.ps1`（MSVC）或 `windows/build_windows.sh`（MinGW），输出
`windows/dist/PukeyGoddessTrainer.exe`。界面协议自测方法见各平台目录说明。

Mac 隔离自测命令：`"macos/dist/Pukey Goddess Trainer.app/Contents/MacOS/Trainer" --ui-self-test /tmp/trainer-ui-report.json`。
Windows 原生构建与隔离自测记录见 [validation-windows.json](docs/validation-windows.json)；该测试未连接真实游戏。

后端固定安装 10 个 Lua 文件，其中第三方 `json.lua` 保留原 MIT 头部；
其余自主代码及安装器使用 [MIT](LICENSE)。第三方说明见 [NOTICE.md](NOTICE.md)。
