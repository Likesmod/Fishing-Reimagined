# Builds fr-keep-launcher.asi with the Visual Studio C++ tools. Called by build_release.ps1; can also be run alone:
#   powershell -ExecutionPolicy Bypass -File build.ps1 -Out <path\to\fr-keep-launcher.asi>
param([Parameter(Mandatory=$true)][string]$Out)
$ErrorActionPreference = "Stop"
$here = $PSScriptRoot
$vsw = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
$cl = Get-Command cl.exe -ErrorAction SilentlyContinue
$env64 = $null
if (-not $cl) {
    if (-not (Test-Path $vsw)) { throw "Visual Studio C++ build tools were not found. Install 'Build Tools for Visual Studio' with the 'Desktop development with C++' workload (free), then run the build again." }
    $vs = & $vsw -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (-not $vs) { throw "Visual Studio is installed but the 'Desktop development with C++' workload is missing. Add it in the Visual Studio Installer, then run the build again." }
    $vcvars = Join-Path $vs "VC\Auxiliary\Build\vcvars64.bat"
    if (-not (Test-Path $vcvars)) { throw "vcvars64.bat was not found in $vs" }
    $env64 = $vcvars
}
$work = Join-Path ([IO.Path]::GetTempPath()) ("frkl_" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $work | Out-Null
try {
    $src = Join-Path $here "src\plugin.cpp"; $inc = Join-Path $here "third_party\include"; $core = Join-Path $here "src"
    $obj = Join-Path $work "plugin.obj"; $dll = Join-Path $work "fr-keep-launcher.asi"
    $clcmd = "cl /nologo /std:c++20 /O2 /EHsc /MT /W3 /LD /DUNICODE /D_UNICODE /I`"$inc`" /I`"$core`" `"$src`" /Fo`"$obj`" /Fe`"$dll`" /link bcrypt.lib /DLL"
    if ($env64) { $line = "`"$env64`" >nul && $clcmd" } else { $line = $clcmd }
    $log = Join-Path $work "cl.log"
    cmd /c "$line > `"$log`" 2>&1"
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $dll)) { Get-Content $log | Write-Host; throw "the C++ compiler failed (output above)" }
    $outDir = Split-Path -Parent $Out
    if ($outDir -and -not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir | Out-Null }
    Copy-Item $dll $Out -Force
    Write-Host ("built " + $Out + " (" + (Get-Item $Out).Length + " bytes)")
} finally { Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue }
