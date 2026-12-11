# Windows 原生前端 0.4.1

这是 C++17 / Win32 桌面程序，包含完整控制面板和小胶囊；使用已有 Lua 后端的 JSON 文件协议。此目录不含游戏程序、游戏资产、存档或 Wine 前缀。

- Windows 10 1703 或更新版本 / Windows 11 x64；默认通信目录为 `C:\codex_trainer`。
- **F5** 完全隐藏／恢复；恢复时仅显示非激活胶囊。**F6** 展开／收起，隐藏状态下可直接展开。
- 胶囊为 72×228 逻辑像素，显示左／中／右杯最新有效度数；连接过期或没有酒杯时显示 `—`，负值不会被截成 0。
- 胶囊支持拖动，点击抬起且没有拖动时才展开。全局热键使用 `MOD_NOREPEAT`；命名互斥量在创建窗口与注册热键之前保证单实例。
- 托盘菜单提供显示、隐藏、展开及退出。收起和隐藏不会关闭后台程序。

面板有四个原生分页及滚动区：调酒与卡牌、生命与耐受、女神规则、随时选关。支持鬼币、逐杯整数调酒 `-99…99`、给卡 `1…99`、卡牌满级／概率增强／醉酒门槛开关、手牌上限、玩家 LP、双方耐受、完整规则目录及规则数值。选关说明为“切换会重开目标关；存档或切场时排队”。

所有按钮以 `state.json` 的真实能力和规则细分能力为准；酒杯、卡牌、规则、字段和关卡 ID 均来自后端。玩家 LP 不冒充女神生命，字段数值不绕过后端范围。每次只提交一条请求；只认匹配 ID 的 ACK，写入请求不视为成功。8 秒没有确认会显示“结果未知”，不会自动重试。

## 构建

在 Windows 安装 Visual Studio 2022 C++ Build Tools 与 Windows SDK，然后运行：

```powershell
.\windows\build_windows.ps1
```

脚本使用 `vswhere` / `vcvars64.bat` 自动导入 x64 MSVC 环境，使用 `/std:c++17 /EHsc /utf-8 /W4 /WX /MT`，不需要预先打开 Developer Shell。输出：

```text
windows/dist/PukeyGoddessTrainer.exe
```

也可以在安装 MinGW-w64 的 macOS/Linux 上交叉编译：

```sh
bash windows/build_windows.sh
```

MinGW 构建静态链接 libgcc/libstdc++；Windows 系统/UCRT DLL 仍由操作系统提供。MSVC 构建使用静态 CRT `/MT`。

## 参数与自测

```powershell
.\windows\dist\PukeyGoddessTrainer.exe --ipc-dir 'D:\trainer-ipc'
```

`--ipc-dir` 只改变前端路径，不会自动修改 Lua 后端。该路径必须与后端实际使用的目录一致；正常安装使用默认 `C:\codex_trainer`。

CI 或开发者可运行无窗口协议自测：

```powershell
New-Item -ItemType Directory -Force build | Out-Null
$p = Start-Process -FilePath .\windows\dist\PukeyGoddessTrainer.exe `
    -ArgumentList @('--self-test', 'build\windows-self-test.json') -Wait -PassThru
if ($p.ExitCode -ne 0) { throw "Self-test failed: $($p.ExitCode)" }
Get-Content build\windows-self-test.json
```

`--self-test` 仅使用新建的临时目录，进行真实 JSON request/ACK、能力和范围门控、错误 ACK、超时、旧状态断开及复选框纠正测试。它不会创建面板、注册热键、获取正常实例锁或访问真实 `C:\codex_trainer`。报告路径也可为当前目录文件名，如 `report.json`。

## 验证范围

本次已经在 macOS 使用 MinGW-w64 GCC 15.2.0 严格交叉编译为真实 PE32+ x64 GUI 可执行文件；共享协议核心也已在 macOS 原生运行并通过隔离文件自测。详细记录见 [validation.json](validation.json)。

**交叉编译成功与 host 核心自测不等于真实 Windows 运行验收。** Windows 原生 MSVC 编译、自测和实际游戏中的 UI／全屏／热键行为需要分别验证；此记录不声称它们已全部通过。

JSON 依赖固定为 nlohmann/json **v3.11.3**，原始 MIT 许可证保留在 [vendor/nlohmann/LICENSE.MIT](vendor/nlohmann/LICENSE.MIT)。
