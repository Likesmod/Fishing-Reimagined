<#
 Fishing Reimagined - build the public release on YOUR Windows PC (developers only; players never need PowerShell, CMD or Python).
 Easiest: double-click build\build_release.bat.   Or from PowerShell (normal window, not administrator):   .\build\build_release.ps1
 Nothing has to be copied by hand: every file this script needs is inside the kit (build\, setup\, payload\, public_package\, docs\).
 What it makes, in <kit>\dist\ :
   Fishing_Reimagined_v<ver>.zip               what players download: FishingReimagined_Setup.exe + README.txt + HOW_TO_PLAY.txt
   Fishing_Reimagined_v<ver>_update.zip        the verified update package that the launcher downloads from GitHub Releases
   Fishing_Reimagined_v<ver>_update.zip.sha256 its published checksum
   RELEASE_NOTES_v<ver>.md                     the GitHub release text (from docs\CHANGELOG.txt)
   SHA256SUMS_dist.txt                         the SHA-256 of every file above, written after the last exe exists
 It uploads NOTHING. You publish on GitHub yourself, after testing (see docs\RELEASE_PUBLISHING_CHECKLIST.txt).
 If any step fails the script stops at once, says which step and why, and returns exit code 1 (no half-finished dist\ is left looking complete).
#>
param([switch]$SkipHelperBuild, [switch]$SkipNativeBuild)
$ErrorActionPreference = "Stop"
$kit     = Split-Path -Parent $PSScriptRoot
$build   = $PSScriptRoot                                  # <kit>\build   (make_sums.py and make_release_assets.py live HERE)
$payload = Join-Path $kit "payload"; $setup = Join-Path $kit "setup"; $dist = Join-Path $kit "dist"
$sums    = Join-Path $build "make_sums.py"
$assets  = Join-Path $build "make_release_assets.py"
$work    = Join-Path $env:TEMP "fr_build"
$script:step = "start"
function Step($text) { $script:step = $text; Write-Host $text }
function Need($ok, $msg) { if (-not $ok) { throw $msg } }
function Invoke-FRPython { & $script:pyexe @script:pyargs @args }

