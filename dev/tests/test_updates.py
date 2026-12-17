# Offline test (NOT GitHub, NOT Windows): fr_update.py against a local HTTP server that imitates the GitHub Releases API, plus the installer's update behaviour
# (verified package, preserved settings and backups, saved fish untouched). Run: python3 -I tests/test_updates.py   (from the package root or tests/)
import os, sys, json, hashlib, http.server, threading, zipfile, shutil, tempfile, io, socket, importlib
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT); sys.path.insert(0, HERE)
import fr_update as U
import install as B
ok = fails = 0
def check(name, cond, extra=""):
    global ok, fails
    if cond: ok += 1
    else: fails += 1; print("FAIL:", name, extra)
from mock_github import sha

import mock_github as MG
from mock_github import make_pkg_zip, S, srv, ENV, setup
# ---------- versions, repo configuration
check("version compare: 1.0.1 > 1.0.0, v-prefix, 1.10 > 1.9, pre-release < release", U.newer("1.0.1", "1.0.0") and U.newer("v1.10.0", "1.9.9") and not U.newer("1.0.0", "1.0.0") and U.newer("1.0.0", "1.0.0-beta") and not U.newer("1.0.0-beta", "1.0.0") and not U.newer("junk", "1.0.0"))
check("repo parsing: owner/name and github URLs, nothing else", U.parse_repo("Likesmod/Fishing-Reimagined") == "Likesmod/Fishing-Reimagined" and U.parse_repo("https://github.com/Likesmod/Fishing-Reimagined/") == "Likesmod/Fishing-Reimagined" and U.parse_repo("https://evil.com/a/b") is None and U.parse_repo("a b") is None and U.parse_repo("../x/y/z") is None)
check("the default repository is the official one", U.DEFAULT_REPO == "Likesmod/Fishing-Reimagined" and U.configured_repo((), {})[0] == "Likesmod/Fishing-Reimagined")
d = tempfile.mkdtemp(); open(os.path.join(d, "fr_update.json"), "w").write('{"repo": "Someone/Else"}')
check("the repository is configurable: fr_update.json, and the environment wins", U.configured_repo((d,), {})[0] == "Someone/Else" and U.configured_repo((d,), {"FR_UPDATE_REPO": "https://github.com/A/B"})[0] == "A/B")
check("an API override is accepted for localhost only", U.api_base({"FR_UPDATE_API": "http://127.0.0.1:5"}) == "http://127.0.0.1:5" and U.api_base({"FR_UPDATE_API": "http://evil.example.com"}) == U.API_BASE and U.api_base({}) == U.API_BASE)

# ---------- the check
setup("1.0.1")
i = U.check("1.0.0", environ=ENV)
check("check: a newer release is 'available' with version, notes, page, date and a verified asset", i.status == "available" and i.latest == "1.0.1" and i.can_install and i.published == "2026-12-20" and i.page.startswith("https://github.com/Likesmod/"), i)
check("check: the changelog is plain readable text (Markdown and comments removed)", "Better cooler camera" in i.notes and "**" not in i.notes and "hidden" not in i.notes and "\u2022" in i.notes and "<!--" not in i.notes, i.notes)
check("check: no token or login is sent, and a User-Agent is", all(c[2] is None for c in S.calls) and all(c[1] and "FishingReimagined" in c[1] for c in S.calls))
check("check: the same version -> up to date; an older release -> 'older'", U.check("1.0.1", environ=ENV).status == "uptodate" and U.check("1.0.2", environ=ENV).status == "older")
for mode, want in (("empty", "none"), ("limited", "limited"), ("server", "error"), ("badjson", "error"), ("draft", "none"), ("badtag", "error"), ("redirect", "error")):
    S.mode = mode; r = U.check("1.0.0", environ=ENV)
    check("check: %s -> %s, never an exception, with a plain message" % (mode, want), r.status == want and r.message and not r.can_install, r)
S.mode = "empty"; r = U.check("1.0.0", environ=ENV)
check("check: the current empty releases page is handled gracefully ('No release has been published yet')", r.status == "none" and "No release" in r.message)
s0 = socket.socket(); s0.bind(("127.0.0.1", 0)); dead = s0.getsockname()[1]; s0.close()
r = U.check("1.0.0", environ={"FR_UPDATE_API": "http://127.0.0.1:%d" % dead}, timeout=2)
check("check: offline (connection refused) -> 'offline', not an error dialog", r.status == "offline" and "offline" in r.message.lower(), r)
setup("1.0.1"); S.mode = "noasset"; r = U.check("1.0.0", environ=ENV)
check("check: a release without an update package is 'available' but cannot be installed from here", r.status == "available" and not r.can_install and "release page" in r.message)

