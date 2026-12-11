param([Parameter(Mandatory=$true)][string]$TrainerExe,[string]$Report='build/windows-process-self-test.json')
$ErrorActionPreference='Stop'
$exe=[IO.Path]::GetFullPath($TrainerExe)
$root=Join-Path ([IO.Path]::GetTempPath()) ('pukey-process-'+[Guid]::NewGuid().ToString('N'))
$ipc=Join-Path $root 'ipc';$profile=Join-Path $root 'profile'
$first=$null;$second=$null;$failures=New-Object Collections.Generic.List[string]
$result=[ordered]@{ok=$false;game_runtime_tested=$false;physical_keyboard_injected=$false;game_requests_sent=0}
function Start-IsolatedTrainer([string]$directory) {
    $info=New-Object Diagnostics.ProcessStartInfo
    $info.FileName=$exe;$info.Arguments='--ipc-dir "'+$directory+'"';$info.UseShellExecute=$false
    $info.EnvironmentVariables['LOCALAPPDATA']=$profile
    return [Diagnostics.Process]::Start($info)
}
try {
    [IO.Directory]::CreateDirectory($ipc)|Out-Null
    [IO.Directory]::CreateDirectory($profile)|Out-Null
    $fixture='{"protocol":1,"ready":true,"features":{},"glasses":[],"message":"Isolated process smoke test"}'
    [IO.File]::WriteAllText((Join-Path $ipc 'state.json'),$fixture,(New-Object Text.UTF8Encoding($false)))
    $first=Start-IsolatedTrainer $ipc
    $status=$null;$deadline=[DateTime]::UtcNow.AddSeconds(12)
    while([DateTime]::UtcNow -lt $deadline) {
        $first.Refresh();if($first.HasExited){throw 'Primary trainer exited during startup'}
        try {
            $status=[IO.File]::ReadAllText((Join-Path $ipc 'ui-status-windows.json'))|ConvertFrom-Json
            if($status.pid -eq $first.Id){break}
        } catch {}
        Start-Sleep -Milliseconds 100
    }
    if(-not $status -or $status.pid -ne $first.Id){throw 'No heartbeat from the primary production process'}
    $result.primary_process_heartbeat=$true
    $result.f5_registered=[bool]$status.f5_registered;$result.f6_registered=[bool]$status.f6_registered
    if(-not $result.f5_registered -or -not $result.f6_registered){throw 'Windows OS did not register both F5 and F6'}
    $second=Start-IsolatedTrainer (Join-Path $root 'duplicate-ipc')
    if(-not $second.WaitForExit(8000)){throw 'Duplicate process did not exit'}
    if($second.ExitCode -ne 0){throw ('Duplicate exit code '+$second.ExitCode)}
    $first.Refresh();if($first.HasExited){throw 'Duplicate launch terminated the primary'}
    if([IO.File]::Exists((Join-Path $root 'duplicate-ipc/ui-status-windows.json'))){throw 'Duplicate process created another panel heartbeat'}
    $result.real_duplicate_process_rejected=$true
    if([IO.File]::Exists((Join-Path $ipc 'request.json'))){throw 'Startup smoke test unexpectedly sent a gameplay request'}
    $result.no_game_requests=$true
    $result.private_localappdata=$true
    $result.ok=$true
} catch {$failures.Add($_.Exception.Message)}
finally {
    foreach($process in @($second,$first)) {
        if($null -ne $process) {
            try {$process.Refresh();if(-not $process.HasExited){$process.Kill();$process.WaitForExit(5000)|Out-Null}}catch{}
            $process.Dispose()
        }
    }
    $result.failures=$failures.ToArray()
    $path=[IO.Path]::GetFullPath($Report);[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))|Out-Null
    [IO.File]::WriteAllText($path,($result|ConvertTo-Json -Depth 8),(New-Object Text.UTF8Encoding($false)))
    if([IO.Directory]::Exists($root)){[IO.Directory]::Delete($root,$true)}
}
Write-Output ($result|ConvertTo-Json -Depth 8)
if(-not $result.ok){exit 1}
