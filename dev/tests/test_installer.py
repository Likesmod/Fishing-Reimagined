import hashlib, json, os, shutil, subprocess, sys, tempfile
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PKG_SRC = ROOT                                   # release + extras overlaid
ok = fails = 0
def check(name, cond, info=""):
    global ok, fails
    if cond: ok += 1; print("ok   " + name)
    else: fails += 1; print("FAIL: " + name, info)
def run(pkg, *args):
    r = subprocess.run([sys.executable, "-I", os.path.join(pkg, "install.py")] + list(args), capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr
def make_pkg(base, with_asi=True):
    pkg = os.path.join(base, "pkg"); os.makedirs(pkg)
    shutil.copytree(os.path.join(PKG_SRC, "scripts"), os.path.join(pkg, "scripts"))
    os.makedirs(os.path.join(pkg, "tools")); shutil.copy(os.path.join(PKG_SRC, "tools", "keep_release_helper.py"), os.path.join(pkg, "tools"))
    shutil.copy(os.path.join(PKG_SRC, "install.py"), pkg)
    if with_asi:
        os.makedirs(os.path.join(pkg, "plugins")); open(os.path.join(pkg, "plugins", "weight-tap.asi"), "wb").write(b"TEST-ONLY-ASI" * 100)
    subprocess.run([sys.executable, "-I", os.path.join(PKG_SRC, "tools", "make_sums.py"), pkg], capture_output=True)
    return pkg
PROFILE = '{\n  "build": "1.0.2.1",\n  "hooks": {\n    "text_labels": true\n  }\n}\n'
def make_root(base, profile=PROFILE, crlf=False):
    r = os.path.join(base, "GTA VODKA"); os.makedirs(os.path.join(r, "profiles")); os.makedirs(os.path.join(r, "plugins")); os.makedirs(os.path.join(r, "scripts"))
    p = profile.replace("\n", "\r\n") if crlf else profile
    open(os.path.join(r, "profiles", "1.0.2.1.json"), "wb").write(p.encode()); open(os.path.join(r, "vodka.exe"), "wb").write(b"MZ")
    open(os.path.join(r, "plugins", "vise-luau.asi"), "wb").write(b"VISE-LUAU-STUB"); open(os.path.join(r, "vise.ini"), "w").write("enable_overlay = true\n")
    return r
def snap(r):
    out = {}
    for d, _, fs in os.walk(r):
        for f in fs:
            p = os.path.join(d, f)
            if "FishingReimagined_install" in p: continue
            out[os.path.relpath(p, r)] = hashlib.sha256(open(p, "rb").read()).hexdigest()
    return out

t = tempfile.mkdtemp()
pkg = make_pkg(os.path.join(t, "a")) if os.makedirs(os.path.join(t, "a")) is None else None
r = make_root(os.path.join(t, "a")); before = snap(r)
rc, out = run(pkg, "install", "--root", r, "--yes")
check("install: succeeds on a clean VODKA folder", rc == 0 and "DONE" in out, out)
for rel in ("scripts/fishing_business_v020_inventory.luau", "scripts/lib/fish_keep_scene.luau", "plugins/weight-tap.asi", "Fishing Reimagined - Start KEEP helper.bat", "FishingReimagined_install/manifest.json", "FishingReimagined_install/keep_release_helper.py"):
    check("install: %s is there" % rel, os.path.isfile(os.path.join(r, rel)))
prof = open(os.path.join(r, "profiles", "1.0.2.1.json"), encoding="utf-8").read(); j = json.loads(prof)
check("install: the profile has exactly the two weight hooks and kept its own entries", [e["name"] for e in j["hooks"]["native_watch"]] == ["STATS::_STAT_FISH_WEIGHED", "STATS::_STAT_FISH_CAUGHT"] and j["hooks"]["text_labels"] is True and j["build"] == "1.0.2.1", prof)
bat = open(os.path.join(r, "Fishing Reimagined - Start KEEP helper.bat")).read()
check("install: the helper launcher points at this VODKA folder and exe and starts the script windowless (pyw / pythonw, start)", r in bat and os.path.join(r, "vodka.exe") in bat and "keep_release_helper.py" in bat and "pythonw" in bat and "start" in bat and "pause" not in bat.split(":ok")[1], bat)
rc, out = run(pkg, "install", "--root", r, "--yes"); prof2 = open(os.path.join(r, "profiles", "1.0.2.1.json"), encoding="utf-8").read()
check("install again: idempotent (profile unchanged, still OK)", rc == 0 and prof2 == prof and "already has the two weight hooks" in out, out)
rc, out = run(pkg, "status", "--root", r)
check("status: reports installed, files present, hooks present", rc == 0 and "yes (v1.0.0)" in out and "MISSING" not in out, out)
rc, out = run(pkg, "uninstall", "--root", r, "--yes"); after = snap(r)
check("uninstall: succeeds and leaves the folder exactly as it was before install (every file, byte for byte)", rc == 0 and after == before, (set(after) ^ set(before), out))
check("uninstall: the profile is back to the original text", open(os.path.join(r, "profiles", "1.0.2.1.json"), encoding="utf-8").read() == PROFILE)
# CRLF profile
r2 = make_root(os.path.join(t, "b"), crlf=True); b2 = snap(r2); pkg2 = make_pkg(os.path.join(t, "b"))
rc, out = run(pkg2, "install", "--root", r2, "--yes"); rc2, out2 = run(pkg2, "uninstall", "--root", r2, "--yes")
check("CRLF profile: install and uninstall round-trip byte for byte", rc == 0 and rc2 == 0 and snap(r2) == b2, (out, out2))
# previous scripts and a previous plugin are backed up and put back
r3 = make_root(os.path.join(t, "c")); os.makedirs(os.path.join(r3, "scripts", "lib"), exist_ok=True)
open(os.path.join(r3, "scripts", "fishing_business_v020_inventory.luau"), "w").write("-- old version\n"); open(os.path.join(r3, "scripts", "lib", "other_mod.luau"), "w").write("-- not ours\n")
open(os.path.join(r3, "plugins", "weight-tap.asi"), "wb").write(b"MY-WORKING-ASI")
b3 = snap(r3); pkg3 = make_pkg(os.path.join(t, "c"))
rc, out = run(pkg3, "install", "--root", r3, "--yes")
check("existing install: replaced, and other mods' files untouched", rc == 0 and open(os.path.join(r3, "scripts", "lib", "other_mod.luau")).read() == "-- not ours\n" and b"TEST-ONLY" in open(os.path.join(r3, "plugins", "weight-tap.asi"), "rb").read(), out)
rc, out = run(pkg3, "uninstall", "--root", r3, "--yes")
check("existing install: uninstall puts back the old script and the user's own weight-tap.asi, byte for byte", rc == 0 and snap(r3) == b3, (set(snap(r3)) ^ set(b3), out))
# refusals
r4 = make_root(os.path.join(t, "d"), profile=PROFILE.replace('"text_labels": true', '"native_watch": [{"name": "X::Y", "rva": "0x1"}]')); b4 = snap(r4); pkg4 = make_pkg(os.path.join(t, "d"))
rc, out = run(pkg4, "install", "--root", r4, "--yes")
check("refuses a profile that has a different native_watch entry, and changes nothing", rc != 0 and "different" in out and snap(r4) == b4, out)
GOOD_NW = '"native_watch": [{"name": "STATS::_STAT_FISH_WEIGHED", "rva": "0x04463790", "prologue": "56 57 48 83 EC 28 83 79 10 00 48 89 CE 78 2F 48", "move_len": 6}, {"name": "STATS::_STAT_FISH_CAUGHT", "rva": "0x04463730", "prologue": "56 57 48 83 EC 38 83 79 10 00 48 89 CE 78 3A 48", "move_len": 6}]'
pre = PROFILE.replace('"text_labels": true', GOOD_NW)
r5 = make_root(os.path.join(t, "e"), profile=pre); b5 = snap(r5); pkg5 = make_pkg(os.path.join(t, "e"))
rc, out = run(pkg5, "install", "--root", r5, "--yes"); rc2, out2 = run(pkg5, "uninstall", "--root", r5, "--yes")
check("a profile that already has the two hooks (your own setup) is left alone on install AND on uninstall", rc == 0 and rc2 == 0 and snap(r5) == b5, (out, out2))
r6 = make_root(os.path.join(t, "f")); b6 = snap(r6); pkg6 = make_pkg(os.path.join(t, "f"))
open(os.path.join(pkg6, "scripts", "fishing_business_v020_inventory.luau"), "a").write("-- tampered\n")
rc, out = run(pkg6, "install", "--root", r6, "--yes")
check("refuses a package file that does not match SHA256SUMS.txt, before copying anything", rc != 0 and "checksum" in out and snap(r6) == b6, out)
r7 = make_root(os.path.join(t, "g")); b7 = snap(r7); pkg7 = make_pkg(os.path.join(t, "g"), with_asi=False)
rc, out = run(pkg7, "install", "--root", r7, "--yes")
check("refuses to install when weight-tap.asi is missing from the package", rc != 0 and "weight-tap.asi" in out and snap(r7) == b7, out)
# optional standalone helper exe (a stand-in file here): used by the launcher, verified, and removed again
r8 = make_root(os.path.join(t, "h")); b8 = snap(r8); pkg8 = make_pkg(os.path.join(t, "h"))
open(os.path.join(pkg8, "tools", "keep_release_helper.exe"), "wb").write(b"MZ-TEST-EXE"); subprocess.run([sys.executable, "-I", os.path.join(PKG_SRC, "tools", "make_sums.py"), pkg8], capture_output=True)
rc, out = run(pkg8, "install", "--root", r8, "--yes"); bat8 = open(os.path.join(r8, "Fishing Reimagined - Start KEEP helper.bat")).read()
check("exe helper: the launcher runs the exe (no Python needed) with the same arguments", rc == 0 and "keep_release_helper.exe" in bat8 and "python" not in bat8.lower() and "--vodka" in bat8 and "--exe" in bat8 and "/min" in bat8 and "older console build" in out, (out, bat8))
rc, out = run(pkg8, "uninstall", "--root", r8, "--yes")
check("exe helper: uninstall removes it and restores the folder byte for byte", rc == 0 and snap(r8) == b8 and not os.path.exists(os.path.join(r8, "FishingReimagined_install", "keep_release_helper.exe")), out)
open(os.path.join(pkg8, "tools", "keep_release_helper.exe"), "ab").write(b"x")
rc, out = run(pkg8, "install", "--root", make_root(os.path.join(t, "i")), "--yes")
check("exe helper: a modified exe fails the checksum and nothing is installed", rc != 0 and "checksum" in out, out)
# the windowless v2 helper exe (a stand-in file here): preferred over the v1 console exe, windowless launcher, verified, removed again
r8b = make_root(os.path.join(t, "h2")); b8b = snap(r8b); pkg8b = make_pkg(os.path.join(t, "h2"))
open(os.path.join(pkg8b, "tools", "keep_release_helper.exe"), "wb").write(b"MZ-V1"); open(os.path.join(pkg8b, "tools", "FishingReimagined_KeepHelper.exe"), "wb").write(b"MZ-V2")
subprocess.run([sys.executable, "-I", os.path.join(PKG_SRC, "tools", "make_sums.py"), pkg8b], capture_output=True)
rc, out = run(pkg8b, "install", "--root", r8b, "--yes"); bat8b = open(os.path.join(r8b, "Fishing Reimagined - Start KEEP helper.bat")).read()
check("helper v2: the launcher starts FishingReimagined_KeepHelper.exe with start (no console window, no pause, no Python) and says where the log is", rc == 0 and "FishingReimagined_KeepHelper.exe" in bat8b and bat8b.count("start \"\"") == 1 and "pause" not in bat8b and "python" not in bat8b.lower() and "keep_helper.log" in bat8b and "runs without Python, without a window" in out, (out, bat8b))
check("helper v2: only the v2 exe is copied (not the v1 exe)", os.path.isfile(os.path.join(r8b, "FishingReimagined_install", "FishingReimagined_KeepHelper.exe")) and not os.path.exists(os.path.join(r8b, "FishingReimagined_install", "keep_release_helper.exe")))
check("helper v2: no administrator / startup mechanism in the launcher", not any(w in bat8b.lower() for w in ("runas", "schtasks", "startup", "reg add", "hkcu", "hklm")), bat8b)
play = open(os.path.join(r8b, "Fishing Reimagined - Play.bat")).read()
check("play launcher: starts the helper (windowless) and then the game program from the VODKA folder; no admin / startup / pause", rc == 0 and play.index("FishingReimagined_KeepHelper.exe") < play.index("vodka.exe\"\n") and "/d \"%s\"" % r8b in play and "pause" not in play and not any(w in play.lower() for w in ("runas", "schtasks", "reg add", "hkcu", "hklm")), play)
rc, out = run(pkg8b, "uninstall", "--root", r8b, "--yes")
check("helper v2: uninstall removes it and restores the folder byte for byte", rc == 0 and snap(r8b) == b8b, out)
open(os.path.join(pkg8b, "tools", "FishingReimagined_KeepHelper.exe"), "ab").write(b"x")
rc, out = run(pkg8b, "install", "--root", make_root(os.path.join(t, "h3")), "--yes")
check("helper v2: a modified or unlisted v2 exe fails the checksum and nothing is installed", rc != 0 and "checksum" in out, out)
# disclosure and consent
rD = make_root(os.path.join(t, "disc")); pkgD = make_pkg(os.path.join(t, "disc"))
rc, out = run(pkgD, "install", "--root", rD, "--yes")
check("disclosure: the install output explains why the helper exists, what it does and does not do, when it runs, and where it logs", all(x in out for x in ("ABOUT THE KEEP HELPER", "Why:", "What it does:", "What it does not do:", "no Windows startup entry", "no administrator rights", "no network", "closes by itself when the game closes", "keep_helper.log", "Without it:")), out)
rE = make_root(os.path.join(t, "nohelp")); bE = snap(rE); pkgE = make_pkg(os.path.join(t, "nohelp"))
rc, out = run(pkgE, "install", "--root", rE, "--yes", "--no-helper")
check("consent: --no-helper installs the mod but no helper, no launcher, and says what is lost", rc == 0 and not os.path.exists(os.path.join(rE, "Fishing Reimagined - Start KEEP helper.bat")) and not os.path.exists(os.path.join(rE, "FishingReimagined_install", "keep_release_helper.py")) and "will NOT be installed" in out and "release animation will not play" in out and json.load(open(os.path.join(rE, "FishingReimagined_install", "manifest.json")))["helper"] is False, out)
rc, out = run(pkgE, "uninstall", "--root", rE, "--yes")
check("consent: uninstalling a no-helper install restores the folder byte for byte", rc == 0 and snap(rE) == bE, out)
rF = make_root(os.path.join(t, "nohelp2")); pkgF = make_pkg(os.path.join(t, "nohelp2"))
res = subprocess.run([sys.executable, "-I", os.path.join(pkgF, "install.py"), "install", "--root", rF], input="h\n", capture_output=True, text=True)
check("consent: answering H at the prompt installs without the helper (the prompt offers it)", res.returncode == 0 and "or H and Enter to install WITHOUT the KEEP helper" in res.stdout and not os.path.exists(os.path.join(rF, "Fishing Reimagined - Start KEEP helper.bat")), res.stdout)
rG = make_root(os.path.join(t, "nohelp3")); pkgG = make_pkg(os.path.join(t, "nohelp3")); bG = snap(rG)
res = subprocess.run([sys.executable, "-I", os.path.join(pkgG, "install.py"), "install", "--root", rG], input="n\n", capture_output=True, text=True)
check("consent: any other answer cancels with nothing changed", res.returncode != 0 and snap(rG) == bG, res.stdout)
rc, out = run(pkg, "install", "--root", os.path.join(t, "nonexistent"), "--yes")
check("refuses a folder that is not a VODKA folder", rc != 0 and "not your VODKA folder" in out, out)
rc, out = run(pkg, "uninstall", "--root", r, "--yes")
check("uninstall with no install record says so and changes nothing", rc != 0 and "nothing to uninstall" in out, out)
shutil.rmtree(t, ignore_errors=True)

# ---------------------------------------------------------------- regression: ownership of files that already existed identical
def first_script(pkg):
    return os.path.join("scripts", "fishing_business_v020_inventory.luau")
r9 = make_root(os.path.join(t, "i")); pkg9 = make_pkg(os.path.join(t, "i"))
shutil.copy(os.path.join(pkg9, "plugins", "weight-tap.asi"), os.path.join(r9, "plugins", "weight-tap.asi"))             # the user's own working .asi, identical to ours
shutil.copy(os.path.join(pkg9, first_script(pkg9)), os.path.join(r9, first_script(pkg9)))                             # an identical script already there
os.makedirs(os.path.join(r9, "scripts", "lib"), exist_ok=True); shutil.copy(os.path.join(pkg9, "scripts", "lib", "fish_keep_scene.luau"), os.path.join(r9, "scripts", "lib", "fish_keep_scene.luau"))
b9 = snap(r9)
rc, out = run(pkg9, "install", "--root", r9, "--yes")
check("ownership: install over identical pre-existing files succeeds", rc == 0, out)
man9 = json.load(open(os.path.join(r9, "FishingReimagined_install", "manifest.json")))
check("ownership: identical pre-existing files are recorded as kept, not as installed", "plugins\\weight-tap.asi" in man9["kept"] or "plugins/weight-tap.asi" in man9["kept"] or os.path.join("plugins", "weight-tap.asi") in man9["kept"], man9["kept"])
check("ownership: kept files are not in the installed list", not any(k in man9["files"] or k in man9["replaced"] for k in man9["kept"]), man9)
rc, out = run(pkg9, "install", "--root", r9, "--yes")
man9b = json.load(open(os.path.join(r9, "FishingReimagined_install", "manifest.json")))
check("ownership: installing again keeps the same files marked as kept", rc == 0 and sorted(man9b["kept"]) == sorted(man9["kept"]), (man9b["kept"], man9["kept"]))
rc, out = run(pkg9, "uninstall", "--root", r9, "--yes")
check("ownership: uninstall does NOT delete the identical pre-existing .asi and scripts; folder byte-identical to before", rc == 0 and snap(r9) == b9, (set(snap(r9)) ^ set(b9), out))
check("ownership: the user's own weight-tap.asi is still there", os.path.isfile(os.path.join(r9, "plugins", "weight-tap.asi")))

# identical + different + new files together
r10 = make_root(os.path.join(t, "j")); pkg10 = make_pkg(os.path.join(t, "j"))
shutil.copy(os.path.join(pkg10, "plugins", "weight-tap.asi"), os.path.join(r10, "plugins", "weight-tap.asi"))
open(os.path.join(r10, first_script(pkg10)), "w").write("-- an older version of the script\n")
b10 = snap(r10)
run(pkg10, "install", "--root", r10, "--yes"); rc, out = run(pkg10, "uninstall", "--root", r10, "--yes")
check("ownership: mix of identical (kept), different (restored) and new (removed) files restores the folder exactly", rc == 0 and snap(r10) == b10, (set(snap(r10)) ^ set(b10), out))

# a kept file that later differs is backed up and restored, not lost
r11 = make_root(os.path.join(t, "k")); pkg11 = make_pkg(os.path.join(t, "k"))
shutil.copy(os.path.join(pkg11, "plugins", "weight-tap.asi"), os.path.join(r11, "plugins", "weight-tap.asi"))
run(pkg11, "install", "--root", r11, "--yes")
open(os.path.join(r11, "plugins", "weight-tap.asi"), "wb").write(b"USER-REPLACED-ASI-LATER")
b11 = snap(r11)
rc, out = run(pkg11, "install", "--root", r11, "--yes"); rc2, out2 = run(pkg11, "uninstall", "--root", r11, "--yes")
check("ownership: a kept file the user changed before a re-install is backed up and comes back on uninstall (everything else of ours is removed)", rc == 0 and rc2 == 0 and open(os.path.join(r11, "plugins", "weight-tap.asi"), "rb").read() == b"USER-REPLACED-ASI-LATER" and sorted(snap(r11)) == sorted(["plugins/vise-luau.asi", "plugins/weight-tap.asi", "profiles/1.0.2.1.json", "vise.ini", "vodka.exe"]), (sorted(snap(r11)), out, out2))

# a file we installed and the user then edited is left alone on uninstall
r12 = make_root(os.path.join(t, "l")); pkg12 = make_pkg(os.path.join(t, "l"))
run(pkg12, "install", "--root", r12, "--yes")
edited = os.path.join(r12, "scripts", "lib", "fish_keep_scene.luau"); open(edited, "a").write("-- my own tweak\n")
rc, out = run(pkg12, "uninstall", "--root", r12, "--yes")
check("ownership: a file edited by the user after install is left in place on uninstall (and reported)", rc == 0 and os.path.isfile(edited) and "my own tweak" in open(edited).read() and "Left in place" in out, out)
check("ownership: the unedited installed files are still removed", not os.path.exists(os.path.join(r12, "scripts", "fishing_business_v020_inventory.luau")) and not os.path.exists(os.path.join(r12, "plugins", "weight-tap.asi")), out)

# ---------------------------------------------------------------- regression: existing hook entries are verified value by value
def hook_case(tag, nw_text, expect_ok):
    prof = PROFILE.replace('"text_labels": true', nw_text); rr = make_root(os.path.join(t, "h" + tag), profile=prof); bb = snap(rr); pk = make_pkg(os.path.join(t, "h" + tag))
    rc, out = run(pk, "install", "--root", rr, "--yes")
    if expect_ok: check("hooks: %s is accepted and the profile is left as it is" % tag, rc == 0 and snap(rr) != bb and open(os.path.join(rr, "profiles", "1.0.2.1.json")).read() == prof, out)
    else: check("hooks: %s is refused, nothing changed" % tag, rc != 0 and "NOT DONE" in out and snap(rr) == bb, out)
    return out
W = '{"name": "STATS::_STAT_FISH_WEIGHED", "rva": "0x04463790", "prologue": "56 57 48 83 EC 28 83 79 10 00 48 89 CE 78 2F 48", "move_len": 6}'
C = '{"name": "STATS::_STAT_FISH_CAUGHT", "rva": "0x04463730", "prologue": "56 57 48 83 EC 38 83 79 10 00 48 89 CE 78 3A 48", "move_len": 6}'
hook_case("correct pair", '"native_watch": [%s, %s]' % (W, C), True)
hook_case("correct pair with lower-case hex and extra spaces", ('"native_watch": [%s, %s]' % (W, C)).replace("0x04463790", "0X04463790".lower()).replace("56 57 48 83", "56  57 48 83").replace("EC 28", "ec 28"), True)
o = hook_case("wrong rva", '"native_watch": [%s, %s]' % (W.replace("0x04463790", "0x04463791"), C), False); check("hooks: the refusal names the wrong rva", "rva" in o and "0x04463791" in o, o)
o = hook_case("wrong prologue byte", '"native_watch": [%s, %s]' % (W, C.replace("78 3A 48", "78 3B 48")), False); check("hooks: the refusal names the wrong prologue", "prologue" in o, o)
o = hook_case("wrong move_len", '"native_watch": [%s, %s]' % (W, C.replace('"move_len": 6', '"move_len": 7')), False); check("hooks: the refusal names move_len", "move_len" in o, o)
hook_case("move_len as text", '"native_watch": [%s, %s]' % (W, C.replace('"move_len": 6', '"move_len": "6"')), False)
hook_case("only one of the two hooks", '"native_watch": [%s]' % W, False)
hook_case("same hook twice", '"native_watch": [%s, %s, %s]' % (W, W, C), False)
hook_case("extra field on a hook", '"native_watch": [%s, %s]' % (W.replace('"move_len": 6', '"move_len": 6, "extra": 1'), C), False)
hook_case("names only, no addresses (the old weak check)", '"native_watch": [{"name": "STATS::_STAT_FISH_WEIGHED"}, {"name": "STATS::_STAT_FISH_CAUGHT"}]', False)
hook_case("native_watch is not a list", '"native_watch": 5', False)
hook_case("correct pair plus the user's own third entry", '"native_watch": [%s, %s, {"name": "X::Y", "rva": "0x10", "prologue": "90", "move_len": 5}]' % (W, C), True)
# what we write ourselves must pass our own check
sys.path.insert(0, os.path.join(PKG_SRC)); import importlib.util
spec = importlib.util.spec_from_file_location("fbinstall", os.path.join(PKG_SRC, "install.py")); fb = importlib.util.module_from_spec(spec); spec.loader.exec_module(fb)
check("hooks: the block the installer writes passes its own verification", fb.hook_check(fb.patch_text(PROFILE))[0] == "ours")
rc, out = run(make_pkg(os.path.join(t, "stp")) if os.makedirs(os.path.join(t, "stp")) is None else None, "status", "--root", make_root(os.path.join(t, "st"), profile=PROFILE.replace('"text_labels": true', '"native_watch": [%s, %s]' % (W.replace("0x04463790", "0x1"), C))))
check("hooks: status reports a wrong-address profile as a different native_watch entry", "different native_watch entry" in out, out)

# ---------------------------------------------------------------- double-click menu (no command given)
r13 = make_root(os.path.join(t, "m")); pkg13 = make_pkg(os.path.join(t, "m"))
rr = subprocess.run([sys.executable, "-I", os.path.join(pkg13, "install.py"), "--root", r13], input="3\n\n", capture_output=True, text=True)
check("menu: started with no command, choosing 3 shows status", rr.returncode == 0 and "Installed by this installer: no" in rr.stdout, rr.stdout + rr.stderr)
rr = subprocess.run([sys.executable, "-I", os.path.join(pkg13, "install.py"), "--root", r13], input="9\n\n", capture_output=True, text=True)
check("menu: an invalid choice does nothing", rr.returncode != 0 and "nothing chosen" in rr.stdout and snap(r13) == snap(make_root(os.path.join(t, "m2"))) , rr.stdout)


# a frozen exe (PyInstaller) must look for the package files next to the exe, not in the temp unpack folder
_fz = os.path.join(t, "frozen"); os.makedirs(_fz); _fake = os.path.join(_fz, "FishingReimagined_Installer.exe"); open(_fake, "wb").write(b"MZ")
_old = (getattr(sys, "frozen", None), sys.executable)
sys.frozen = True; sys.executable = _fake
_spec = importlib.util.spec_from_file_location("fbinstall_frozen", os.path.join(PKG_SRC, "install.py")); _m = importlib.util.module_from_spec(_spec); _spec.loader.exec_module(_m)
sys.executable = _old[1]; del sys.frozen
check("frozen exe: package files are looked for next to the exe", os.path.normcase(_m.HERE) == os.path.normcase(_fz), _m.HERE)

# ---- compatibility checks (v1.0.0 release)
tc = os.path.join(t, "compat"); os.makedirs(tc)
pkgc = make_pkg(tc); rc_ = make_root(tc); os.remove(os.path.join(rc_, "plugins", "vise-luau.asi")); before = snap(rc_)
rc, out = run(pkgc, "install", "--root", rc_, "--yes")
check("compat: no VISE Luau plugin: refused with a clear reason, nothing changed", rc != 0 and "vise-luau.asi" in out and "NOT DONE" in out and snap(rc_) == before, out)
tc2 = os.path.join(t, "compat2"); os.makedirs(tc2)
pkgc2 = make_pkg(tc2); rc2_ = make_root(tc2); open(os.path.join(rc2_, "vise.ini"), "w").write("enable_overlay = false\n")
rc, out = run(pkgc2, "install", "--root", rc2_, "--yes")
check("compat: enable_overlay=false installs but warns clearly", rc == 0 and "enable_overlay=false" in out and "WARNING" in out, out)
tc3 = os.path.join(t, "compat3"); os.makedirs(tc3)
pkgc3 = make_pkg(tc3); rc3_ = make_root(tc3); os.remove(os.path.join(rc3_, "vise.ini"))
rc, out = run(pkgc3, "install", "--root", rc3_, "--yes")
check("compat: no vise.ini: installs, notes it could not check the overlay", rc == 0 and "vise.ini was not found" in out, out)
tc4 = os.path.join(t, "compat4"); os.makedirs(tc4)
pkgc4 = make_pkg(tc4); rc4_ = make_root(tc4)
rc, out = run(pkgc4, "install", "--root", rc4_, "--yes")
check("compat: a normal install reports the VISE Luau plugin and the build 1.0.2.1 profile", rc == 0 and "VISE Luau plugin found" in out and "Fishing Reimagined" in out and "FishingReimagined_install" in "".join(os.listdir(rc4_)), out)
check("branding: no player-facing 'Fishing Business' in the installer output or launcher", "Fishing Business" not in out and "Fishing Business" not in open(os.path.join(rc4_, "Fishing Reimagined - Start KEEP helper.bat")).read())

# ---- migration from the development name (FishingBusiness_install) and reinstalling without the helper
def make_old_style(root, pkg, first_script_text=None):
    """Turns an install made by this installer into what the development-name installer left behind."""
    new = os.path.join(root, "FishingReimagined_install"); old = os.path.join(root, "FishingBusiness_install")
    os.replace(new, old)
    mp = os.path.join(old, "manifest.json"); m = json.load(open(mp)); m["backup"] = m["backup"].replace("FishingReimagined_install", "FishingBusiness_install")
    json.dump(m, open(mp, "w"), indent=1)
    os.replace(os.path.join(root, "Fishing Reimagined - Start KEEP helper.bat"), os.path.join(root, "Fishing Business - Start KEEP helper.bat"))
    if os.path.exists(os.path.join(root, "Fishing Reimagined - Play.bat")): os.remove(os.path.join(root, "Fishing Reimagined - Play.bat"))
    return old
tm = os.path.join(t, "mig"); os.makedirs(tm)
pkgM = make_pkg(tm); rM = make_root(tm)
scr = os.path.join(rM, "scripts", "fishing_business_v020_inventory.luau"); open(scr, "w").write("-- the user's own older script\n")
os.makedirs(os.path.join(rM, "storage")); open(os.path.join(rM, "storage", "fishing_inventory_v1.dat"), "w").write("SAVED FISH 12\n")   # stand-in for VISE's saved data
beforeM = snap(rM)
run(pkgM, "install", "--root", rM, "--yes")
oldM = make_old_style(rM, pkgM)
orig_backups = sorted(d for d in os.listdir(oldM) if d.startswith("backup_")); orig_bytes = {d: open(os.path.join(oldM, d, "scripts", "fishing_business_v020_inventory.luau"), "rb").read() for d in orig_backups if os.path.isfile(os.path.join(oldM, d, "scripts", "fishing_business_v020_inventory.luau"))}
rc, out = run(pkgM, "status", "--root", rM)
check("migration: status mentions the development-name install and changes nothing", rc == 0 and "development name" in out and os.path.isdir(oldM), out)
rc, out = run(pkgM, "install", "--root", rM, "--yes")
newM = os.path.join(rM, "FishingReimagined_install")
check("migration: install moves FishingBusiness_install to FishingReimagined_install (no old folder left) and says so", rc == 0 and not os.path.exists(oldM) and os.path.isdir(newM) and "nothing lost" in out, out)
check("migration: every original backup is still there under the same name and byte for byte", all(os.path.isfile(os.path.join(newM, d, "scripts", "fishing_business_v020_inventory.luau")) and open(os.path.join(newM, d, "scripts", "fishing_business_v020_inventory.luau"), "rb").read() == b for d, b in orig_bytes.items()) and set(orig_backups) <= set(os.listdir(newM)) and orig_bytes, (orig_backups, os.listdir(newM)))
mM = json.load(open(os.path.join(newM, "manifest.json")))
check("migration: the manifest's backup path points into the new folder (no path into the old one anywhere in it)", "FishingBusiness_install" not in json.dumps(mM) and mM["backup"].startswith(newM) and os.path.isdir(mM["backup"]), mM["backup"])
check("migration: no duplicate launchers: the old launcher is gone, exactly the two new ones exist", not os.path.exists(os.path.join(rM, "Fishing Business - Start KEEP helper.bat")) and sorted(x for x in os.listdir(rM) if x.endswith(".bat")) == ["Fishing Reimagined - Play.bat", "Fishing Reimagined - Start KEEP helper.bat"], os.listdir(rM))
check("migration: saved fish (VISE storage) untouched", open(os.path.join(rM, "storage", "fishing_inventory_v1.dat")).read() == "SAVED FISH 12\n")
rc, out = run(pkgM, "uninstall", "--root", rM, "--yes")
check("migration: uninstall afterwards restores the user's original script and the whole folder byte for byte", rc == 0 and snap(rM) == beforeM, (set(snap(rM)) ^ set(beforeM), out))
# uninstall straight from a development-name install
tm2 = os.path.join(t, "mig2"); os.makedirs(tm2); pkgM2 = make_pkg(tm2); rM2 = make_root(tm2)
open(os.path.join(rM2, "scripts", "fishing_business_v020_inventory.luau"), "w").write("-- older\n"); b2 = snap(rM2)
run(pkgM2, "install", "--root", rM2, "--yes"); old2 = make_old_style(rM2, pkgM2)
rc, out = run(pkgM2, "uninstall", "--root", rM2, "--yes")
check("migration: uninstall works directly on a development-name install (original restored, old launcher and old folder gone)", rc == 0 and snap(rM2) == b2 and not os.path.exists(old2) and not os.path.exists(os.path.join(rM2, "Fishing Business - Start KEEP helper.bat")), (out, set(snap(rM2)) ^ set(b2)))
# both folders present: merge, nothing overwritten
tm3 = os.path.join(t, "mig3"); os.makedirs(tm3); pkgM3 = make_pkg(tm3); rM3 = make_root(tm3)
open(os.path.join(rM3, "scripts", "fishing_business_v020_inventory.luau"), "w").write("-- older3\n"); b3 = snap(rM3)
run(pkgM3, "install", "--root", rM3, "--yes"); old3 = make_old_style(rM3, pkgM3)
os.makedirs(os.path.join(rM3, "FishingReimagined_install", "backup_20200101_000000_000000")); open(os.path.join(rM3, "FishingReimagined_install", "backup_20200101_000000_000000", "note.txt"), "w").write("keep me")
os.makedirs(os.path.join(old3, "backup_20200101_000000_000000")); open(os.path.join(old3, "backup_20200101_000000_000000", "note.txt"), "w").write("old one")
rc, out = run(pkgM3, "install", "--root", rM3, "--yes")
n3 = os.path.join(rM3, "FishingReimagined_install"); notes3 = sorted(os.listdir(n3))
check("migration: when both folders exist their contents are merged and nothing is overwritten (same-named backups are kept side by side)", rc == 0 and not os.path.exists(old3) and open(os.path.join(n3, "backup_20200101_000000_000000", "note.txt")).read() == "keep me" and any(x.startswith("backup_20200101_000000_000000_migrated") for x in notes3), notes3)
rc, out = run(pkgM3, "uninstall", "--root", rM3, "--yes")
check("migration: ... and uninstall still restores the original", rc == 0 and snap(rM3) == b3, out)
# a file that merely has the old launcher's name but is not ours is left alone
tm4 = os.path.join(t, "mig4"); os.makedirs(tm4); pkgM4 = make_pkg(tm4); rM4 = make_root(tm4)
open(os.path.join(rM4, "Fishing Business - Start KEEP helper.bat"), "w").write("@echo off\r\necho my own file\r\n")
rc, out = run(pkgM4, "install", "--root", rM4, "--yes")
check("migration: an old-named .bat that is not ours is never removed", rc == 0 and open(os.path.join(rM4, "Fishing Business - Start KEEP helper.bat")).read().startswith("@echo off"), out)

# reinstalling without the helper removes the helper and both launchers; switching helper builds leaves no stale copy
tr = os.path.join(t, "reinst"); os.makedirs(tr); pkgR = make_pkg(tr); rR = make_root(tr); bR = snap(rR)
open(os.path.join(pkgR, "tools", "keep_release_helper.exe"), "wb").write(b"MZ-V1"); subprocess.run([sys.executable, "-I", os.path.join(PKG_SRC, "tools", "make_sums.py"), pkgR], capture_output=True)
run(pkgR, "install", "--root", rR, "--yes"); sdR = os.path.join(rR, "FishingReimagined_install")
check("reinstall: (setup) the first install has the helper, both launchers and the v1 exe", os.path.isfile(os.path.join(rR, "Fishing Reimagined - Play.bat")) and os.path.isfile(os.path.join(sdR, "keep_release_helper.exe")) and os.path.isfile(os.path.join(sdR, "keep_release_helper.py")))
rc, out = run(pkgR, "install", "--root", rR, "--yes", "--no-helper")
check("reinstall --no-helper: both launchers, the helper script and the helper exe are removed, and it says so", rc == 0 and not any(x.endswith(".bat") for x in os.listdir(rR)) and not any(os.path.exists(os.path.join(sdR, h)) for h in ("keep_release_helper.py", "keep_release_helper.exe", "FishingReimagined_KeepHelper.exe")) and "Removed the earlier KEEP helper launcher" in out, (out, os.listdir(rR), os.listdir(sdR)))
check("reinstall --no-helper: the mod itself is still installed and the manifest says helper = false", os.path.isfile(os.path.join(rR, "scripts", "fishing_business_v020_inventory.luau")) and json.load(open(os.path.join(sdR, "manifest.json")))["helper"] is False)
rc, out = run(pkgR, "install", "--root", rR, "--yes")
check("reinstall with the helper again: helper and exactly two launchers are back", rc == 0 and sorted(x for x in os.listdir(rR) if x.endswith(".bat")) == ["Fishing Reimagined - Play.bat", "Fishing Reimagined - Start KEEP helper.bat"] and os.path.isfile(os.path.join(sdR, "keep_release_helper.exe")))
open(os.path.join(pkgR, "tools", "FishingReimagined_KeepHelper.exe"), "wb").write(b"MZ-V2"); subprocess.run([sys.executable, "-I", os.path.join(PKG_SRC, "tools", "make_sums.py"), pkgR], capture_output=True)
rc, out = run(pkgR, "install", "--root", rR, "--yes")
check("reinstall with a newer helper build: the v1 exe is not left behind", rc == 0 and os.path.isfile(os.path.join(sdR, "FishingReimagined_KeepHelper.exe")) and not os.path.exists(os.path.join(sdR, "keep_release_helper.exe")), os.listdir(sdR))
rc, out = run(pkgR, "uninstall", "--root", rR, "--yes")
check("reinstall: uninstall after all of that restores the folder byte for byte", rc == 0 and snap(rR) == bR, (set(snap(rR)) ^ set(bR), out))

print("\n%d passed, %d failed" % (ok, fails)); sys.exit(1 if fails else 0)
