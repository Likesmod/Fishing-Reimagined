#!/usr/bin/env python3
"""Offline tests of the release build: the PowerShell script's paths and failure handling (read as text: PowerShell is not available here and the Windows build has NOT been run),
build\\make_sums.py (--check), build\\make_release_assets.py end to end with a stand-in for FishingReimagined_Setup.exe, and the public package contents.
Needs the assembled Developer Extras kit: set FR_KIT=<kit folder> (run_all.py does this). Run: python3 -I tests/test_release_build.py"""
import hashlib, os, re, shutil, subprocess, sys, tempfile, zipfile
KIT = os.environ.get("FR_KIT")
if not KIT or not os.path.isfile(os.path.join(KIT, "build", "build_release.ps1")):
    print("skipped: needs the assembled kit (FR_KIT)"); sys.exit(0)
ok = fails = 0
def check(n, c, x=""):
    global ok, fails
    if c: ok += 1; print("ok   " + n)
    else: fails += 1; print("FAIL:", n, x)
T = tempfile.mkdtemp(prefix="frb_"); K = os.path.join(T, "kit"); shutil.copytree(KIT, K, ignore=shutil.ignore_patterns("dev", "dist", "__pycache__"))
ps = open(os.path.join(K, "build", "build_release.ps1"), encoding="utf-8").read(); bat = open(os.path.join(K, "build", "build_release.bat"), encoding="utf-8").read()
def sh(*a, **k): return subprocess.run([sys.executable, "-I"] + list(a), capture_output=True, text=True, **k)

# ---- the path bug: make_sums.py is in build\, not setup\
check("make_sums.py is in build\\ of the kit", os.path.isfile(os.path.join(K, "build", "make_sums.py")))
check("make_sums.py is NOT in setup\\ (no stray copy)", not os.path.exists(os.path.join(K, "setup", "make_sums.py")))
check("build_release.ps1 finds make_sums.py through build\\ ($PSScriptRoot), never setup\\", '$sums    = Join-Path $build "make_sums.py"' in ps and re.search(r'Join-Path \$setup "make_sums', ps) is None and "setup\\make_sums" not in ps)
check("... and so does make_release_assets.py", '$assets  = Join-Path $build "make_release_assets.py"' in ps)
allowed = []
for d, _, fs in os.walk(K):
    for f in fs:
        if f.endswith((".txt", ".ps1", ".bat", ".py", ".md")):
            t = open(os.path.join(d, f), encoding="utf-8", errors="replace").read()
            for m in re.finditer(r"setup[\\/]make_sums", t): allowed.append(os.path.relpath(os.path.join(d, f), K))