try {
  Step "0/9 Checking that the kit is complete"
  $required = @(
    @($sums, "build\make_sums.py"), @($assets, "build\make_release_assets.py"),
    @((Join-Path $payload "VERSION.txt"), "payload\VERSION.txt"), @((Join-Path $payload "scripts"), "payload\scripts"),
    @((Join-Path $payload "tools\keep_release_helper.py"), "payload\tools\keep_release_helper.py"),
    @((Join-Path $setup "FishingReimagined_Setup.py"), "setup\FishingReimagined_Setup.py"), @((Join-Path $setup "install.py"), "setup\install.py"),
    @((Join-Path $setup "fr_update.py"), "setup\fr_update.py"), @((Join-Path $setup "FishingReimagined_Setup.ico"), "setup\FishingReimagined_Setup.ico"),
    @((Join-Path $kit "public_package\README.txt"), "public_package\README.txt"), @((Join-Path $kit "public_package\HOW_TO_PLAY.txt"), "public_package\HOW_TO_PLAY.txt"),
    @((Join-Path $kit "native\fr-keep-launcher\build.ps1"), "native\fr-keep-launcher\build.ps1"), @((Join-Path $kit "native\fr-keep-launcher\src\plugin.cpp"), "native\fr-keep-launcher\src\plugin.cpp"),
    @((Join-Path $kit "docs\CHANGELOG.txt"), "docs\CHANGELOG.txt"))
  $missing = @($required | Where-Object { -not (Test-Path $_[0]) } | ForEach-Object { $_[1] })
  Need ($missing.Count -eq 0) ("These files are missing from the kit: " + ($missing -join ", ") + ". Unzip the whole Developer Extras ZIP again; do not move files out of it.")

  # which Python: the "py" launcher, else "python"
  if (Get-Command py -ErrorAction SilentlyContinue) { $script:pyexe = "py"; $script:pyargs = @("-3") }
  elseif (Get-Command python -ErrorAction SilentlyContinue) { $script:pyexe = "python"; $script:pyargs = @() }
  else { throw "Python 3 was not found. Install it from https://www.python.org/downloads/ (keep 'py launcher' and 'tcl/tk and IDLE' ticked), then run this again." }

  Step "1/9 Checking Python, Tk and PyInstaller"
  Invoke-FRPython -c "import sys, tkinter; assert sys.version_info >= (3, 8); print('Python', sys.version.split()[0], 'Tk', tkinter.TkVersion)"
  Need ($LASTEXITCODE -eq 0) "This Python is older than 3.8 or has no Tk. Reinstall Python from python.org and keep 'tcl/tk and IDLE' ticked."
  Invoke-FRPython -m pip install --upgrade pyinstaller
  Need ($LASTEXITCODE -eq 0) "pip could not install PyInstaller (internet needed for this step)"

  if (Test-Path $work) { Remove-Item $work -Recurse -Force }
  New-Item -ItemType Directory -Path $work | Out-Null
  if (Test-Path $dist) { Remove-Item $dist -Recurse -Force }
  New-Item -ItemType Directory -Path $dist | Out-Null

  if (-not $SkipHelperBuild) {
    Step "2/9 Building the windowless KEEP helper"
    Copy-Item (Join-Path $payload "tools\keep_release_helper.py") $work
    Push-Location $work
    try { Invoke-FRPython -m PyInstaller --onefile --noconsole --noconfirm --clean --name FishingReimagined_KeepHelper keep_release_helper.py; $rc = $LASTEXITCODE } finally { Pop-Location }
    Need ($rc -eq 0) "helper build failed (see the PyInstaller messages above)"
    $hexe = Join-Path $work "dist\FishingReimagined_KeepHelper.exe"
    Need (Test-Path $hexe) "the helper exe was not produced"
    Copy-Item $hexe (Join-Path $payload "tools\FishingReimagined_KeepHelper.exe") -Force
  } else { Write-Host "2/9 Helper build skipped (-SkipHelperBuild): using payload\tools as it is" }

  if (-not $SkipNativeBuild) {
    Step "3/9 Building the KEEP helper startup plugin (plugins\fr-keep-launcher.asi, needs Visual Studio C++ build tools)"
    $nb = Join-Path $kit "native\fr-keep-launcher\build.ps1"
    Need (Test-Path $nb) "native\fr-keep-launcher\build.ps1 is missing from the kit"
    $asi = Join-Path $payload "plugins\fr-keep-launcher.asi"
    if (Test-Path $asi) { Remove-Item $asi -Force }
    & powershell -NoProfile -ExecutionPolicy Bypass -File $nb -Out $asi
    Need (($LASTEXITCODE -eq 0) -and (Test-Path $asi)) "the startup plugin did not build (messages above). Install 'Build Tools for Visual Studio' with the 'Desktop development with C++' workload (free) and run this again, or use -SkipNativeBuild to build a release WITHOUT the startup plugin (players would then have to start the game with the Play.bat launcher)."
    $ab = [IO.File]::ReadAllBytes($asi)
    Need (($ab.Length -gt 8192) -and ($ab[0] -eq 0x4D) -and ($ab[1] -eq 0x5A)) "plugins\fr-keep-launcher.asi is not a Windows DLL"
    $at = [Text.Encoding]::ASCII.GetString($ab)
    Need ($at.Contains("vise_plugin_init") -and $at.Contains("vise_plugin_shutdown")) "plugins\fr-keep-launcher.asi does not export the VISE entry points"
  } else { Write-Host "3/9 Startup plugin build skipped (-SkipNativeBuild): payload\plugins is used as it is (it may have no fr-keep-launcher.asi)" }

  Step "4/9 Regenerating payload\SHA256SUMS.txt (after the helper exe exists)"
  Invoke-FRPython $sums $payload
  Need ($LASTEXITCODE -eq 0) "make_sums.py failed (build\make_sums.py)"
  Invoke-FRPython $sums $payload --check
  Need ($LASTEXITCODE -eq 0) "payload\SHA256SUMS.txt does not match the payload files"

  Step "5/9 Self-test of the helper (it needs no game and no other helper)"
  $hx = Join-Path $payload "tools\FishingReimagined_KeepHelper.exe"
  Need (Test-Path $hx) "payload\tools\FishingReimagined_KeepHelper.exe is missing: run without -SkipHelperBuild"
  $stlog = Join-Path $env:TEMP "FishingReimagined_keep_helper.log"
  if (Test-Path $stlog) { Remove-Item $stlog -Force }
  $p = Start-Process $hx -ArgumentList "--selftest" -Wait -PassThru
  Write-Host "helper self-test exit code: $($p.ExitCode)"
  if (Test-Path $stlog) { Get-Content $stlog -Tail 8 }
  Need ($p.ExitCode -eq 0) "helper self-test failed (details above and in $stlog)"
  Need ((Test-Path $stlog) -and ((Get-Content $stlog -Raw) -match "SELFTEST PASS")) "helper self-test did not report SELFTEST PASS in $stlog"

  Step "6/9 Building FishingReimagined_Setup.exe (the whole mod package is embedded)"
  $ico = Join-Path $setup "FishingReimagined_Setup.ico"
  Push-Location $work
  try {
    Invoke-FRPython -m PyInstaller --onefile --windowed --noconfirm --clean --name FishingReimagined_Setup --icon $ico `
      --paths $setup --add-data "$ico;." --add-data "$payload;payload" (Join-Path $setup "FishingReimagined_Setup.py")
    $rc = $LASTEXITCODE
  } finally { Pop-Location }
  Need ($rc -eq 0) "Setup build failed (see the PyInstaller messages above)"
  $exe = Join-Path $work "dist\FishingReimagined_Setup.exe"
  Need (Test-Path $exe) "Setup exe was not produced"

  Step "7/9 Checking the payload checksums once more (nothing changed while the exes were built)"
  Invoke-FRPython $sums $payload --check
  Need ($LASTEXITCODE -eq 0) "payload\SHA256SUMS.txt changed while building: run the build again"

  Step "8/9 Making the release files in dist\ (and their checksums, written after the last exe exists)"
  Invoke-FRPython $assets --kit $kit --setup $exe --out $dist
  Need ($LASTEXITCODE -eq 0) "make_release_assets.py failed (build\make_release_assets.py)"
  $need = @("Fishing_Reimagined_v*.zip", "*_update.zip", "*_update.zip.sha256", "RELEASE_NOTES_v*.md", "SHA256SUMS_dist.txt")
  foreach ($pat in $need) { Need ($null -ne (Get-ChildItem $dist -Filter $pat -File | Select-Object -First 1)) "dist\ is missing a file matching $pat" }

  Step "9/9 Done"
  Write-Host "Files in $dist :"
  Get-FileHash (Get-ChildItem $dist -File | ForEach-Object FullName) -Algorithm SHA256 | Format-Table Hash, Path -AutoSize
  Write-Host "BUILD OK. Nothing was uploaded or published. Test on a COPY of your VODKA folder first, then publish by hand (docs\RELEASE_PUBLISHING_CHECKLIST.txt)."
  exit 0
}
catch {
  Write-Host ""
  Write-Host "BUILD FAILED at step: $($script:step)" -ForegroundColor Red
  Write-Host $_.Exception.Message -ForegroundColor Red
  if (Test-Path $dist) { Write-Host "dist\ was NOT completed: do not publish anything from it." -ForegroundColor Red }
  exit 1
}
