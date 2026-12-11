$ErrorActionPreference = 'Stop'
$sourceDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path $vswhere)) { throw 'Install Visual Studio 2022 C++ Build Tools (Desktop development with C++).' }
    $vsPath = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (-not $vsPath) { throw 'Visual Studio x64 C++ toolchain was not found.' }
    $vcvars = Join-Path $vsPath 'VC\Auxiliary\Build\vcvars64.bat'
    $environment = & $env:ComSpec /d /s /c "`"$vcvars`" >nul && set"
    if ($LASTEXITCODE -ne 0) { throw 'vcvars64.bat failed.' }
    foreach ($line in $environment) {
        if ($line -match '^([^=]+)=(.*)$') { [Environment]::SetEnvironmentVariable($matches[1], $matches[2], 'Process') }
    }
}
if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) { throw 'cl.exe is unavailable after MSVC environment setup.' }
Push-Location $sourceDir
try {
    New-Item -ItemType Directory -Force build, dist | Out-Null
    & rc.exe /nologo /fo build\TrainerWin.res TrainerWin.rc
    if ($LASTEXITCODE -ne 0) { throw "Resource compiler failed: $LASTEXITCODE" }
    & cl.exe /nologo /std:c++17 /EHsc /utf-8 /W4 /WX /MT /O2 /DUNICODE /D_UNICODE /D_WIN32_WINNT=0x0A00 `
        TrainerWin.cpp /Fo:build\TrainerWin.obj /Fe:dist\PukeyGoddessTrainer.exe `
        /link /SUBSYSTEM:WINDOWS /MANIFEST:NO /INCREMENTAL:NO build\TrainerWin.res user32.lib gdi32.lib comctl32.lib shell32.lib ole32.lib dwmapi.lib windowscodecs.lib uuid.lib uxtheme.lib
    if ($LASTEXITCODE -ne 0) { throw "C++ compiler failed: $LASTEXITCODE" }
    Copy-Item vendor\nlohmann\LICENSE.MIT dist\LICENSE-nlohmann-json.txt -Force
    Write-Host "Built $sourceDir\dist\PukeyGoddessTrainer.exe (MSVC /MT)"
} finally { Pop-Location }