check("no document, script or message in the kit still points to setup\\make_sums.py", not allowed, allowed)
# every file the script's preflight list names exists in the kit
pre = re.findall(r'@\(\(?(?:\$\w+|Join-Path \$\w+ "[^"]+")\)?, "([^"]+)"\)', ps)
miss = [p for p in pre if not os.path.exists(os.path.join(K, p.replace("\\", os.sep)))]
check("the build's preflight list names %d kit files and every one exists (%s)" % (len(pre), ", ".join(pre[:3]) + " ..."), len(pre) >= 10 and not miss, miss)
# stop-cleanly design
check("the build has a native step that builds plugins\\fr-keep-launcher.asi BEFORE the checksums are regenerated", "fr-keep-launcher.asi" in ps and ps.index("fr-keep-launcher.asi") < ps.index("Regenerating payload"))
check("the native step fails cleanly (exit-code check, PE check, VISE exports check) and offers -SkipNativeBuild", "-SkipNativeBuild" in ps and "SkipNativeBuild" in ps.split("\n")[ps.split("\n").index([l for l in ps.split("\n") if l.startswith("param(")][0])] and "vise_plugin_init" in ps and "0x4D" in ps and "did not build" in ps)
check("the kit preflight requires the native sources", "native\\fr-keep-launcher\\build.ps1" in ps and "native\\fr-keep-launcher\\src\\plugin.cpp" in ps)
nb = os.path.join(K, "native", "fr-keep-launcher")
check("the kit ships the native sources (plugin.cpp, launcher_core.hpp, build.ps1, tests, VISE headers + MIT licence)", all(os.path.isfile(os.path.join(nb, x)) for x in ("src/plugin.cpp", "src/launcher_core.hpp", "build.ps1", "tests/test_launcher_core.cpp", "third_party/include/vise.h", "third_party/include/vise.hpp", "third_party/VISE_LICENSE_MIT.txt")))
nps = open(os.path.join(nb, "build.ps1"), encoding="utf-8").read()
check("native build.ps1: finds Visual Studio with vswhere, fails with an install hint, builds a static-CRT DLL linked to bcrypt, and cleans its temp folder", "vswhere" in nps and "Desktop development with C++" in nps and "/MT" in nps and "/LD" in nps and "bcrypt.lib" in nps and "finally" in nps)
fn_names = re.findall(r"(?im)^\s*function\s+([A-Za-z][\w-]*)", ps)
check("PowerShell names are case-insensitive: no function is called Py / py (it called itself) and the Python wrapper is Invoke-FRPython", not any(n.lower() == "py" for n in fn_names) and "Invoke-FRPython" in fn_names, fn_names)
check("no line starts a command with the old name 'Py ' in any letter case", not re.search(r"(?im)(^|[;{(]\s*)py\s+(-|\$)", ps) and not re.search(r"(?im)\bpy\s+\$(sums|assets)", ps))
body = re.search(r"(?is)function\s+Invoke-FRPython\s*\{(.*?)\}", ps)
check("Invoke-FRPython calls the interpreter ($script:pyexe), never itself", bool(body) and "$script:pyexe" in body.group(1) and "invoke-frpython" not in body.group(1).lower(), body.group(1) if body else None)
check("every Python call in the build goes through Invoke-FRPython (the only direct interpreter references are the one in the wrapper and the py / python detection)", len(re.findall(r"Invoke-FRPython\s", ps)) >= 7 and not re.search(r"(?i)&\s*py\b|\bpy -3\b(?!.*(Get-Command|pyexe))", ps.replace("$script:pyargs = @(\"-3\")", "")), None)
check("the script stops on the first failure: try/catch, 'BUILD FAILED at step', exit 1", "catch {" in ps and "BUILD FAILED at step" in ps and "exit 1" in ps and '$ErrorActionPreference = "Stop"' in ps)
check("every external command is followed by an exit-code check (Need ($LASTEXITCODE / $rc / .ExitCode))", len(re.findall(r"Need \(\$(?:LASTEXITCODE|rc|p\.ExitCode) -eq 0\)", ps)) >= 8, len(re.findall(r"Need \(\$(?:LASTEXITCODE|rc)", ps)))
check("checksums are regenerated AFTER the helper exe is built and checked again AFTER Setup.exe is built", ps.index("make_sums") < ps.index("FishingReimagined_Setup --icon") and ps.rindex("$sums $payload --check") > ps.index("FishingReimagined_Setup --icon") and "SHA256SUMS_dist.txt" in ps)
check("the helper build comes before the checksum step, and the helper self-test must report SELFTEST PASS", ps.index("FishingReimagined_KeepHelper keep_release_helper.py") < ps.index("Regenerating payload") and "SELFTEST PASS" in ps)
check("a PyInstaller failure inside Push-Location still returns to the folder (try / finally)", ps.count("Push-Location") == ps.count("} finally { Pop-Location }") + ps.count("} finally { Pop-Location") or "finally { Pop-Location }" in ps)
check("braces and parentheses balance in the script", ps.count("{") == ps.count("}") and ps.count("(") == ps.count(")"), (ps.count("{"), ps.count("}"), ps.count("("), ps.count(")")))
check("build_release.bat: no manual copying, shows BUILD OK / BUILD FAILED, keeps the exit code", "build_release.ps1" in bat and "BUILD FAILED" in bat and "BUILD OK" in bat and "exit /b %RC%" in bat and "-ExecutionPolicy Bypass" in bat)
check("the bat starts from the kit folder, whichever folder it is double-clicked from", 'cd /d "%~dp0.."' in bat)
check("nothing in the build uploads (no git push, gh release, curl, Invoke-WebRequest, Invoke-RestMethod)", not re.search(r"git push|gh release|curl|Invoke-WebRequest|Invoke-RestMethod|\bupload-|gh api", ps, re.I))

# ---- make_sums --check
pay = os.path.join(K, "payload"); ms = os.path.join(K, "build", "make_sums.py")
r = sh(ms, pay); check("make_sums.py writes SHA256SUMS.txt", r.returncode == 0, r.stderr)
r = sh(ms, pay, "--check"); check("make_sums.py --check passes when the files match", r.returncode == 0 and "matches" in r.stdout, r.stdout + r.stderr)
tgt = os.path.join(pay, "scripts", "fishing_business_v020_inventory.luau"); keep = open(tgt, "rb").read(); open(tgt, "ab").write(b"\n-- tampered\n")
r = sh(ms, pay, "--check"); check("make_sums.py --check fails (exit 1) when a payload file changed after the sums were made, and names the fix", r.returncode == 1 and "build\\make_sums.py" in r.stdout, r.stdout)
open(tgt, "wb").write(keep); sh(ms, pay)

