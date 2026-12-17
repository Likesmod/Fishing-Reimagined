"""Installer side of the optional KEEP helper startup plugin (plugins\\fr-keep-launcher.asi + FishingReimagined_install\\keep_helper.enabled).
Offline: a stand-in .asi and a stand-in helper exe are used (the real ones are built on Windows)."""
import hashlib, json, os, shutil, subprocess, sys, tempfile
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ok = fails = 0
def check(name, cond, info=""):
    global ok, fails
    if cond: ok += 1; print("ok   " + name)
    else: fails += 1; print("FAIL: " + name, info)
def run(pkg, *args):
    r = subprocess.run([sys.executable, "-I", os.path.join(pkg, "install.py")] + list(args), capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr
def sha(p): return hashlib.sha256(open(p, "rb").read()).hexdigest()
ASI = b"MZ-STAND-IN-LAUNCHER-PLUGIN" * 400
HX = b"MZ-STAND-IN-HELPER-EXE" * 500
def make_pkg(base, plugin=True, helper="new"):
    os.makedirs(base); pkg = os.path.join(base, "pkg")
    shutil.copytree(os.path.join(ROOT, "scripts"), os.path.join(pkg, "scripts"))
    os.makedirs(os.path.join(pkg, "tools")); shutil.copy(os.path.join(ROOT, "tools", "keep_release_helper.py"), os.path.join(pkg, "tools"))
    shutil.copy(os.path.join(ROOT, "install.py"), pkg)
    os.makedirs(os.path.join(pkg, "plugins")); open(os.path.join(pkg, "plugins", "weight-tap.asi"), "wb").write(b"TEST-ONLY-ASI" * 100)
    if plugin: open(os.path.join(pkg, "plugins", "fr-keep-launcher.asi"), "wb").write(ASI)
    if helper == "new": open(os.path.join(pkg, "tools", "FishingReimagined_KeepHelper.exe"), "wb").write(HX)
    if helper == "v1": open(os.path.join(pkg, "tools", "keep_release_helper.exe"), "wb").write(HX)
    subprocess.run([sys.executable, "-I", os.path.join(ROOT, "tools", "make_sums.py"), pkg], capture_output=True)
    return pkg
PROFILE = '{\n  "build": "1.0.2.1",\n  "hooks": {\n    "text_labels": true\n  }\n}\n'
def make_root(base):
    r = os.path.join(base, "GTA VODKA"); os.makedirs(os.path.join(r, "profiles")); os.makedirs(os.path.join(r, "plugins")); os.makedirs(os.path.join(r, "scripts"))
    open(os.path.join(r, "profiles", "1.0.2.1.json"), "wb").write(PROFILE.encode()); open(os.path.join(r, "vodka.exe"), "wb").write(b"MZ")
    open(os.path.join(r, "plugins", "vise-luau.asi"), "wb").write(b"VISE-LUAU-STUB"); open(os.path.join(r, "vise.ini"), "w").write("enable_overlay = true\n")
    return r
def snap(r):
    out = {}
    for d, _, fs in os.walk(r):
        for f in fs:
            p = os.path.join(d, f)
            if "FishingReimagined_install" in p: continue
            out[os.path.relpath(p, r)] = sha(p)
    return out
def parse_consent(path):                       # same rules as launcher_core.hpp parse_consent
    kv = {}
    for line in open(path, "rb").read().decode("ascii").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line: continue
        k, v = line.split("=", 1); kv[k] = v
    return kv

t = tempfile.mkdtemp()
pkg = make_pkg(os.path.join(t, "a")); r = make_root(os.path.join(t, "a")); before = snap(r)
PL = os.path.join(r, "plugins", "fr-keep-launcher.asi"); ST = os.path.join(r, "FishingReimagined_install"); CF = os.path.join(ST, "keep_helper.enabled"); HXI = os.path.join(ST, "FishingReimagined_KeepHelper.exe")
rc, out = run(pkg, "install", "--root", r, "--yes")
check("install with the helper: succeeds", rc == 0 and "DONE" in out, out)
check("install with the helper: the startup plugin is installed byte for byte", os.path.isfile(PL) and open(PL, "rb").read() == ASI)
check("install with the helper: the consent file exists", os.path.isfile(CF))
kv = parse_consent(CF) if os.path.isfile(CF) else {}
check("consent file: sha256 is the SHA-256 of the INSTALLED helper exe", kv.get("sha256") == sha(HXI) and len(kv.get("sha256", "")) == 64)
check("consent file: carries the version and is plain ASCII with CRLF lines", kv.get("version") == "1.0.0" and b"\r\n" in open(CF, "rb").read() and open(CF, "rb").read().isascii())
check("consent file: holds no path (the plugin builds the helper path itself)", "\\" not in open(CF).read().replace("\r\n", "") and ":" not in open(CF).read().split("version")[0].replace("# Written by the Fishing Reimagined installer because you chose the KEEP helper. Delete this file to stop the plugin from starting it.", ""))
check("install output tells the player to launch normally and that nothing needs starting by hand", "normal VODKA launcher" in out and "Nothing needs starting by hand" in out, out)
check("install output discloses the plugin before asking (disclosure text)", "fr-keep-launcher.asi" in out and "fixed file" in out and "checksum" in out)
man = json.load(open(os.path.join(ST, "manifest.json")))
check("manifest: records the plugin as ours (files + hash) and launcher true", "plugins\\fr-keep-launcher.asi" in man["files"] or "plugins/fr-keep-launcher.asi" in [x.replace("\\", "/") for x in man["files"]])
check("manifest: launcher flag", man.get("launcher") is True)
rc, out = run(pkg, "install", "--root", r, "--yes")
check("install again: idempotent, plugin and consent still right", rc == 0 and open(PL, "rb").read() == ASI and parse_consent(CF)["sha256"] == sha(HXI), out)
# helper changed after install -> a second install writes the new hash (the plugin refuses a mismatch by itself, tested in the C++ suite)
open(HXI, "ab").write(b"x"); old = parse_consent(CF)["sha256"]
rc, out = run(pkg, "install", "--root", r, "--yes")
check("repair: a damaged installed helper is replaced and the consent hash is correct again", rc == 0 and sha(HXI) == hashlib.sha256(HX).hexdigest() and parse_consent(CF)["sha256"] == sha(HXI))
# helper declined -> plugin and consent removed
rc, out = run(pkg, "install", "--root", r, "--yes", "--no-helper")
check("reinstall WITHOUT the helper: plugin removed", rc == 0 and not os.path.exists(PL), out)
check("reinstall WITHOUT the helper: consent file removed", not os.path.exists(CF))
check("reinstall WITHOUT the helper: helper exe removed and the manifest forgets the plugin", not os.path.exists(HXI) and "launcher" in json.load(open(os.path.join(ST, "manifest.json"))) and not json.load(open(os.path.join(ST, "manifest.json")))["launcher"] and not any("fr-keep-launcher" in x for x in json.load(open(os.path.join(ST, "manifest.json")))["files"]))
check("reinstall WITHOUT the helper: the rest of the mod is intact", os.path.isfile(os.path.join(r, "plugins", "weight-tap.asi")) and os.path.isfile(os.path.join(r, "scripts", "fishing_business_v020_inventory.luau")))
rc, out = run(pkg, "install", "--root", r, "--yes")
check("install with the helper again: plugin and consent are back", rc == 0 and os.path.isfile(PL) and os.path.isfile(CF))
rc, out = run(pkg, "uninstall", "--root", r, "--yes"); after = snap(r)
check("uninstall: removes the plugin and the consent file and restores every file byte for byte", rc == 0 and not os.path.exists(PL) and not os.path.exists(CF) and after == before, (set(after) ^ set(before), out))
# plugin edited by hand: uninstall leaves it but removes the consent, so it cannot start anything
pkg2 = make_pkg(os.path.join(t, "b")); r2 = make_root(os.path.join(t, "b"))
run(pkg2, "install", "--root", r2, "--yes"); PL2 = os.path.join(r2, "plugins", "fr-keep-launcher.asi"); CF2 = os.path.join(r2, "FishingReimagined_install", "keep_helper.enabled")
open(PL2, "ab").write(b"edited")
rc, out = run(pkg2, "uninstall", "--root", r2, "--yes")
check("uninstall: a plugin edited by hand is left in place (and said) and its consent file is still removed", rc == 0 and os.path.isfile(PL2) and not os.path.exists(CF2) and "fr-keep-launcher.asi" in out, out)
# a package without the plugin
pkg3 = make_pkg(os.path.join(t, "c"), plugin=False); r3 = make_root(os.path.join(t, "c"))
rc, out = run(pkg3, "install", "--root", r3, "--yes")
check("package without the plugin: installs fine, no plugin, no consent, says to use Play.bat", rc == 0 and not os.path.exists(os.path.join(r3, "plugins", "fr-keep-launcher.asi")) and not os.path.exists(os.path.join(r3, "FishingReimagined_install", "keep_helper.enabled")) and "Play.bat" in out and "no startup plugin" in out, out)
# the older console helper (v1): never gets the plugin
pkg4 = make_pkg(os.path.join(t, "d"), helper="v1"); r4 = make_root(os.path.join(t, "d"))
rc, out = run(pkg4, "install", "--root", r4, "--yes")
check("older console helper: no plugin and no consent (the plugin only starts the windowless build)", rc == 0 and not os.path.exists(os.path.join(r4, "plugins", "fr-keep-launcher.asi")) and not os.path.exists(os.path.join(r4, "FishingReimagined_install", "keep_helper.enabled")))
# a tampered plugin in the package is refused before anything is copied
pkg5 = make_pkg(os.path.join(t, "e")); r5 = make_root(os.path.join(t, "e")); b5 = snap(r5)
open(os.path.join(pkg5, "plugins", "fr-keep-launcher.asi"), "ab").write(b"tamper")
rc, out = run(pkg5, "install", "--root", r5, "--yes")
check("a plugin that does not match SHA256SUMS.txt stops the install before anything changes", rc != 0 and "checksum" in out.lower() and snap(r5) == b5 and not os.path.exists(os.path.join(r5, "FishingReimagined_install", "keep_helper.enabled")), out)
# helper declined from the start
pkg6 = make_pkg(os.path.join(t, "f")); r6 = make_root(os.path.join(t, "f")); b6 = snap(r6)
rc, out = run(pkg6, "install", "--root", r6, "--yes", "--no-helper")
check("install with --no-helper: no plugin, no consent, no helper", rc == 0 and not os.path.exists(os.path.join(r6, "plugins", "fr-keep-launcher.asi")) and not os.path.exists(os.path.join(r6, "FishingReimagined_install", "keep_helper.enabled")) and not os.path.exists(os.path.join(r6, "FishingReimagined_install", "FishingReimagined_KeepHelper.exe")))
rc, out = run(pkg6, "uninstall", "--root", r6, "--yes")
check("uninstall after a no-helper install restores the folder exactly", rc == 0 and snap(r6) == b6)
# an existing foreign file of the same name is backed up and restored
pkg7 = make_pkg(os.path.join(t, "g")); r7 = make_root(os.path.join(t, "g")); open(os.path.join(r7, "plugins", "fr-keep-launcher.asi"), "wb").write(b"SOMEONE-ELSES"); b7 = snap(r7)
rc, out = run(pkg7, "install", "--root", r7, "--yes")
check("a different file already named fr-keep-launcher.asi is replaced only after a backup", rc == 0 and open(os.path.join(r7, "plugins", "fr-keep-launcher.asi"), "rb").read() == ASI and any(f.endswith("fr-keep-launcher.asi") and sha(os.path.join(d, f)) == hashlib.sha256(b"SOMEONE-ELSES").hexdigest() for d, _, fs in os.walk(os.path.join(r7, "FishingReimagined_install")) for f in fs), out)
rc, out = run(pkg7, "uninstall", "--root", r7, "--yes")
check("... and uninstall puts that file back", rc == 0 and open(os.path.join(r7, "plugins", "fr-keep-launcher.asi"), "rb").read() == b"SOMEONE-ELSES")
shutil.rmtree(t, ignore_errors=True)
print("\n%d passed, %d failed" % (ok, fails)); sys.exit(1 if fails else 0)
