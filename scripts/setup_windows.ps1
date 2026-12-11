[CmdletBinding()]
param([string]$GameDir,[string[]]$SteamRoot,[switch]$DryRun,[switch]$Check,
    [switch]$ConnectionOnly,[switch]$Ping,[switch]$NoPrompt)
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'WindowsSetup.psm1') -Force
$repository=Split-Path $PSScriptRoot -Parent

function Show-Connection {
    $status=Get-BacchusConnectionStatus
    Write-Host "`n连接目录：C:\codex_trainer"
    Write-Host $status.Message
    if ($status.StatePresent) {
        Write-Host "状态年龄：$($status.AgeSeconds) 秒；协议：$($status.Protocol)；bridge：$($status.BridgeRevision)"
        Write-Host ('当前可用功能：'+($status.Features -join ', '))
    }
    Write-Host $status.AckMessage
    if ($status.Ack -eq 'matched_existing_ack') { Write-Host "已有 ACK ok=$($status.AckOK)" }
    return $status.Connected
}

try {
    Write-Host '酒鬼女神修改器 0.4.4 — Windows 安装 / 只读诊断'
    if ($DryRun -and $Check) { throw '-DryRun 与 -Check 不能同时使用。' }
    if ($Ping -and ($DryRun -or $Check)) { throw '-Check / -DryRun 为只读模式，不能同时请求 ping。' }
    if ($ConnectionOnly) {
        $connected=Show-Connection
        if ($Ping) {
            $handshake=Invoke-BacchusPing
            Write-Host $handshake.Message
            if ($handshake.OK) { exit 0 } else { exit 1 }
        }
        if ($connected) { exit 0 } else { exit 1 }
    }
    if (-not $GameDir) {
        $found=@(Find-BacchusGames -SteamRoots $SteamRoot)
        if ($found.Count -eq 1) { $GameDir=$found[0]; Write-Host "发现游戏：$GameDir" }
        elseif ($NoPrompt) { throw '未能唯一定位游戏。请用 -GameDir 指定 Steam 库、游戏目录或 Win64。' }
        else {
            if ($found.Count -gt 1) {
                for ($i=0;$i -lt $found.Count;$i++) { Write-Host "$($i+1). $($found[$i])" }
                $choice=Read-Host '输入编号，或直接回车浏览目录'
                $number=0
                if ([int]::TryParse($choice,[ref]$number) -and $number -ge 1 -and $number -le $found.Count) { $GameDir=$found[$number-1] }
            }
            if (-not $GameDir) {
                Add-Type -AssemblyName System.Windows.Forms
                $dialog=New-Object Windows.Forms.FolderBrowserDialog
                $dialog.Description='请选择 Steam 库、游戏安装目录或 Binaries\Win64（不会启动或结束游戏）'
                $dialog.ShowNewFolderButton=$false
                try {
                    if ($dialog.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { Write-Host '已取消，未写入文件。'; exit 1 }
                    $GameDir=$dialog.SelectedPath
                } finally { $dialog.Dispose() }
            }
        }
    }
    $layout=New-BacchusLayout -GameDir $GameDir
    $vc=Get-BacchusVcRuntimeCheck -GameDir $layout.Game
    if ($vc.MissingDlls.Count -gt 0 -or -not $vc.Registered) {
        Write-Host ('Microsoft Visual C++ x64 运行库检查：缺少 DLL='+($vc.MissingDlls -join ', ')+"；注册安装记录=$($vc.Registered)。")
        Write-Host 'Microsoft 官方 Visual C++ v14 x64：https://aka.ms/vc14/vc_redist.x64.exe'
        Write-Host '说明：https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist/'
        Write-Host '由你打开微软官方安装器并确认其许可；本向导不下载、不静默安装、不更改安全软件。'
        if ($vc.MissingDlls.Count -eq 0) { Write-Host '必需 DLL 已在游戏 Win64 或系统目录找到；只有注册记录缺失，不阻止配置。' }
    } else { Write-Host "Microsoft Visual C++ x64 运行库：DLL/安装记录已找到，版本 $($vc.Version)。" }
    $runtime=Get-BacchusRuntimeCheck -Layout $layout
    Write-Host "游戏 Win64：$($layout.Game)"
    Write-Host "Shipping：$($runtime.Shipping)；ue4ss\UE4SS.dll：$($runtime.Runtime)；dwmapi.dll：$($runtime.Proxy)；Mods 目录：$($runtime.ModsDirectory)"
    $build=Get-BacchusBuildMatch -ShippingPath $layout.Shipping
    if ($build) { Write-Host "精确指纹匹配 build $build；安装时允许已审查选关链。" }
    else { Write-Host 'Shipping 指纹未知：可安装签名自检后端，不新建选关标记。已有旧标记需在更新游戏后人工移除并重核。' }
    $changes=@(Get-BacchusInstallPlan -Layout $layout -Repository $repository)
    foreach ($change in $changes) { Write-Host ('待写入：'+(Get-BacchusChangeRelative -Layout $layout -Target $change.Target)) }
    if ($vc.MissingDlls.Count -gt 0) {
        Write-Host '配置未完成：缺少上述必需 VC 运行库 DLL；本次未写入文件。请安装微软官方组件后重试。' -ForegroundColor Red
        exit 3
    }
    if ($Check) {
        $connected=Show-Connection
        if ($changes.Count -eq 0 -and [IO.Directory]::Exists($layout.Ipc)) { Write-Host '后端文件、mods.txt 启用项与本包一致。'; exit 0 }
        Write-Host '后端尚未完整安装或版本不同；请运行“安装修改器.cmd”。本次只读检查未写文件。'
        exit 1
    }
    if ($DryRun) { Write-Host "只读计划完成：$($changes.Count) 个文件；未创建目录或写文件。"; exit 0 }
    Write-Host '准备安装固定 10 个 Lua 与许可文件，并启用 BacchusTrainer；缺失前置仅从本包离线清单校验安装，不下载或结束游戏。'
    $backup=Install-BacchusBackend -Layout $layout -Changes $changes
    Write-Host "安装完成：$($changes.Count) 个文件。"
    if ($backup) { Write-Host "原文件备份：$backup" }
    Write-Host '请启动游戏，先双击“检查连接.cmd”确认握手，再打开 PukeyGoddessTrainer.exe。'
    Write-Host '已经打开面板时诊断仅检查状态；如需握手，请只关闭修改器面板、保留游戏运行，稍等5秒重试。'
    Write-Host '游戏无边框窗口模式更便于显示胶囊。本向导未修改游戏配置或存档。'
    exit 0
} catch {
    Write-Host ("`n未完成："+$_.Exception.Message) -ForegroundColor Red
    Write-Host '若缺少离线 UE4SS 清单，请完整解压 Windows 下载包；也可自行安装官方 v4.0.0。代理冲突时不会覆盖。'
    Write-Host '若提示拒绝访问，请确认游戏 Mod 目录和 C:\codex_trainer 的写入权限，再重试。'
    exit 2
}