# ---------- verified download
setup("1.0.1"); info = U.check("1.0.0", environ=ENV); wd = U.make_work_dir()
p = U.download(info, os.path.join(wd, "d"))
check("download: the verified zip is saved and its hash equals the published one", os.path.isfile(p) and U.sha256_file(p) == S.zip_hash)
pkg = U.prepare(info, os.path.join(wd, "p"))
check("prepare: unpacked into a package folder holding SHA256SUMS.txt and VERSION.txt", os.path.isfile(os.path.join(pkg, "SHA256SUMS.txt")) and open(os.path.join(pkg, "VERSION.txt")).read().strip() == "1.0.1")
U.cleanup(wd)
setup("1.0.1"); S.sha_published = S.zip_hash = "0" * 64; info = U.check("1.0.0", environ=ENV); wd = U.make_work_dir()
try: U.download(info, wd); e = None
except U.UpdateError as x: e = str(x)
check("download: a file that does not match the published checksum is refused AND deleted", e and "does NOT match" in e and not os.listdir(wd), (e, os.listdir(wd)))
setup("1.0.1"); S.zip_served = S.zip[:-10] + b"X" * 10; info = U.check("1.0.0", environ=ENV)
try: U.download(info, wd); e = None
except U.UpdateError as x: e = str(x)
check("download: a tampered zip (same size, different bytes) is refused and deleted", e and "does NOT match" in e and not os.listdir(wd), e)
setup("1.0.1"); S.zip_served = S.zip[:-5]; info = U.check("1.0.0", environ=ENV)
try: U.download(info, wd); e = None
except U.UpdateError as x: e = str(x)
check("download: a truncated download is refused", e and "incomplete" in e and not os.listdir(wd), e)
setup("1.0.1"); S.mode = "nochecksum"; info = U.check("1.0.0", environ=ENV)
try: U.download(info, wd); e = None
except U.UpdateError as x: e = str(x)
check("download: a release with no published checksum is never downloaded", e and "no checksum" in e and not any(c[0] == "/dl/update.zip" for c in S.calls), e)
setup("1.0.1"); S.mode = "foreign"; info = U.check("1.0.0", environ=ENV)
try: U.download(info, wd); e = None
except U.UpdateError as x: e = str(x)
check("download: an asset that is not hosted on GitHub is refused", e and "not hosted on GitHub" in e, e)
setup("1.0.1"); S.sha_published = "ab" * 32; info = U.check("1.0.0", environ=ENV)       # the .sha256 asset and the API digest disagree
try: U.download(info, wd); e = None
except U.UpdateError as x: e = str(x)
check("download: two published checksums that disagree stop everything", e and "disagree" in e, e)
# unsafe zips
def zip_with(names):
    bio = io.BytesIO()
    with zipfile.ZipFile(bio, "w") as z:
        for n in names: z.writestr(n, "x")
    return bio.getvalue()
for nm in ("../evil.txt", "a/../../evil.txt", "/abs.txt", "C:/win.txt", "..\\evil.txt"):
    t = tempfile.mkdtemp(); zp = os.path.join(t, "z.zip"); open(zp, "wb").write(zip_with([nm, "SHA256SUMS.txt", "VERSION.txt"]))
    try: U.unpack(zp, os.path.join(t, "out")); e = None
    except U.UpdateError as x: e = str(x)
    check("unpack: the unsafe path %r is refused (zip-slip) and nothing is written outside" % nm, e and "unsafe" in e and not os.path.exists(os.path.join(t, "evil.txt")), e)
t = tempfile.mkdtemp(); zp = os.path.join(t, "z.zip"); open(zp, "wb").write(zip_with(["only.txt"]))
try: U.unpack(zp, os.path.join(t, "o")); e = None
except U.UpdateError as x: e = str(x)
check("unpack: a zip with no SHA256SUMS.txt / VERSION.txt is refused", e and "SHA256SUMS" in e, e)
setup("1.0.1", wrap="Fishing_Reimagined_update"); info = U.check("1.0.0", environ=ENV); wd = U.make_work_dir()
pkg = U.prepare(info, wd); check("unpack: a package inside one top folder is found", os.path.isfile(os.path.join(pkg, "VERSION.txt")))
setup("1.0.5"); info = U.check("1.0.0", environ=ENV); S.zip = make_pkg_zip("1.0.4"); S.zip_hash = S.sha_published = sha(S.zip); S.zip_served = None
info.asset["digest"] = "sha256:" + S.zip_hash; info.asset["size"] = len(S.zip)
try: U.prepare(info, U.make_work_dir()); e = None
except U.UpdateError as x: e = str(x)
check("prepare: a package whose VERSION.txt differs from the release tag is refused", e and "says it is version" in e, e)

