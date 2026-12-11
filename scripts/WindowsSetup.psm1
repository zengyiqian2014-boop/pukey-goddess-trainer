# Native Windows PowerShell 5.1 / PowerShell 7 installer helpers. No network,
# process control, gameplay writes, accounts or credentials. Missing UE4SS may
# install only from the packaged fixed manifest after every SHA256 is checked.
Set-StrictMode -Version 2.0
$script:ShippingName = 'PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe'
$script:LuaFiles = @('main.lua','trainer-core.lua','ue-wrappers.lua',
    'bindings-coin-level.lua','bindings-drinks.lua','bindings-cards.lua',
    'bindings-rules.lua','bindings-card-upgrades.lua','bindings-card-alcohol-limits.lua','json.lua')
$script:Builds = @([pscustomobject]@{ Size = 151353856L
    Sha256 = '498b3bd52c0a5b8131d474858ada084de1a419ed41862414fde3948dd8784297'; Build = '27229662' })

function Assert-BacchusPlainPath {
    param([Parameter(Mandatory=$true)][string]$Path)
    if (Test-Path -LiteralPath $Path) {
        $entry = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "安装目标包含联接或符号链接，请先核对实际目录：$Path"
        }
    }
}

function Resolve-BacchusGameDir {
    param([Parameter(Mandatory=$true)][string]$Path)
    $full = [IO.Path]::GetFullPath($Path.Trim().Trim('"'))
    if ([IO.File]::Exists($full)) {
        if ([IO.Path]::GetFileName($full) -ine $script:ShippingName) { throw '请选择本游戏目录或 Shipping.exe。' }
        $full = [IO.Path]::GetDirectoryName($full)
    }
    $suffixes = @('', 'Binaries\Win64', 'PUKEY_GODDESS_SHOT_TRICK\Binaries\Win64',
        'PUKEY_GODDESS_SHOT_TRICK\PUKEY_GODDESS_SHOT_TRICK\Binaries\Win64',
        'steamapps\common\PUKEY_GODDESS_SHOT_TRICK\PUKEY_GODDESS_SHOT_TRICK\Binaries\Win64')
    foreach ($suffix in $suffixes) {
        $candidate = $full
        if ($suffix) { $candidate = Join-Path $full $suffix }
        $candidate=$candidate.TrimEnd([char[]]'\/')
        if ([IO.Path]::GetFileName($candidate) -ieq 'Win64' -and
            [IO.File]::Exists((Join-Path $candidate $script:ShippingName))) { return $candidate }
    }
    throw "所选目录未找到 $($script:ShippingName)。可在 Steam → 管理 → 浏览本地文件后选择游戏目录。"
}

