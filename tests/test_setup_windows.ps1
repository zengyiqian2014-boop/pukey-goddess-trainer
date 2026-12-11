# Isolated filesystem tests. Uses no Steam registry, real game or C:\ IPC.
$ErrorActionPreference='Stop'
Set-StrictMode -Version 2.0
$repository=Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $repository 'scripts\WindowsSetup.psm1') -Force
$temp=Join-Path ([IO.Path]::GetTempPath()) ('bacchus-setup-test-'+[guid]::NewGuid().ToString('N'))
$utf8=New-Object Text.UTF8Encoding($false)
$passed=0
function Assert-True { param([bool]$Condition,[string]$Label)
    if (-not $Condition) { throw "FAILED: $Label" }; $script:passed++; Write-Host "PASS: $Label" }
function Assert-Throws { param([scriptblock]$Action,[string]$Label)
    $threw=$false; try { & $Action | Out-Null } catch { $threw=$true }; Assert-True $threw $Label }
function Write-Text { param([string]$Path,[string]$Text)
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path)); [IO.File]::WriteAllText($Path,$Text,$utf8) }
function Snapshot { param([string]$Root)
    $entries=@(Get-ChildItem -LiteralPath $Root -Recurse -Force | ForEach-Object {
        $relative=$_.FullName.Substring($Root.Length)
        if ($_.PSIsContainer) { 'D '+$relative } else { 'F '+$relative+' '+(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash }
    } | Sort-Object)
    return ($entries -join "`n") }
try {
    [void][IO.Directory]::CreateDirectory($temp)
    $fixtureRepository=Join-Path $temp 'package-source'
    [void][IO.Directory]::CreateDirectory($fixtureRepository)
    Copy-Item -LiteralPath (Join-Path $repository 'backend') -Destination (Join-Path $fixtureRepository 'backend') -Recurse
    foreach ($name in @('LICENSE','NOTICE.md')) { Copy-Item -LiteralPath (Join-Path $repository $name) -Destination (Join-Path $fixtureRepository $name) }
    # Parse every entrypoint using the real Windows PowerShell parser too.
    foreach ($name in @('scripts\WindowsSetup.psm1','scripts\setup_windows.ps1','tests\test_setup_windows.ps1')) {
        $tokens=$null; $errors=$null
        [void][Management.Automation.Language.Parser]::ParseFile((Join-Path $repository $name),[ref]$tokens,[ref]$errors)
        Assert-True ($errors.Count -eq 0) "PowerShell syntax: $name"
    }
    # Real .NET filesystem regression: WinPS5 used to bind the optional null
    # backup filename as an illegal empty path when replacing an existing file.
    $atomicPath=Join-Path $temp 'atomic 空格\existing.bin'
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($atomicPath))
    [IO.File]::WriteAllBytes($atomicPath,[byte[]]@(17,0,255))
    $replacement=[byte[]]@(0,255,19,42)
    $setupModule=Get-Module WindowsSetup
    & $setupModule { param($path,$content) Write-BacchusAtomic -Path $path -Content $content } $atomicPath $replacement
    Assert-True ([Convert]::ToBase64String([IO.File]::ReadAllBytes($atomicPath)) -ceq [Convert]::ToBase64String($replacement)) 'Atomic replacement of existing Unicode path preserves exact bytes'
    $locked=[IO.File]::Open($atomicPath,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::None)
    try {
        Assert-Throws { & $setupModule { param($path) Write-BacchusAtomic -Path $path -Content ([byte[]]@(99)) } $atomicPath } 'Locked destination reports replacement failure'
    } finally { $locked.Dispose() }
    Assert-True ([Convert]::ToBase64String([IO.File]::ReadAllBytes($atomicPath)) -ceq [Convert]::ToBase64String($replacement)) 'Failed atomic replacement retains original bytes'
    Assert-True (@(Get-ChildItem -LiteralPath ([IO.Path]::GetDirectoryName($atomicPath)) -Filter '.bacchus-*.tmp' -Force).Count -eq 0) 'Atomic success and failure leave no temporary files'
    $steam=Join-Path $temp 'Steam root'
    $library=Join-Path $temp 'Steam 库'
    $game=Join-Path $library 'steamapps\common\PUKEY_GODDESS_SHOT_TRICK\PUKEY_GODDESS_SHOT_TRICK\Binaries\Win64'
    $shipping=Join-Path $game 'PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe'
    Write-Text $shipping 'fixture only, not an executable'
    $escaped=$library.Replace('\','\\')
    Write-Text (Join-Path $steam 'steamapps\libraryfolders.vdf') ('"libraryfolders"' + "`n{`n" + '"0"' + "`n{`n" + '"path" "'+$escaped+'"' + "`n}`n}`n")
    $found=@(Find-BacchusGames -SteamRoots @($steam))
    Assert-True ($found.Count -eq 1 -and $found[0] -ceq $game) 'Steam libraryfolders discovery without registry/account reads'
    Assert-True ((Resolve-BacchusGameDir $library) -ceq $game) 'Select Steam library root'
    Assert-True ((Resolve-BacchusGameDir (Split-Path (Split-Path (Split-Path $game -Parent) -Parent) -Parent)) -ceq $game) 'Select game install folder'
    Assert-True ((Resolve-BacchusGameDir $shipping) -ceq $game) 'Select exact Shipping.exe'
    Assert-True ((Resolve-BacchusGameDir ($game+'\')) -ceq $game) 'Exact Win64 path accepts trailing separator'
    $layout=New-BacchusLayout -GameDir $game -IpcDir (Join-Path $temp 'fixture-ipc')
    Assert-Throws { Get-BacchusInstallPlan -Layout $layout -Repository $fixtureRepository } 'Missing UE4SS without offline bundle refuses all writes'
    Write-Text $layout.Runtime 'fixture only, not a DLL'
    Assert-Throws { Get-BacchusInstallPlan -Layout $layout -Repository $fixtureRepository } 'Missing root proxy without offline bundle refuses all writes'
    Write-Text $layout.Proxy 'fixture only, not a DLL'
    $before=Snapshot $temp
    $plan=@(Get-BacchusInstallPlan -Layout $layout -Repository $fixtureRepository)
    Assert-True ((Snapshot $temp) -ceq $before) 'Dry-run/check plan makes no files or directories'
    Assert-True ($plan.Count -eq 13) 'Plan exactly ten Lua, two notices, mods entry'
    $sameGame=@([pscustomobject]@{ExecutablePath=$layout.Shipping;ProcessId=123})
    $before=Snapshot $temp
    Assert-Throws { Install-BacchusBackend -Layout $layout -Changes $plan -ProcessSnapshot $sameGame } 'Exact running Shipping path blocks installation'
    Assert-True ((Snapshot $temp) -ceq $before) 'Running game guard prevents even partial directories or backups'
    Assert-Throws { Assert-BacchusGameStopped -Layout $layout -Processes @([pscustomobject]@{ExecutablePath=$null;ProcessId=124}) } 'Unreadable Shipping process path fails closed'
    Assert-BacchusGameStopped -Layout $layout -Processes @([pscustomobject]@{ExecutablePath=(Join-Path $temp 'different-game\PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe');ProcessId=125})
    Assert-True $true 'Different full Shipping path does not block selected installation'
    $systemFixture=Join-Path $temp 'fake-system32'
    $appFixture=Join-Path $temp 'fake-vc-app'
    [void][IO.Directory]::CreateDirectory($systemFixture)
    [void][IO.Directory]::CreateDirectory($appFixture)
    $vc=Get-BacchusVcRuntimeCheck -GameDir $appFixture -SystemDirectories @($systemFixture) -SkipRegistry
    Assert-True ($vc.MissingDlls.Count -eq 5) 'Five required VC DLLs missing is detected'
    foreach ($name in @('vcruntime140.dll','vcruntime140_1.dll','msvcp140.dll')) { Write-Text (Join-Path $systemFixture $name) 'fixture only, not DLL' }
    $vc=Get-BacchusVcRuntimeCheck -GameDir $appFixture -SystemDirectories @($systemFixture) -SkipRegistry
    Assert-True ($vc.MissingDlls.Count -eq 2) 'Partial system VC runtime is incomplete'
    foreach ($name in @('msvcp140_atomic_wait.dll','msvcp140_codecvt_ids.dll')) { Write-Text (Join-Path $appFixture $name) 'fixture only, not DLL' }
    $vc=Get-BacchusVcRuntimeCheck -GameDir $appFixture -SystemDirectories @($systemFixture) -SkipRegistry
    Assert-True ($vc.MissingDlls.Count -eq 0 -and -not $vc.Registered) 'App-local and system DLLs satisfy dependency without registry record'
    Assert-True ($null -eq (Get-BacchusBuildMatch $shipping)) 'Unknown Shipping cannot enable level flag'
    $hash=(Get-FileHash -LiteralPath $shipping -Algorithm SHA256).Hash.ToLowerInvariant()
    $fixtureBuild=@([pscustomobject]@{ Size=(Get-Item -LiteralPath $shipping).Length; Sha256=$hash; Build='27229662' })
    Assert-True ((Get-BacchusBuildMatch -ShippingPath $shipping -SupportedBuilds $fixtureBuild) -ceq '27229662') 'Build match requires exact size and SHA256'
    $fixtureBuild[0].Sha256='0'*64
    Assert-True ($null -eq (Get-BacchusBuildMatch -ShippingPath $shipping -SupportedBuilds $fixtureBuild)) 'Equal size with wrong digest is rejected'
    [void](Install-BacchusBackend -ProcessSnapshot @() -Layout $layout -Changes $plan)
    $installed=@(Get-ChildItem -LiteralPath $layout.Scripts -File)
    Assert-True ($installed.Count -eq 10) 'Fresh install contains only ten allowlisted Lua'
    Assert-True ((Get-ChildItem -LiteralPath $layout.Ipc -Force | Measure-Object).Count -eq 0) 'Unknown build leaves IPC empty'
    Assert-True ((@(Get-BacchusInstallPlan -Layout $layout -Repository $fixtureRepository)).Count -eq 0) 'Repeated install is idempotent'
    # Preserve BOM, CRLF, local comments, other mods and unknown mod files.
    $mods=[byte[]](@(239,187,191)+$utf8.GetBytes("OtherMod : 0`r`nBacchusTrainer : 0 ; keep`r`n"))
    [IO.File]::WriteAllBytes($layout.ModsFile,$mods)
    Write-Text (Join-Path $layout.Scripts 'main.lua') 'old fixture main'
    Write-Text (Join-Path $layout.Scripts 'my-extra-file.txt') 'keep unknown file'
    $backup=Install-BacchusBackend -ProcessSnapshot @() -Layout $layout -Changes @(Get-BacchusInstallPlan -Layout $layout -Repository $fixtureRepository)
    Assert-True ([Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $backup 'Mods\mods.txt'))) -ceq [Convert]::ToBase64String($mods)) 'Original mods bytes backed up'
    $updated=[IO.File]::ReadAllBytes($layout.ModsFile)
    Assert-True ($updated[0] -eq 239 -and $utf8.GetString($updated).Contains("OtherMod : 0`r`nBacchusTrainer : 1 ; keep`r`n")) 'Other mods, BOM, CRLF and comment preserved'
    Assert-True ([IO.File]::ReadAllText((Join-Path $layout.Scripts 'my-extra-file.txt')) -ceq 'keep unknown file') 'Unknown files preserved'
    Write-Text $layout.ModsFile 'BacchusTrainer : maybe'
    $before=Snapshot $temp
    Assert-Throws { Get-BacchusInstallPlan -Layout $layout -Repository $fixtureRepository } 'Malformed mods entry refuses install'
    Assert-True ((Snapshot $temp) -ceq $before) 'Validation failure writes nothing'
    Write-Text $layout.ModsFile 'BacchusTrainer : 1'
    $status=Get-BacchusConnectionStatus -IpcDir $layout.Ipc
    Assert-True (-not $status.Connected) 'Missing state is disconnected'
    $statePath=Join-Path $layout.Ipc 'state.json'
    Write-Text $statePath '{"protocol":1,"bridge_revision":4,"ready":true,"features":{"cards":true,"rules":false}}'
    $before=Snapshot $temp
    $status=Get-BacchusConnectionStatus -IpcDir $layout.Ipc
    Assert-True ($status.Connected -and $status.Fresh -and $status.Features.Count -eq 1 -and $status.Features[0] -ceq 'cards') 'Fresh protocol/bridge state and actual features'
    Assert-True ((Snapshot $temp) -ceq $before) 'Connection diagnostic is read-only'
    [IO.File]::SetLastWriteTimeUtc($statePath,[DateTime]::UtcNow.AddSeconds(-20))
    Assert-True (-not (Get-BacchusConnectionStatus -IpcDir $layout.Ipc).Connected) 'Stale state is disconnected'
    Write-Text $statePath '{"protocol":true,"bridge_revision":4,"ready":true,"features":{}}'
    Assert-True (-not (Get-BacchusConnectionStatus -IpcDir $layout.Ipc).Connected) 'Boolean protocol is not accepted as 1'
    Write-Text $statePath '{"protocol":1,"bridge_revision":3,"ready":true,"features":{}}'
    Assert-True (-not (Get-BacchusConnectionStatus -IpcDir $layout.Ipc).Connected) 'Old bridge is diagnosed'
    Write-Text $statePath '{"protocol":1,"bridge_revision":4,"ready":true,"features":{}}'
    Write-Text (Join-Path $layout.Ipc 'request.json') '{"protocol":1,"id":"test-readonly","action":"coins"}'
    Write-Text (Join-Path $layout.Ipc 'response.json') '{"protocol":1,"id":"wrong","action":"coins","ok":true}'
    Assert-True ((Get-BacchusConnectionStatus -IpcDir $layout.Ipc).Ack -ceq 'no_matching_existing_ack') 'Wrong ID never counts as ACK'
    Write-Text (Join-Path $layout.Ipc 'response.json') '{"protocol":1,"id":"test-readonly","action":"coins","ok":false}'
    $status=Get-BacchusConnectionStatus -IpcDir $layout.Ipc
    Assert-True ($status.Ack -ceq 'matched_existing_ack' -and $status.AckOK -eq $false) 'Existing failed ACK stays failed, not new ping proof'
    $before=Snapshot $temp
    $ping=Invoke-BacchusPing -IpcDir $layout.Ipc -TimeoutSeconds 0.1
    Assert-True (-not $ping.Sent -and -not $ping.Supported -and (Snapshot $temp) -ceq $before) 'Old backend never gets an unsupported request'
    Write-Text $statePath '{"protocol":1,"bridge_revision":5,"ready":true,"features":{"ping":true}}'
    $uiStatus=Join-Path $layout.Ipc 'ui-status-windows.json'
    Write-Text $uiStatus '{"version":"0.4.1"}'
    $before=Snapshot $temp
    $ping=Invoke-BacchusPing -IpcDir $layout.Ipc -TimeoutSeconds 0.1
    Assert-True (-not $ping.Sent -and (Snapshot $temp) -ceq $before) 'Fresh GUI status prevents ACK consumption race'
    [IO.File]::Delete($uiStatus)
    Write-Text (Join-Path $layout.Ipc 'request.json') '{"protocol":1,"id":"business-pending","action":"give_card"}'
    $before=Snapshot $temp
    $ping=Invoke-BacchusPing -IpcDir $layout.Ipc -TimeoutSeconds 0.1
    Assert-True (-not $ping.Sent -and (Snapshot $temp) -ceq $before) 'Outstanding business action is never replaced by ping'
    Write-Text (Join-Path $layout.Ipc 'response.json') '{"protocol":1,"id":"business-pending","action":"give_card","ok":true}'
    $ping=Invoke-BacchusPing -IpcDir $layout.Ipc -TimeoutSeconds 0.1
    Assert-True ($ping.Sent -and -not $ping.OK) 'Ping timeout is not reported as success'
    $request=[IO.File]::ReadAllText((Join-Path $layout.Ipc 'request.json')) | ConvertFrom-Json
    Assert-True ($request.action -ceq 'ping' -and $request.id.StartsWith('ps-ping-') -and $request.PSObject.Properties.Name.Count -eq 3) 'Diagnostic sends only protocol/id/ping'
    Write-Text (Join-Path $layout.Ipc 'response.json') (@{protocol=1;id=$request.id;action='ping';ok=$true;code='pong'} | ConvertTo-Json -Compress)
    # An isolated fake loop acknowledges only the temporary fixture's ping.
    $job=Start-Job -ArgumentList $layout.Ipc,$request.id -ScriptBlock {
        param($directory,$previousID)
        $deadline=[DateTime]::UtcNow.AddSeconds(8)
        while ([DateTime]::UtcNow -lt $deadline) {
            try {
                $request=[IO.File]::ReadAllText((Join-Path $directory 'request.json')) | ConvertFrom-Json
                if ($request.action -eq 'ping' -and $request.id -ne $previousID) {
                    $reply=@{protocol=1;id=$request.id;action='ping';ok=$true;code='pong'} | ConvertTo-Json -Compress
                    [IO.File]::WriteAllText((Join-Path $directory 'response.json'),$reply,(New-Object Text.UTF8Encoding($false)))
                    return
                }
            } catch { }
            Start-Sleep -Milliseconds 30
        }
        throw 'isolated fake loop did not receive a ping'
    }
    try {
        Write-Text $statePath '{"protocol":1,"bridge_revision":5,"ready":false,"features":{"ping":true}}'
        Assert-True ((Get-BacchusConnectionStatus -IpcDir $layout.Ipc).HandshakeAvailable) 'Readable bridge may handshake even when gameplay is not ready'
        $ping=Invoke-BacchusPing -IpcDir $layout.Ipc -TimeoutSeconds 6
        Assert-True ($ping.Sent -and $ping.OK) 'Unique ping obtains a matching pong from isolated fake loop'
        Wait-Job $job -Timeout 8 | Out-Null
        Receive-Job $job -ErrorAction Stop | Out-Null
    } finally { Remove-Job $job -Force }
    # Dummy offline runtime fixture, never executable. Only the manifest-listed
    # files may install; pre-existing runtimes/settings must remain untouched.
    $offline=Join-Path $fixtureRepository 'third-party\ue4ss-v4.0.0'
    $bundleFiles=@()
    foreach ($relative in @('dwmapi.dll','ue4ss/UE4SS.dll','ue4ss/UE4SS-settings.ini','ue4ss/UE4SS-LICENSE-MIT.txt','ue4ss/UE4SS_SDK_Backends/UE4SS.json')) {
        $path=Join-Path $offline $relative
        Write-Text $path ('fixture only, not runtime: '+$relative)
        $bundleFiles+=@{path=$relative;sha256=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()}
    }
    Write-Text (Join-Path $offline 'manifest.json') (@{version='4.0.0';files=$bundleFiles} | ConvertTo-Json -Depth 5)
    $newGame=Join-Path $temp 'offline-game\Binaries\Win64'
    Write-Text (Join-Path $newGame 'PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe') 'fixture only, not executable'
    $newLayout=New-BacchusLayout -GameDir $newGame -IpcDir (Join-Path $temp 'offline-fixture-ipc')
    $before=Snapshot $temp
    $plan=@(Get-BacchusInstallPlan -Layout $newLayout -Repository $fixtureRepository)
    Assert-True ($plan.Count -eq 18 -and (Snapshot $temp) -ceq $before) 'Offline runtime plus backend plan is allowlisted and read-only'
    [void](Install-BacchusBackend -ProcessSnapshot @() -Layout $newLayout -Changes $plan)
    Assert-True ((Get-BacchusRuntimeCheck $newLayout).Runtime -and (Get-BacchusRuntimeCheck $newLayout).Proxy) 'Offline runtime and root proxy installed from verified local manifest'
    Write-Text (Join-Path $newLayout.Ue4ss 'UE4SS-settings.ini') 'user custom configuration'
    $plan=@(Get-BacchusInstallPlan -Layout $newLayout -Repository $fixtureRepository)
    Assert-True ($plan.Count -eq 0) 'Existing complete runtime/settings are not reset'
    Write-Text $newLayout.Proxy 'different proxy owned by another mod'
    $before=Snapshot $temp
    Assert-Throws { Get-BacchusInstallPlan -Layout $newLayout -Repository $fixtureRepository } 'Different root proxy reports conflict rather than overwrite'
    Assert-True ((Snapshot $temp) -ceq $before) 'Proxy conflict does not modify any file'
    Write-Text (Join-Path $offline 'dwmapi.dll') 'corrupt fixture'
    Assert-Throws { Get-BacchusInstallPlan -Layout $newLayout -Repository $fixtureRepository } 'Offline runtime digest mismatch is refused'
    Write-Host "Passed $passed isolated Windows setup assertions; no real Steam/game/IPC access."
    exit 0
} finally {
    if ([IO.Directory]::Exists($temp)) { Remove-Item -LiteralPath $temp -Recurse -Force }
}