# ---------- the installer applies an update: verified, settings and backups preserved, saved fish untouched, offline-safe
def fake_root():
    r = tempfile.mkdtemp()
    for d in ("plugins", "profiles", "scripts/lib", "FishingReimagined_save"): os.makedirs(os.path.join(r, d), exist_ok=True)
    open(os.path.join(r, "plugins", "vise-luau.asi"), "w").write("x"); open(os.path.join(r, "vodka.exe"), "w").write("x"); open(os.path.join(r, "vise.ini"), "w").write("enable_overlay=true\n")
    prof = {"build": "1.0.2.1", "hooks": {}}
    open(os.path.join(r, "profiles", B.PROFILE), "w").write(json.dumps(prof))
    open(os.path.join(r, "scripts", "my_other_mod.luau"), "w").write("-- not ours\n")
    open(os.path.join(r, "FishingReimagined_save", "fish.dat"), "w").write("2 fish")
    return r
def unpack_to(version, **kw):
    t = tempfile.mkdtemp(); z = zipfile.ZipFile(io.BytesIO(make_pkg_zip(version, **kw))); z.extractall(t); return t
B.say = lambda m="": None; B.progress = lambda f, t="": None
B.game_running = lambda: False
B.stop_helper = lambda: None
b1 = unpack_to("1.0.0")
root = fake_root()
# the profile hook check needs the real profile patch: use the real hook text through the backend
B.set_package_root(b1)
orig_profile_state = B.profile_state
try:
    B.install(root, os.path.join(root, "vodka.exe"), True, helper=False)
    m = B.load_manifest(root)
    check("update: a first install records version 1.0.0 from the package's VERSION.txt", m and m["version"] == "1.0.0" and B.package_version() == "1.0.0", m and m["version"])
    first_backup = m["backup"]
    sets = os.path.join(root, "scripts", "lib", "fishing_business_settings.luau")
    open(sets, "w").write("return { card_width = 300, my_edit = true }\n")        # the player edits their settings
    b2 = unpack_to("1.0.1", settings_text="return { card_width = 350, new_default = 1 }\n")
    B.set_package_root(b2)
    B.install(root, os.path.join(root, "vodka.exe"), True, helper=False)
    m2 = B.load_manifest(root)
    check("update: the installed version becomes 1.0.1", m2["version"] == "1.0.1")
    check("update: the new main script is installed", open(os.path.join(root, "scripts", "fishing_business_v020_inventory.luau")).read() == "-- main 1.0.1\n")
    check("update: the player's EDITED settings file is kept exactly as it was", open(sets).read() == "return { card_width = 300, my_edit = true }\n")
    nd = os.path.join(B.state_dir(root), "new_defaults")
    check("update: the new default settings are saved beside the backups for comparison", any(open(os.path.join(dp, f)).read().find("new_default") >= 0 for dp, _, fs in os.walk(nd) for f in fs))
    check("update: saved fish and other mods are untouched", open(os.path.join(root, "FishingReimagined_save", "fish.dat")).read() == "2 fish" and open(os.path.join(root, "scripts", "my_other_mod.luau")).read() == "-- not ours\n")
    check("update: the first backup folder still exists and is unchanged", os.path.isdir(first_backup) and first_backup in [m2["backup"]] + [os.path.join(B.state_dir(root), d) for d in os.listdir(B.state_dir(root))])
    # a player who never edited the settings: the next update replaces the file with the new default
    b3 = unpack_to("1.0.2", settings_text="return { card_width = 350, v3 = 1 }\n")
    root2 = fake_root(); B.set_package_root(b1); B.install(root2, os.path.join(root2, "vodka.exe"), True, helper=False)
    B.set_package_root(b3); B.install(root2, os.path.join(root2, "vodka.exe"), True, helper=False)
    check("update: a settings file the player has NOT edited is updated to the new default", "v3" in open(os.path.join(root2, "scripts", "lib", "fishing_business_settings.luau")).read())
    # damaged package: nothing is changed
    b4 = unpack_to("1.0.3", bad_sums=True); before = open(os.path.join(root, "scripts", "fishing_business_v020_inventory.luau")).read()
    B.set_package_root(b4)
    try: B.install(root, os.path.join(root, "vodka.exe"), True, helper=False); e = None
    except B.Stop as x: e = str(x)
    check("update: a package whose files do not match its SHA256SUMS.txt is refused before anything is copied", e and "checksum" in e and open(os.path.join(root, "scripts", "fishing_business_v020_inventory.luau")).read() == before, e)
    check("update: the version stays at 1.0.1 after the refused update", B.load_manifest(root)["version"] == "1.0.1")
    # ---- the game is running: an update is never forced (nothing is changed, the version stays)
    b5 = unpack_to("1.0.4"); B.set_package_root(b5)
    before_main = open(os.path.join(root, "scripts", "fishing_business_v020_inventory.luau")).read(); ver_before = B.load_manifest(root)["version"]
    B.game_running = lambda: True
    try: B.install(root, os.path.join(root, "vodka.exe"), True, helper=False); e = None
    except B.Stop as x: e = str(x)
    check("update: while the game is running it refuses ('the game is running') and changes nothing", e and "game is running" in e and open(os.path.join(root, "scripts", "fishing_business_v020_inventory.luau")).read() == before_main and B.load_manifest(root)["version"] == ver_before, e)
    B.game_running = lambda: False
    # ---- an interrupted update: the copy of the second file fails (power cut, disk error, antivirus lock)
    real_copy = shutil.copyfile; calls = {"n": 0}
    def flaky(src, dst, *a, **k):
        if str(dst).endswith(".fbtmp"):
            calls["n"] += 1
            if calls["n"] == 2: raise OSError("simulated: disk error during the update")
        return real_copy(src, dst, *a, **k)
    first_backup_files = sorted(os.listdir(first_backup))
    b6 = unpack_to("1.0.5"); B.set_package_root(b6); shutil.copyfile = flaky
    try: B.install(root, os.path.join(root, "vodka.exe"), True, helper=False); e = None
    except OSError as x: e = str(x)
    finally: shutil.copyfile = real_copy
    check("interrupted update: the failure is reported, not hidden", e and "simulated" in e, e)
    mi = B.load_manifest(root)
    check("interrupted update: the install record is still written (the finally block), so repair and uninstall know what is there", mi is not None and mi.get("backup"), mi)
    check("interrupted update: the first backups are untouched", os.path.isdir(first_backup) and sorted(os.listdir(first_backup)) == first_backup_files)
    mains = open(os.path.join(root, "scripts", "fishing_business_v020_inventory.luau")).read()
    check("interrupted update: no file is half written (each file is replaced atomically, so it is entirely old or entirely new)", mains in ("-- main 1.0.1\n", "-- main 1.0.5\n"), mains)
    check("interrupted update: the player's edited settings and saved fish are still untouched", open(sets).read() == "return { card_width = 300, my_edit = true }\n" and open(os.path.join(root, "FishingReimagined_save", "fish.dat")).read() == "2 fish")
    # ---- repair after the interrupted update: running the same package again completes it
    B.set_package_root(b6); B.install(root, os.path.join(root, "vodka.exe"), True, helper=False)
    check("repair after an interrupted update: everything of 1.0.5 is installed and the version is 1.0.5", B.load_manifest(root)["version"] == "1.0.5" and open(os.path.join(root, "scripts", "fishing_business_v020_inventory.luau")).read() == "-- main 1.0.5\n" and open(os.path.join(root, "plugins", "weight-tap.asi")).read() == "ASI-1.0.5")
    check("repair: the edited settings file is still the player's own", open(sets).read() == "return { card_width = 300, my_edit = true }\n")
    # ---- repair puts back a file that was deleted or damaged after an update
    os.remove(os.path.join(root, "scripts", "fishing_business_v020_inventory.luau")); open(os.path.join(root, "plugins", "weight-tap.asi"), "w").write("damaged")
    B.install(root, os.path.join(root, "vodka.exe"), True, helper=False)
    check("repair: a deleted or damaged file is put back from the verified package", open(os.path.join(root, "scripts", "fishing_business_v020_inventory.luau")).read() == "-- main 1.0.5\n" and open(os.path.join(root, "plugins", "weight-tap.asi")).read() == "ASI-1.0.5")
    # ---- uninstall after updates: our files go, the player's own files and saved fish stay
    B.uninstall(root, True)
    check("uninstall after updates: our script is removed, other mods and saved fish are untouched", not os.path.exists(os.path.join(root, "scripts", "fishing_business_v020_inventory.luau")) and open(os.path.join(root, "scripts", "my_other_mod.luau")).read() == "-- not ours\n" and open(os.path.join(root, "FishingReimagined_save", "fish.dat")).read() == "2 fish")
    B.set_package_root(None)
finally:
    B.set_package_root(None)
check("set_package_root(None) returns to the bundled package", B.PKG == B.BUNDLED)

print("%d passed, %d failed" % (ok, fails))
sys.exit(1 if fails else 0)