function Get-BacchusSteamLibraries {
    param([string[]]$SteamRoots)
    $roots = New-Object 'Collections.Generic.List[string]'
    if ($SteamRoots -and $SteamRoots.Count -gt 0) {
        foreach ($value in $SteamRoots) { if ($value) { $roots.Add($value) } }
    } else {
        foreach ($entry in @(
            @('HKCU:\Software\Valve\Steam','SteamPath'),
            @('HKLM:\SOFTWARE\WOW6432Node\Valve\Steam','InstallPath'),
            @('HKLM:\SOFTWARE\Valve\Steam','InstallPath'))) {
            try {
                $value = (Get-ItemProperty -LiteralPath $entry[0] -Name $entry[1] -ErrorAction Stop).($entry[1])
                if ($value) { $roots.Add([string]$value) }
            } catch { }
        }
        if (${env:ProgramFiles(x86)}) { $roots.Add((Join-Path ${env:ProgramFiles(x86)} 'Steam')) }
    }
    $libraries = New-Object 'Collections.Generic.List[string]'
    foreach ($value in $roots) {
        $root = [IO.Path]::GetFullPath($value)
        if (-not [IO.Directory]::Exists($root)) { continue }
        if (-not $libraries.Contains($root)) { $libraries.Add($root) }
        $vdf = Join-Path $root 'steamapps\libraryfolders.vdf'
        if (-not [IO.File]::Exists($vdf)) { continue }
        # Only the standard library path records are read, never account files.
        $content = [IO.File]::ReadAllText($vdf)
        foreach ($match in [regex]::Matches($content, '(?im)^\s*"(?:path|[0-9]+)"\s+"([^"\r\n]+)"\s*$')) {
            $path = $match.Groups[1].Value.Replace('\\','\')
            if (-not [IO.Path]::IsPathRooted($path)) { continue }
            $path = [IO.Path]::GetFullPath($path)
            if ([IO.Directory]::Exists($path) -and -not $libraries.Contains($path)) { $libraries.Add($path) }
        }
    }
    return $libraries.ToArray()
}

function Find-BacchusGames {
    param([string[]]$SteamRoots)
    $found = New-Object 'Collections.Generic.List[string]'
    foreach ($library in @(Get-BacchusSteamLibraries -SteamRoots $SteamRoots)) {
        try {
            $game = Resolve-BacchusGameDir -Path $library
            if (-not $found.Contains($game)) { $found.Add($game) }
        } catch { }
    }
    return $found.ToArray()
}

function New-BacchusLayout {
    # IpcDir is an internal dependency for isolated tests. The public CLI always
    # uses C:\codex_trainer, matching the unmodified Lua host.
    param([Parameter(Mandatory=$true)][string]$GameDir, [string]$IpcDir = 'C:\codex_trainer')
    $game = Resolve-BacchusGameDir -Path $GameDir
    $ue4ss = Join-Path $game 'ue4ss'
    $mods = Join-Path $ue4ss 'Mods'
    $mod = Join-Path $mods 'BacchusTrainer'
    $scripts = Join-Path $mod 'Scripts'
    $ipc = [IO.Path]::GetFullPath($IpcDir)
    foreach ($path in @($ue4ss,$mods,$mod,$scripts,$ipc,(Join-Path $mods 'mods.txt'))) {
        Assert-BacchusPlainPath -Path $path
    }
    foreach ($path in @($ue4ss,$mods,$mod,$scripts,$ipc)) {
        if ([IO.File]::Exists($path)) { throw "应为目录的位置已被文件占用：$path" }
    }
    return [pscustomobject]@{ Game=$game; Shipping=(Join-Path $game $script:ShippingName)
        Ue4ss=$ue4ss; Runtime=(Join-Path $ue4ss 'UE4SS.dll'); Proxy=(Join-Path $game 'dwmapi.dll')
        Mods=$mods; Mod=$mod; Scripts=$scripts; ModsFile=(Join-Path $mods 'mods.txt'); Ipc=$ipc }
}

function Get-BacchusRuntimeCheck {
    param([Parameter(Mandatory=$true)]$Layout)
    return [pscustomobject]@{ Shipping=[IO.File]::Exists($Layout.Shipping)
        Runtime=[IO.File]::Exists($Layout.Runtime); Proxy=[IO.File]::Exists($Layout.Proxy)
        ModsDirectory=[IO.Directory]::Exists($Layout.Mods) }
}

function Get-BacchusBuildMatch {
    param([Parameter(Mandatory=$true)][string]$ShippingPath, [object[]]$SupportedBuilds=$script:Builds)
    $file = Get-Item -LiteralPath $ShippingPath -ErrorAction Stop
    $candidates = @($SupportedBuilds | Where-Object { $_.Size -eq $file.Length })
    if ($candidates.Count -eq 0) { return $null }
    $sha = (Get-FileHash -LiteralPath $ShippingPath -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
    foreach ($build in $candidates) { if ($sha -ceq $build.Sha256) { return [string]$build.Build } }
    return $null
}

function Get-BacchusRuntimePlan {
    param([Parameter(Mandatory=$true)]$Layout,[Parameter(Mandatory=$true)][string]$Repository)
    $bundle=Join-Path $Repository 'third-party\ue4ss-v4.0.0'
    $manifestPath=Join-Path $bundle 'manifest.json'
    $installed=Get-BacchusRuntimeCheck -Layout $Layout
    if (-not [IO.File]::Exists($manifestPath)) {
        if ($installed.Runtime -and $installed.Proxy) { return }
        throw '缺少 UE4SS 前置且本包未包含完整离线运行时 manifest.json。请完整解压带 UE4SS 前置的 Windows 下载包，或自行安装官方 v4.0.0。'
    }
    $manifest=[IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json -ErrorAction Stop
    if ((Get-BacchusProperty $manifest 'version') -cne '4.0.0') { throw '离线 UE4SS 清单版本不匹配，未安装。' }
    $files=@(Get-BacchusProperty $manifest 'files')
    $verified=New-Object 'Collections.Generic.List[object]'
    $names=New-Object 'Collections.Generic.List[string]'
    foreach ($file in $files) {
        $relative=Get-BacchusProperty $file 'path'
        $digest=Get-BacchusProperty $file 'sha256'
        if ($relative -isnot [string] -or $digest -isnot [string] -or $digest -cnotmatch '^[a-f0-9]{64}$') { throw '离线 UE4SS 清单字段无效。' }
        $relative=$relative.Replace('\','/')
        $allowed=$relative -cmatch '^(dwmapi\.dll|ue4ss/(UE4SS\.dll|UE4SS-settings\.ini|UE4SS-LICENSE-MIT\.txt|UE4SS_SDK_Backends/UE4SS\.json))$'
        if (-not $allowed -or $relative -match '(^|/)\.\.?(/|$)' -or $names.Contains($relative)) {
            throw "离线 UE4SS 含未允许或重复路径：$relative"
        }
        $names.Add($relative)
        $source=Join-Path $bundle $relative
        Assert-BacchusPlainPath -Path $source
        if (-not [IO.File]::Exists($source)) { throw "离线 UE4SS 文件缺失：$relative" }
        $observed=(Get-FileHash -LiteralPath $source -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
        if ($observed -cne $digest) { throw "离线 UE4SS SHA256 不匹配：$relative，未安装。" }
        $target=[IO.Path]::GetFullPath((Join-Path $Layout.Game $relative))
        $parent=$target
        while ($parent -and $parent -ine $Layout.Game) {
            Assert-BacchusPlainPath -Path $parent
            $parent=Split-Path $parent -Parent
        }
        $verified.Add([pscustomobject]@{ Target=$target; Source=$source; Relative=$relative; Digest=$digest })
    }
    foreach ($required in @('dwmapi.dll','ue4ss/UE4SS.dll','ue4ss/UE4SS-settings.ini','ue4ss/UE4SS-LICENSE-MIT.txt','ue4ss/UE4SS_SDK_Backends/UE4SS.json')) {
        if (-not $names.Contains($required)) { throw "离线 UE4SS 清单不完整：缺少 $required" }
    }
    $proxy=@($verified | Where-Object { $_.Relative -ceq 'dwmapi.dll' })[0]
    if ($installed.Proxy -and (Get-FileHash -LiteralPath $Layout.Proxy -Algorithm SHA256).Hash.ToLowerInvariant() -cne $proxy.Digest) {
        throw 'Win64\dwmapi.dll 与本包官方代理不同，可能属于其它 Mod/版本；未覆盖。请先备份并确认该代理用途，再自行处理冲突。'
    }
    # A complete existing runtime is left intact. Never reset its settings or
    # SDK backend configuration merely to install this trainer's own Lua.
    if ($installed.Runtime -and $installed.Proxy) { return }
    foreach ($file in $verified) {
        if ([IO.File]::Exists($file.Target)) {
            if ($file.Relative -ceq 'ue4ss/UE4SS.dll' -and $installed.Runtime) { continue }
            $digest=(Get-FileHash -LiteralPath $file.Target -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($digest -cne $file.Digest) { throw "已有前置文件与离线包冲突，未覆盖：$($file.Relative)" }
        } else { New-BacchusChange -Target $file.Target -Content ([IO.File]::ReadAllBytes($file.Source)) }
    }
}

function Get-BacchusEnabledModsBytes {
    param([byte[]]$Original = @())
    $bom = $Original.Length -ge 3 -and $Original[0] -eq 239 -and $Original[1] -eq 187 -and $Original[2] -eq 191
    $encoding = New-Object Text.UTF8Encoding($false,$true)
    try { $text = $encoding.GetString($Original) } catch { throw 'mods.txt 不是有效 UTF-8；未修改，请先核对其编码。' }
    if ($bom) { $text=$text.Substring(1) }
    $newline = "`n"
    if ($text.Contains("`r`n")) { $newline="`r`n" }
    $found=$false
    $result=New-Object Text.StringBuilder
    foreach ($line in [regex]::Split($text,'(?<=\n)')) {
        $body=$line.TrimEnd([char[]]"`r`n")
        $ending=$line.Substring($body.Length)
        if ($body -match '^\s*BacchusTrainer\s*:') {
            $match=[regex]::Match($body,'^(\s*)BacchusTrainer\s*:\s*([01])(\s*(?:(?:;|#|//).*)?)$',[Text.RegularExpressions.RegexOptions]::IgnoreCase)
            if (-not $match.Success) { throw 'mods.txt 的 BacchusTrainer 项格式异常；未修改。' }
            [void]$result.Append($match.Groups[1].Value+'BacchusTrainer : 1'+$match.Groups[3].Value+$ending)
            $found=$true
        } else { [void]$result.Append($line) }
    }
    if (-not $found) {
        if ($result.Length -gt 0 -and -not $result.ToString().EndsWith("`n") -and -not $result.ToString().EndsWith("`r")) { [void]$result.Append($newline) }
        [void]$result.Append('BacchusTrainer : 1'+$newline)
    }
    $bytes=$encoding.GetBytes($result.ToString())
    if ($bom) { $bytes=[byte[]](@(239,187,191)+$bytes) }
    return ,$bytes
}

function New-BacchusChange {
    param([string]$Target,[byte[]]$Content)
    Assert-BacchusPlainPath -Path $Target
    if ([IO.Directory]::Exists($Target)) { throw "文件位置被目录占用：$Target" }
    $previous=$null
    if ([IO.File]::Exists($Target)) { $previous=[IO.File]::ReadAllBytes($Target) }
    if ($null -eq $previous -or [Convert]::ToBase64String($previous) -cne [Convert]::ToBase64String($Content)) {
        return [pscustomobject]@{ Target=$Target; Content=$Content; Previous=$previous }
    }
}

function Get-BacchusInstallPlan {
    param([Parameter(Mandatory=$true)]$Layout,[Parameter(Mandatory=$true)][string]$Repository,
        [object[]]$SupportedBuilds=$script:Builds)
    Get-BacchusRuntimePlan -Layout $Layout -Repository $Repository
    # Validate every source/target before the caller makes its first write.
    foreach ($name in $script:LuaFiles) {
        $source=Join-Path (Join-Path $Repository 'backend') $name
        Assert-BacchusPlainPath -Path $source
        if (-not [IO.File]::Exists($source)) { throw "发布包缺少 backend\$name，请完整解压下载包。" }
        New-BacchusChange -Target (Join-Path $Layout.Scripts $name) -Content ([IO.File]::ReadAllBytes($source))
    }
    foreach ($name in @('LICENSE','NOTICE.md')) {
        $source=Join-Path $Repository $name
        Assert-BacchusPlainPath -Path $source
        if (-not [IO.File]::Exists($source)) { throw "发布包缺少 $name，请完整解压下载包。" }
        New-BacchusChange -Target (Join-Path $Layout.Mod $name) -Content ([IO.File]::ReadAllBytes($source))
    }
    $original=[byte[]]@()
    if ([IO.File]::Exists($Layout.ModsFile)) { $original=[IO.File]::ReadAllBytes($Layout.ModsFile) }
    New-BacchusChange -Target $Layout.ModsFile -Content (Get-BacchusEnabledModsBytes -Original $original)
    $build=Get-BacchusBuildMatch -ShippingPath $Layout.Shipping -SupportedBuilds $SupportedBuilds
    if ($build) {
        New-BacchusChange -Target (Join-Path $Layout.Ipc 'level-flow-verified.txt') -Content ([Text.Encoding]::ASCII.GetBytes($build))
    }
}

function Get-BacchusChangeRelative {
    param($Layout,[string]$Target)
    if ($Target -ieq (Join-Path $Layout.Ipc 'level-flow-verified.txt')) { return 'IPC\level-flow-verified.txt' }
    if ($Target -ieq $Layout.Proxy) { return 'Win64\dwmapi.dll' }
    $prefix=$Layout.Ue4ss.TrimEnd([char[]]'\/')+[IO.Path]::DirectorySeparatorChar
    if (-not $Target.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) { throw "未允许的安装目标：$Target" }
    return $Target.Substring($prefix.Length)
}

function Write-BacchusAtomic {
    param([string]$Path,[byte[]]$Content)
    $temporary=Join-Path ([IO.Path]::GetDirectoryName($Path)) ('.bacchus-'+[guid]::NewGuid().ToString('N')+'.tmp')
    try {
        [IO.File]::WriteAllBytes($temporary,$Content)
        if ([IO.File]::Exists($Path)) {
            # WinPS 5.1 converts $null to "" for a .NET string parameter.
            # File.Replace needs an actual null backup name, not an empty path.
            # NullString is supported by both Windows PowerShell 5.1 and PS7:
            # https://learn.microsoft.com/dotnet/api/system.management.automation.language.nullstring
            [IO.File]::Replace($temporary,$Path,[System.Management.Automation.Language.NullString]::Value)
        }
        else { [IO.File]::Move($temporary,$Path) }
    } finally {
        if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
    }
}

function Install-BacchusBackend {
    param([Parameter(Mandatory=$true)]$Layout,[object[]]$Changes=@(),[object[]]$ProcessSnapshot)
    foreach ($change in $Changes) { [void](Get-BacchusChangeRelative -Layout $Layout -Target $change.Target) }
    # The public CLI reaches this only after -Check/-DryRun have returned.
    # Guard before creating directories, backups or writing a partial install.
    if ($PSBoundParameters.ContainsKey('ProcessSnapshot')) {
        Assert-BacchusGameStopped -Layout $Layout -Processes $ProcessSnapshot
    } else { Assert-BacchusGameStopped -Layout $Layout }
    [void][IO.Directory]::CreateDirectory($Layout.Scripts)
    [void][IO.Directory]::CreateDirectory($Layout.Ipc)
    $backup=$null
    if (@($Changes | Where-Object { $null -ne $_.Previous }).Count -gt 0) {
        $backupRoot=Join-Path $Layout.Ue4ss 'BacchusTrainer-backups'
        Assert-BacchusPlainPath -Path $backupRoot
        $backup=Join-Path $backupRoot ([DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss-UTC-')+[guid]::NewGuid().ToString('N'))
        foreach ($change in $Changes) {
            if ($null -eq $change.Previous) { continue }
            $target=Join-Path $backup (Get-BacchusChangeRelative -Layout $Layout -Target $change.Target)
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
            [IO.File]::WriteAllBytes($target,$change.Previous)
        }
    }
    $attempted=New-Object 'Collections.Generic.List[object]'
    try {
        foreach ($change in $Changes) {
            $attempted.Add($change)
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($change.Target))
            Write-BacchusAtomic -Path $change.Target -Content $change.Content
        }
    } catch {
        $failure=$_.Exception.Message
        $restoreFailed=New-Object 'Collections.Generic.List[string]'
        for ($i=$attempted.Count-1; $i -ge 0; $i--) {
            $change=$attempted[$i]
            try {
                if ($null -eq $change.Previous) { if ([IO.File]::Exists($change.Target)) { [IO.File]::Delete($change.Target) } }
                else { Write-BacchusAtomic -Path $change.Target -Content $change.Previous }
            } catch { $restoreFailed.Add($change.Target) }
        }
        $suffix='；已尝试回滚本次文件写入'
        if ($restoreFailed.Count) { $suffix+='；请从备份核对：'+($restoreFailed -join ', ') }
        throw "安装失败：$failure$suffix"
    }
    return $backup
}

function Get-BacchusProperty {
    param($Object,[string]$Name)
    if ($null -eq $Object) { return $null }
    $property=$Object.PSObject.Properties[$Name]
    if ($null -ne $property) { return $property.Value }
    return $null
}

function Read-BacchusJson {
    param([string]$Path)
    if (-not [IO.File]::Exists($Path)) { return $null }
    if ((Get-Item -LiteralPath $Path).Length -gt 262144) { throw '连接状态文件过大，未读取。' }
    return ([IO.File]::ReadAllText($Path) | ConvertFrom-Json -ErrorAction Stop)
}

function Test-BacchusIntegerValue {
    param($Value)
    return $Value -is [int] -or $Value -is [long] -or $Value -is [uint32] -or $Value -is [uint64] -or
        $Value -is [int16] -or $Value -is [uint16] -or $Value -is [byte] -or $Value -is [sbyte]
}

function Get-BacchusConnectionStatus {
    param([string]$IpcDir='C:\codex_trainer',[double]$MaxAgeSeconds=10)
    $result=[ordered]@{ Connected=$false; StatePresent=$false; Fresh=$false; HandshakeAvailable=$false; AgeSeconds=$null
        Protocol=$null; BridgeRevision=$null; Features=@(); Message='尚无状态文件。请先启动已装后端的游戏。'
        Ack='not_checked'; AckOK=$null; AckMessage='未发送任何请求；只读检查不能证明本次命令 ACK。' }
    try {
        $path=Join-Path $IpcDir 'state.json'
        $state=Read-BacchusJson -Path $path
        if ($null -eq $state) { return [pscustomobject]$result }
        $result.StatePresent=$true
        $age=([DateTime]::UtcNow-(Get-Item -LiteralPath $path).LastWriteTimeUtc).TotalSeconds
        $result.AgeSeconds=[Math]::Round($age,1)
        $result.Fresh=$age -ge -2 -and $age -lt $MaxAgeSeconds
        $result.Protocol=Get-BacchusProperty $state 'protocol'
        $result.BridgeRevision=Get-BacchusProperty $state 'bridge_revision'
        $features=Get-BacchusProperty $state 'features'
        if ($null -ne $features -and $features -is [pscustomobject]) {
            $result.Features=@($features.PSObject.Properties | Where-Object { $_.Value -is [bool] -and $_.Value } | ForEach-Object { $_.Name } | Sort-Object)
        }
        $result.HandshakeAvailable=$result.Fresh -and (Test-BacchusIntegerValue $result.Protocol) -and $result.Protocol -eq 1 -and
            (Test-BacchusIntegerValue $result.BridgeRevision) -and $result.BridgeRevision -ge 4 -and $result.Features -ccontains 'ping'
        $ready=Get-BacchusProperty $state 'ready'
        if (-not $result.Fresh) { $result.Message='状态已过期，不能把旧文件当作当前已连接。' }
        elseif (-not (Test-BacchusIntegerValue $result.Protocol) -or $result.Protocol -ne 1) { $result.Message='状态协议不匹配，预期 protocol=1。' }
        elseif (-not (Test-BacchusIntegerValue $result.BridgeRevision) -or $result.BridgeRevision -lt 4) { $result.Message='后端版本过旧或缺少 bridge_revision；请重新安装本包后端。' }
        elseif ($ready -isnot [bool] -or -not $ready -or $features -isnot [pscustomobject]) { $result.Message='游戏后端已出现，但状态尚未就绪。' }
        else {
            $result.Connected=$true
            $result.Message='已读取新鲜的游戏后端状态；功能以当前 features 为准。'
        }
        $request=Read-BacchusJson -Path (Join-Path $IpcDir 'request.json')
        $response=Read-BacchusJson -Path (Join-Path $IpcDir 'response.json')
        $requestID=Get-BacchusProperty $request 'id'
        $responseID=Get-BacchusProperty $response 'id'
        $responseOK=Get-BacchusProperty $response 'ok'
        if ($requestID -is [string] -and $requestID.Length -gt 0 -and $requestID -ceq $responseID -and
            (Get-BacchusProperty $request 'protocol') -eq 1 -and (Get-BacchusProperty $response 'protocol') -eq 1 -and
            (Get-BacchusProperty $request 'action') -ceq (Get-BacchusProperty $response 'action') -and $responseOK -is [bool]) {
            $result.Ack='matched_existing_ack'; $result.AckOK=$responseOK
            $result.AckMessage='已有请求与响应的 ID/动作匹配；这是历史 ACK，不是本次诊断发送。'
        } elseif ($null -ne $request -or $null -ne $response) {
            $result.Ack='no_matching_existing_ack'; $result.AckMessage='现有文件没有匹配的 ACK；未发送测试操作。'
        }
    } catch { $result.Connected=$false; $result.Message='状态文件暂不可读或格式无效：'+$_.Exception.Message }
    return [pscustomobject]$result
}

function Invoke-BacchusPing {
    param([string]$IpcDir='C:\codex_trainer',[double]$TimeoutSeconds=4)
    $status=Get-BacchusConnectionStatus -IpcDir $IpcDir
    if (-not $status.Connected -and -not $status.HandshakeAvailable) {
        return [pscustomobject]@{ OK=$false; Sent=$false; Supported=$false; Message=$status.Message }
    }
    if ($status.Features -cnotcontains 'ping') {
        return [pscustomobject]@{ OK=$false; Sent=$false; Supported=$false
            Message='旧后端仅支持状态检查；更新本包后端并重新启动游戏后可验证只读 ping 握手。' }
    }
    # A matched response may still await the GUI's next poll. Do not consume
    # that response slot while a live/recent frontend may need its business ACK.
    $uiPath=Join-Path $IpcDir 'ui-status-windows.json'
    if ([IO.File]::Exists($uiPath)) {
        $uiAge=([DateTime]::UtcNow-(Get-Item -LiteralPath $uiPath).LastWriteTimeUtc).TotalSeconds
        $uiRunning=$false
        try {
            $ui=Read-BacchusJson $uiPath
            $uiPIDValue=Get-BacchusProperty $ui 'pid'
            if ((Test-BacchusIntegerValue $uiPIDValue) -and $uiPIDValue -gt 0 -and $uiPIDValue -le [int]::MaxValue) {
                $process=[Diagnostics.Process]::GetProcessById([int]$uiPIDValue)
                try { $uiRunning=-not $process.HasExited } finally { $process.Dispose() }
            }
        } catch [ArgumentException] { } catch { $uiRunning=$true }
        if ($uiRunning -or ($uiAge -ge -2 -and $uiAge -le 5)) {
            return [pscustomobject]@{ OK=$false; Sent=$false; Supported=$true
                Message='修改器面板仍在运行或刚刚退出；为保留其业务确认，本次仅检查状态。请关闭修改器面板、保留游戏运行，稍等5秒后再检查握手。' }
        }
    }
    $requestPath=Join-Path $IpcDir 'request.json'
    $responsePath=Join-Path $IpcDir 'response.json'
    $handle=$null
    $sent=$false
    $id='ps-ping-'+[guid]::NewGuid().ToString('N')
    try {
        $existed=[IO.File]::Exists($requestPath)
        # A short exclusive Windows file handle blocks both other writers and
        # replace/delete while we check and write. Game readers retry when busy.
        $handle=[IO.File]::Open($requestPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
        if ($handle.Length -gt 16384) { throw '现有请求过大；未覆盖，请先检查已有操作。' }
        if ($handle.Length -gt 0) {
            $bytes=New-Object byte[] ([int]$handle.Length)
            $read=0
            while ($read -lt $bytes.Length) {
                $count=$handle.Read($bytes,$read,$bytes.Length-$read)
                if ($count -le 0) { throw '已有请求读取不完整，未覆盖。' }
                $read+=$count
            }
            $old=([Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json -ErrorAction Stop)
            $ack=Read-BacchusJson -Path $responsePath
            $oldID=Get-BacchusProperty $old 'id'
            $ackID=Get-BacchusProperty $ack 'id'
            $ackOK=Get-BacchusProperty $ack 'ok'
            if ($oldID -isnot [string] -or $oldID.Length -eq 0 -or $oldID -cne $ackID -or
                (Get-BacchusProperty $old 'protocol') -ne 1 -or (Get-BacchusProperty $ack 'protocol') -ne 1 -or
                (Get-BacchusProperty $old 'action') -cne (Get-BacchusProperty $ack 'action') -or $ackOK -isnot [bool]) {
                throw '已有操作尚无匹配确认，未发送 ping，也未覆盖该操作；请稍后重试。'
            }
        } elseif ($existed) { throw '现有请求文件为空，未覆盖；请先检查是否有其它操作正在写入。' }
        $payload=@{protocol=1;id=$id;action='ping'} | ConvertTo-Json -Compress
        $bytes=(New-Object Text.UTF8Encoding($false)).GetBytes($payload)
        $handle.Position=0
        $handle.SetLength(0)
        $handle.Write($bytes,0,$bytes.Length)
        $handle.Flush($true)
        $sent=$true
    } catch {
        return [pscustomobject]@{ OK=$false; Sent=$sent; Supported=$true
            Message=('握手未完成：'+$_.Exception.Message) }
    } finally {
        if ($null -ne $handle) { $handle.Dispose() }
    }
    $deadline=[DateTime]::UtcNow.AddSeconds([Math]::Min(10,[Math]::Max(0.1,$TimeoutSeconds)))
    while ([DateTime]::UtcNow -lt $deadline) {
        try {
            $reply=Read-BacchusJson -Path $responsePath
            if ((Get-BacchusProperty $reply 'id') -ceq $id -and
                (Get-BacchusProperty $reply 'protocol') -eq 1 -and
                (Get-BacchusProperty $reply 'action') -ceq 'ping') {
                $ok=(Get-BacchusProperty $reply 'ok') -is [bool] -and (Get-BacchusProperty $reply 'ok') -and
                    (Get-BacchusProperty $reply 'code') -ceq 'pong'
                return [pscustomobject]@{ OK=[bool]$ok; Sent=$true; Supported=$true
                    Message=$(if($ok){'只读 ping / pong 握手成功：游戏循环已处理本次唯一请求。'}else{'收到本次 ping 的响应，但未得到成功 pong；未假定已连接。'}) }
            }
        } catch { }
        Start-Sleep -Milliseconds 100
    }
    return [pscustomobject]@{ OK=$false; Sent=$true; Supported=$true
        Message='只读 ping 已发送，但未在时限内获得匹配 pong；未重发，也未修改其他请求。' }
}

function Assert-BacchusGameStopped {
    # Processes is an internal fixture injection; CLI never takes process data.
    param([Parameter(Mandatory=$true)]$Layout,[object[]]$Processes)
    if (-not $PSBoundParameters.ContainsKey('Processes')) {
        try {
            $Processes=@(Get-CimInstance -ClassName Win32_Process -Filter ("Name = '"+$script:ShippingName+"'") -ErrorAction Stop)
        } catch { throw '无法核实游戏进程的完整路径；配置未开始。请退出该游戏并确认进程查询权限后重试。' }
    }
    $wanted=[IO.Path]::GetFullPath($Layout.Shipping)
    foreach ($entry in $Processes) {
        $path=Get-BacchusProperty $entry 'ExecutablePath'
        if ($path -isnot [string] -or [string]::IsNullOrWhiteSpace($path)) {
            throw '发现同名 Shipping 进程但无法读取其完整路径；配置未开始。请先退出该游戏后重试。'
        }
        if ([IO.Path]::GetFullPath($path).Equals($wanted,[StringComparison]::OrdinalIgnoreCase)) {
            throw '该目录的游戏正在运行；配置未开始、未写入任何文件。请自行退出该游戏，再双击安装修改器。'
        }
    }
}

function Get-BacchusVcRuntimeCheck {
    param([string]$GameDir,[string[]]$SystemDirectories,[switch]$SkipRegistry)
    if (-not $PSBoundParameters.ContainsKey('SystemDirectories')) {
        $system=Join-Path $env:WINDIR 'System32'
        if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) { $system=Join-Path $env:WINDIR 'Sysnative' }
        $SystemDirectories=@($system)
    }
    $search=@()
    if ($GameDir) { $search+=@($GameDir) }
    $search+=@($SystemDirectories)
    $missing=@()
    foreach ($name in @('vcruntime140.dll','vcruntime140_1.dll','msvcp140.dll','msvcp140_atomic_wait.dll','msvcp140_codecvt_ids.dll')) {
        $found=$false
        foreach ($folder in $search) {
            if ([IO.File]::Exists((Join-Path $folder $name))) { $found=$true; break }
        }
        if (-not $found) { $missing+=@($name) }
    }
    $registered=$false; $version=$null; $base=$null; $key=$null
    try {
        if (-not $SkipRegistry) {
            $base=[Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine,[Microsoft.Win32.RegistryView]::Registry64)
            $key=$base.OpenSubKey('SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64')
            if ($null -ne $key) { $registered=$key.GetValue('Installed',0) -eq 1; $version=$key.GetValue('Version',$null) }
        }
    } catch { } finally { if ($null -ne $key) { $key.Dispose() }; if ($null -ne $base) { $base.Dispose() } }
    return [pscustomobject]@{ MissingDlls=$missing; Registered=$registered; Version=$version; SearchDirectories=$search }
}

Export-ModuleMember -Function Assert-BacchusPlainPath,Resolve-BacchusGameDir,Get-BacchusSteamLibraries,Find-BacchusGames,
    New-BacchusLayout,Get-BacchusRuntimeCheck,Get-BacchusBuildMatch,Get-BacchusRuntimePlan,Get-BacchusEnabledModsBytes,
    Get-BacchusInstallPlan,Get-BacchusChangeRelative,Install-BacchusBackend,Get-BacchusConnectionStatus,
    Invoke-BacchusPing,Get-BacchusVcRuntimeCheck,Assert-BacchusGameStopped