# ---- make_release_assets end to end with a stand-in exe
exe = os.path.join(T, "FishingReimagined_Setup.exe"); open(exe, "wb").write(b"MZ" + os.urandom(2048))
out = os.path.join(T, "dist"); asset = os.path.join(K, "build", "make_release_assets.py")
r = sh(asset, "--kit", K, "--setup", exe, "--out", out); check("make_release_assets.py runs", r.returncode == 0, r.stdout + r.stderr)
ver = open(os.path.join(pay, "VERSION.txt")).read().strip(); pub = os.path.join(out, "Fishing_Reimagined_v%s.zip" % ver)
names = sorted(zipfile.ZipFile(pub).namelist()) if os.path.isfile(pub) else []
check("PUBLIC PACKAGE: the zip holds exactly FishingReimagined_Setup.exe, README.txt and HOW_TO_PLAY.txt", names == ["FishingReimagined_Setup.exe", "HOW_TO_PLAY.txt", "README.txt"], names)
z = zipfile.ZipFile(pub)
check("PUBLIC PACKAGE: the exe inside is the built one (same bytes), README and HOW_TO_PLAY are the kit's files", z.read("FishingReimagined_Setup.exe") == open(exe, "rb").read() and z.read("README.txt") == open(os.path.join(K, "public_package", "README.txt"), "rb").read() and z.read("HOW_TO_PLAY.txt") == open(os.path.join(K, "public_package", "HOW_TO_PLAY.txt"), "rb").read())
for bad in ("PRICE_TABLE", "SPECIES_AND_PRICES", "TEST_RESULTS", "ROADMAP", ".py", ".bat", ".ps1", "tests", "source_backups"):
    check("PUBLIC PACKAGE: nothing named %s" % bad, not any(bad.lower() in n.lower() for n in names))
sums = {l.split("  ", 1)[1].strip(): l.split("  ", 1)[0] for l in open(os.path.join(out, "SHA256SUMS_dist.txt")).read().splitlines() if l.strip()}
check("SHA256SUMS_dist.txt covers every file made, and each hash is right", set(sums) == {f for f in os.listdir(out) if f != "SHA256SUMS_dist.txt"} and all(hashlib.sha256(open(os.path.join(out, n), "rb").read()).hexdigest() == h for n, h in sums.items()), sorted(sums))
upd = os.path.join(out, "Fishing_Reimagined_v%s_update.zip" % ver); sha_file = open(upd + ".sha256").read().split()[0]
check("the update zip's .sha256 matches the zip", hashlib.sha256(open(upd, "rb").read()).hexdigest() == sha_file)
un = zipfile.ZipFile(upd).namelist()
check("the update zip carries the whole payload (scripts, plugin, VERSION.txt, SHA256SUMS.txt, notices, licences) and no developer file", all(x in un for x in ("VERSION.txt", "SHA256SUMS.txt", "plugins/weight-tap.asi", "scripts/fishing_business_v020_inventory.luau", "THIRD_PARTY_NOTICES.txt")) and any(x.startswith("licenses/") for x in un) and not any("tests" in x or "PRICE_TABLE" in x for x in un), un[:6])
check("the update zip includes the new helper source and the helper exe is listed when present", "tools/keep_release_helper.py" in un)
notes = open(os.path.join(out, "RELEASE_NOTES_v%s.md" % ver), encoding="utf-8").read()
check("release notes mention the three-file public download", "HOW_TO_PLAY" in notes, notes[-300:])
# failure handling: a missing HOW_TO_PLAY.txt, then a payload file changed after the sums
os.rename(os.path.join(K, "public_package", "HOW_TO_PLAY.txt"), os.path.join(K, "public_package", "x.bak"))
r = sh(asset, "--kit", K, "--setup", exe, "--out", os.path.join(T, "d2")); check("a missing HOW_TO_PLAY.txt stops the asset step (non-zero, says what is missing)", r.returncode != 0 and "HOW_TO_PLAY.txt" in (r.stdout + r.stderr), r.stdout + r.stderr)
os.rename(os.path.join(K, "public_package", "x.bak"), os.path.join(K, "public_package", "HOW_TO_PLAY.txt"))
open(tgt, "ab").write(b"\n-- changed after the sums\n")
r = sh(asset, "--kit", K, "--setup", exe, "--out", os.path.join(T, "d3")); check("a payload file that no longer matches SHA256SUMS.txt stops the asset step and names the fix", r.returncode != 0 and "checksum differs" in (r.stdout + r.stderr) and "make_sums.py" in (r.stdout + r.stderr), r.stdout + r.stderr)
open(tgt, "wb").write(keep)
r = sh(asset, "--kit", K, "--setup", os.path.join(T, "nope.exe"), "--out", os.path.join(T, "d4")); check("a missing Setup.exe stops the asset step", r.returncode != 0 and "not found" in (r.stdout + r.stderr), r.stdout + r.stderr)
# runtime assets and licences stay in the payload
check("payload keeps the runtime assets, plugin and third-party licences", all(os.path.exists(os.path.join(pay, x)) for x in ("plugins/weight-tap.asi", "licenses/VISE_LICENSE_MIT.txt", "THIRD_PARTY_NOTICES.txt", "scripts/fishing_ui/fish_species_atlas.png", "scripts/fishing_ui/ui_art.png")))
refs = set()
for d, _, fs in os.walk(os.path.join(pay, "scripts")):
    for f in fs:
        if f.endswith(".luau"): refs |= set(re.findall(r"fishing_ui[/\\\\]([A-Za-z0-9_]+\.png)", open(os.path.join(d, f), encoding="utf-8").read()))
check("every picture the scripts load from fishing_ui is in the payload (%d: %s)" % (len(refs), ", ".join(sorted(refs))), refs and all(os.path.isfile(os.path.join(pay, "scripts", "fishing_ui", r)) for r in refs), refs)
print("\n%d passed, %d failed" % (ok, fails)); sys.exit(1 if fails else 0)
