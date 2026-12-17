#!/usr/bin/env python3
r"""Fishing Reimagined v1.0.0 installer. Runs as FishingReimagined_Installer.exe (no Python needed) or as this script (Python 3.8+, standard library only).

  install.py install    [--root "C:\...\GTA VODKA"] [--exe "C:\...\vodka.exe"] [--yes]
  install.py uninstall  [--root ...] [--yes]
  install.py status     [--root ...]

What install does (and nothing else):
  1. checks the game is not running and the folder is your VODKA folder (profiles\1.0.2.1.json and plugins\ must exist);
  2. checks every file in this package against SHA256SUMS.txt;
  3. backs up every file it is about to replace, and the profile, into <VODKA>\FishingReimagined_install\backup_<time>\;
  4. copies scripts\ and plugins\weight-tap.asi into the VODKA folder;
  5. adds the two hooks.native_watch entries the weight plugin needs to profiles\1.0.2.1.json (textual edit, JSON checked before and after);
  6. copies the KEEP helper and writes "Fishing Reimagined - Start KEEP helper.bat" into the VODKA folder;
  7. writes FishingReimagined_install\manifest.json, which is what uninstall uses.
Your saved fish live in VISE's storage under the script name; neither install nor uninstall touches them.
"""
import argparse, datetime, hashlib, json, os, re, shutil, subprocess, sys, time

# When built as FishingReimagined_Installer.exe (PyInstaller --onefile) the package files sit next to the exe, not in its temp unpack folder.
HERE = os.path.dirname(os.path.abspath(sys.executable)) if getattr(sys, "frozen", False) else os.path.dirname(os.path.abspath(__file__))
def _payload_root():
    """Where the package files (scripts, plugins, tools, SHA256SUMS.txt, VERSION.txt) are. The public Setup.exe carries them inside itself (PyInstaller --add-data payload;payload);
    the developer kit has a payload folder next to (or one level above) the program; the classic zip layout has them right next to install.py."""
    for base in ((getattr(sys, "_MEIPASS", None),) if getattr(sys, "frozen", False) else ()) + (HERE, os.path.dirname(HERE)):
        if base and os.path.isfile(os.path.join(base, "payload", "SHA256SUMS.txt")): return os.path.join(base, "payload")
    return HERE
BUNDLED = _payload_root()
PKG = BUNDLED                      # the package that install() copies from: the bundled one, or (set_package_root) a downloaded and verified update
def set_package_root(p):
    global PKG
    PKG = os.path.abspath(p) if p else BUNDLED
def package_version(pkg=None):
    try: return open(os.path.join(pkg or PKG, "VERSION.txt"), encoding="utf-8").read().strip() or "1.0.0"
    except OSError: return "1.0.0"
NOTICE_FILES = ("THIRD_PARTY_NOTICES.txt", os.path.join("licenses", "VISE_LICENSE_MIT.txt"))   # copied to FishingReimagined_install\\notices so the licences travel with the installed mod
PRESERVE_EDITED = ("scripts/lib/fishing_business_settings.luau",)      # the player's settings file: an update never overwrites a copy the player has edited
PROFILE = "1.0.2.1.json"
SCRIPT_NAME = "fishing_business_v020_inventory.luau"
PLUGIN = os.path.join("plugins", "weight-tap.asi")
STATE_DIR = "FishingReimagined_install"
BAT_NAME = "Fishing Reimagined - Start KEEP helper.bat"
PLAY_NAME = "Fishing Reimagined - Play.bat"
GAME_EXE = "vodka.exe"
HOOK_NAMES = ("STATS::_STAT_FISH_WEIGHED", "STATS::_STAT_FISH_CAUGHT")
# What the weight plugin needs, for game build 1.0.2.1. An existing profile entry is only accepted when every value matches.
EXPECTED_HOOKS = {
    "STATS::_STAT_FISH_WEIGHED": ("0x04463790", "56 57 48 83 EC 28 83 79 10 00 48 89 CE 78 2F 48", 6),
    "STATS::_STAT_FISH_CAUGHT": ("0x04463730", "56 57 48 83 EC 38 83 79 10 00 48 89 CE 78 3A 48", 6),
}
HOOK_KEYS = {"name", "rva", "prologue", "move_len"}
BLOCK_LINES = [
    '    "native_watch": [',
    '      {"name": "STATS::_STAT_FISH_WEIGHED", "rva": "0x04463790", "prologue": "56 57 48 83 EC 28 83 79 10 00 48 89 CE 78 2F 48", "move_len": 6},',
    '      {"name": "STATS::_STAT_FISH_CAUGHT", "rva": "0x04463730", "prologue": "56 57 48 83 EC 38 83 79 10 00 48 89 CE 78 3A 48", "move_len": 6}',
    '    ]',
]

class Stop(Exception):
    pass

def say(msg=""): print(msg, flush=True)
def progress(fraction, text=""):
    """Hook for a front end (FishingReimagined_Setup.py replaces it); the command-line installer ignores it."""
    pass
def sha_bytes(b): return hashlib.sha256(b).hexdigest()
def sha_file(p):
    with open(p, "rb") as f: return sha_bytes(f.read())
def stamp(now=None): return (now or datetime.datetime.now()).strftime("%Y%m%d_%H%M%S_%f")

# ---------------------------------------------------------------- profile (textual edit, nothing else in the file is rewritten)
def split_bom(raw):
    return (b"\xef\xbb\xbf", raw[3:]) if raw.startswith(b"\xef\xbb\xbf") else (b"", raw)

def hook_check(text):
    """(state, reason). state: 'absent' (we may add the hooks), 'ours' (both entries present AND every address / prologue / move_len
    equals EXPECTED_HOOKS), 'other' (anything else: never edited by us; reason says what is wrong)."""
    if "native_watch" not in text: return "absent", ""
    try:
        nw = json.loads(text)["hooks"]["native_watch"]
        if not isinstance(nw, list): raise ValueError
    except Exception:
        return "other", "hooks.native_watch is not a list of entries I can read"
    for name, (rva, pro, mv) in EXPECTED_HOOKS.items():
        ents = [e for e in nw if isinstance(e, dict) and e.get("name") == name]
        if not ents: return "other", "it does not contain %s (it has other native_watch entries)" % name
        if len(ents) > 1: return "other", "%s appears %d times" % (name, len(ents))
        e = ents[0]
        if set(e) != HOOK_KEYS: return "other", "%s has unexpected or missing fields (%s)" % (name, ", ".join(sorted(set(e) ^ HOOK_KEYS)))
        got_rva = str(e["rva"]).strip().lower(); got_pro = " ".join(str(e["prologue"]).upper().split())
        if got_rva != rva.lower(): return "other", "%s has rva %s, but build 1.0.2.1 needs %s" % (name, e["rva"], rva)
        if got_pro != pro: return "other", "%s has prologue '%s', but build 1.0.2.1 needs '%s'" % (name, e["prologue"], pro)
        if isinstance(e["move_len"], bool) or e["move_len"] != mv: return "other", "%s has move_len %s, but it needs %d" % (name, e["move_len"], mv)
    return "ours", ""

def profile_state(text): return hook_check(text)[0]

def patch_text(text):
    json.loads(text)
    ms = list(re.finditer(r'"hooks"\s*:\s*\{', text))
    if len(ms) != 1: raise Stop('the profile has %d "hooks" objects (expected exactly 1); nothing was changed' % len(ms))
    nl = "\r\n" if "\r\n" in text else "\n"
    end = ms[0].end(); rest = text[end:]
    empty = re.match(r"\s*\}", rest) is not None
    out = text[:end] + nl + nl.join(BLOCK_LINES) + ("" if empty else ",") + rest
    if hook_check(out)[0] != "ours": raise Stop("internal check after the profile edit failed; nothing was changed")
    return out

def unpatch_text(text):
    """remove exactly the block patch_text adds; None if the profile does not contain exactly that block"""
    for nl in ("\r\n", "\n"):
        block = nl.join(BLOCK_LINES)
        for tail in ("," + "", ""):
            if (nl + block + tail) in text:
                out = text.replace(nl + block + tail, "", 1)
                try:
                    j = json.loads(out)
                except Exception:
                    continue
                if "native_watch" not in j.get("hooks", {}): return out
    return None

# ---------------------------------------------------------------- helpers
def read_sums():
    p = os.path.join(PKG, "SHA256SUMS.txt")
    if not os.path.isfile(p): raise Stop("SHA256SUMS.txt is missing from this package: re-extract the whole zip and try again")
    sums = {}
    for line in open(p, encoding="utf-8"):
        line = line.strip()
        if line and not line.startswith("#"):
            h, name = line.split(None, 1)
            sums[name.strip().lstrip("*").replace("\\", "/")] = h.lower()
    return sums

def payload_files():
    out = []
    for base in ("scripts",):
        for d, _, fs in os.walk(os.path.join(PKG, base)):
            for f in fs: out.append(os.path.relpath(os.path.join(d, f), PKG))
    out.append(PLUGIN)
    return sorted(out)

def verify_package(files):
    sums = read_sums()
    for rel in files:
        src = os.path.join(PKG, rel)
        if not os.path.isfile(src):
            if rel == PLUGIN: raise Stop("plugins\\weight-tap.asi is missing from this package. Re-extract the whole zip.")
            raise Stop("missing from the package: " + rel)
        want = sums.get(rel.replace("\\", "/"))
        if want is None: raise Stop("not listed in SHA256SUMS.txt: " + rel)
        if sha_file(src) != want: raise Stop("damaged or modified file (checksum differs): " + rel + ". Re-extract the zip and try again.")

def game_running():
    if os.name != "nt": return False
    try:
        out = subprocess.run(["tasklist", "/FI", "IMAGENAME eq " + GAME_EXE], capture_output=True, text=True, timeout=20, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0)).stdout
        return GAME_EXE.lower() in out.lower()
    except Exception:
        return False

def looks_like_root(p):
    return bool(p) and os.path.isfile(os.path.join(p, "profiles", PROFILE)) and os.path.isdir(os.path.join(p, "plugins"))

def find_root(arg, yes):
    cands = [arg] if arg else [os.getcwd(), os.path.dirname(HERE), HERE]
    for c in cands:
        if looks_like_root(c): return os.path.abspath(c)
    if arg: raise Stop('"%s" is not your VODKA folder: it must contain profiles\\%s and plugins\\ (VISE creates both).' % (arg, PROFILE))
    if yes: raise Stop("could not find your VODKA folder; pass it with --root")
    try:
        found = find_candidates()
        if len(found) == 1:
            say("Found a VODKA folder: " + found[0])
            if input("Use it? Type Y and Enter, or just Enter to type another path: ").strip().lower() == "y": return os.path.abspath(found[0])
        elif len(found) > 1:
            say("Found these VODKA folders:")
            for i, f in enumerate(found, 1): say("  %d = %s" % (i, f))
            c = input("Type a number to use one, or just Enter to type another path: ").strip()
            if c.isdigit() and 1 <= int(c) <= len(found): return os.path.abspath(found[int(c) - 1])
    except EOFError:
        pass
    say("Paste the path of your VODKA folder (the one that contains vodka.exe, plugins and profiles), then press Enter.")
    say('Example:  C:\\Users\\you\\Desktop\\GTA VODKA')
    p = input("> ").strip().strip('"')
    if not looks_like_root(p): raise Stop('"%s" is not your VODKA folder: it must contain profiles\\%s and plugins\\.' % (p, PROFILE))
    return os.path.abspath(p)

def find_candidates():
    """Read-only look at the usual places for a VODKA folder (one level below Desktop, Downloads, Documents and the home folder)."""
    out = []
    home = os.path.expanduser("~")
    for base in (os.path.join(home, "Desktop"), os.path.join(home, "Downloads"), os.path.join(home, "Documents"), home):
        try:
            for n in sorted(os.listdir(base)):
                p = os.path.join(base, n)
                if os.path.isdir(p) and looks_like_root(p) and p not in out: out.append(p)
        except OSError:
            pass
    return out

def check_compat(root, exe):
    """Game / VISE compatibility. Raises Stop for anything that would make the mod silently do nothing; returns a list of notes."""
    notes = []
    if not os.path.isfile(os.path.join(root, "plugins", "vise-luau.asi")):
        raise Stop("plugins\\vise-luau.asi is not in this VODKA folder. Fishing Reimagined needs VISE with its Luau scripting plugin installed first (VODKA 0.7.x for GTA VI build 1.0.2.1). Nothing was changed.")
    notes.append("VISE Luau plugin found; profile for game build 1.0.2.1 found.")
    ini = os.path.join(root, "vise.ini")
    try:
        t = open(ini, encoding="utf-8", errors="replace").read().replace(" ", "").lower()
        if "enable_overlay=false" in t: notes.append("WARNING: vise.ini has enable_overlay=false. The inventory and cards are drawn by the VISE overlay: set enable_overlay=true or nothing will show.")
        elif "enable_overlay=true" not in t: notes.append("Note: vise.ini does not say enable_overlay=true. If no cards or inventory appear in game, add that line.")
    except OSError:
        notes.append("Note: vise.ini was not found in this folder; the overlay setting could not be checked.")
    if not os.path.isfile(exe): notes.append("Note: %s was not found; only used to confirm the folder." % os.path.basename(exe))
    return notes

def state_dir(root): return os.path.join(root, STATE_DIR)
def manifest_path(root): return os.path.join(state_dir(root), "manifest.json")
def load_manifest(root):
    p = manifest_path(root)
    return json.load(open(p, encoding="utf-8")) if os.path.isfile(p) else None

# ---------------------------------------------------------------- migration from the development name (FishingBusiness_install)
OLD_STATE_DIR = "FishingBusiness_install"
OLD_BAT_NAME = "Fishing Business - Start KEEP helper.bat"
HELPER_FILES = ("keep_release_helper.py", "keep_release_helper.exe", "FishingReimagined_KeepHelper.exe")
def old_state_dir(root): return os.path.join(root, OLD_STATE_DIR)
def old_install_present(root):
    return os.path.isdir(old_state_dir(root)) or _old_bat_is_ours(root)
def _old_bat_is_ours(root):
    p = os.path.join(root, OLD_BAT_NAME)
    try: return os.path.isfile(p) and "keep_release_helper" in open(p, encoding="utf-8", errors="replace").read()
    except OSError: return False
def has_earlier_install(root):
    return load_manifest(root) is not None or os.path.isfile(os.path.join(old_state_dir(root), "manifest.json"))
def load_manifest_any(root):
    """The install record, from the current state folder or, failing that, from the development-name folder."""
    m = load_manifest(root)
    if m is not None: return m
    p = os.path.join(old_state_dir(root), "manifest.json")
    return json.load(open(p, encoding="utf-8")) if os.path.isfile(p) else None
def _free_name(path):
    if not os.path.exists(path): return path
    i = 2
    while os.path.exists("%s_migrated%d" % (path, i)): i += 1
    return "%s_migrated%d" % (path, i)
def migrate_old_install(root):
    """Moves an install made under the development name (FishingBusiness_install, 'Fishing Business - Start KEEP helper.bat') to the current names.
    Nothing is deleted except the old helper program copies (they are replaced) and the old launcher, and only when it is ours.
    Backups keep their names (so 'the oldest backup' still means the original), the manifest is kept and its backup path is rewritten.
    Saved fish are not touched: VISE stores them by script name, outside these folders. Returns a list of notes."""
    notes = []
    old, new = old_state_dir(root), state_dir(root)
    if os.path.isdir(old):
        stop_helper()
        for hn in HELPER_FILES: remove_helper_file(os.path.join(old, hn))
        try:
            if not os.path.isdir(new):
                os.replace(old, new)
            else:
                for n in sorted(os.listdir(old)):
                    src = os.path.join(old, n)
                    dst = os.path.join(new, n)
                    if n == "manifest.json":
                        dst = os.path.join(new, "manifest.json") if not os.path.exists(os.path.join(new, "manifest.json")) else _free_name(os.path.join(new, "manifest_from_FishingBusiness_install.json"))
                    else:
                        dst = _free_name(dst)
                    os.replace(src, dst)
                os.rmdir(old)
        except OSError as e:
            raise Stop("could not move %s to %s (%s). If the KEEP helper is open, close it and run this again. Nothing else was changed." % (OLD_STATE_DIR, STATE_DIR, e))
        m = load_manifest(root)
        if m is not None:
            b = str(m.get("backup", ""))
            if os.path.normcase(b).startswith(os.path.normcase(old)):
                m["backup"] = new + b[len(old):]
            m["migrated_from"] = OLD_STATE_DIR
            with open(manifest_path(root), "w", encoding="utf-8") as f: json.dump(m, f, indent=1)
        notes.append("Moved the earlier install record and its backups from %s to %s (nothing lost)." % (OLD_STATE_DIR, STATE_DIR))
    if _old_bat_is_ours(root):
        os.remove(os.path.join(root, OLD_BAT_NAME)); notes.append("Removed the old launcher '%s' (replaced by the new launchers)." % OLD_BAT_NAME)
    return notes

NEW_HELPER_EXE = os.path.join("tools", "FishingReimagined_KeepHelper.exe")   # v2: windowless, one copy, exits with the game (built on Windows, see BUILD_WINDOWS_EXES.txt)
HELPER_EXE = os.path.join("tools", "keep_release_helper.exe")                # v1: the verified console build, used only when the v2 exe is not in the package
LAUNCHER_PLUGIN = os.path.join("plugins", "fr-keep-launcher.asi")   # optional native VISE plugin: starts the helper when the game loads (built on Windows, see BUILD_WINDOWS.txt)
CONSENT_NAME = "keep_helper.enabled"                                 # written only when the player chose the helper; holds the helper exe's SHA-256; the plugin starts nothing without it
HELPER_DISCLOSURE = """ABOUT THE KEEP HELPER (please read)
  Why: the KEEP cinematic needs one real press of the R key, and the game does not accept that from a script. A small helper program does it.
  What it does: it watches VISE's vise*.log files in your VODKA folder for the mod's "RELEASE_R_REQUEST" line and, for each one, taps R once, but only
  while the game window is in front and no R / Shift / Ctrl / Alt / Windows key is held.
  What it does not do: no administrator rights, no Windows startup entry or scheduled task, no network use, no access to the game's memory, no DLL injection.
  When it runs: when you install WITH the helper, a small optional VISE plugin (plugins\\fr-keep-launcher.asi) starts the helper a few seconds after the game loads, so you can start the game from your normal VODKA launcher. It starts it only because you chose the helper here, only from the fixed file FishingReimagined_install\\FishingReimagined_KeepHelper.exe and only if that file still matches its recorded checksum. (If this package does not contain that plugin, start the game with 'Fishing Reimagined - Play.bat' instead.) The helper runs in the background without a window, only one copy at a time, and it closes by itself when the game closes (or after 15 minutes if the game never starts).
  Where it writes: only its log file, FishingReimagined_install\\keep_helper.log in your VODKA folder (errors are recorded there). The plugin and its consent file (FishingReimagined_install\\keep_helper.enabled) are removed when you uninstall or install again without the helper.
  Without it: KEEP still saves your fish; only the release animation of the cinematic does not play."""

def helper_kind():
    """Which helper this package carries: 'new' (windowless exe), 'v1' (console exe) or 'py' (script only)."""
    if os.path.isfile(os.path.join(PKG, NEW_HELPER_EXE)): return "new"
    if os.path.isfile(os.path.join(PKG, HELPER_EXE)): return "v1"
    return "py"

def helper_bat(root, exe, kind="py"):
    sd = state_dir(root)
    head = '@echo off\r\ntitle Fishing Reimagined - KEEP helper\r\n'
    if kind == "new":
        hx = os.path.join(sd, "FishingReimagined_KeepHelper.exe")
        return (head + 'start "" "%s" --vodka "%s" --exe "%s"\r\n'
                'echo The KEEP helper is running in the background (no window). It closes by itself when the game closes.\r\n'
                'echo If something goes wrong, see %s\r\n'
                'timeout /t 4 >nul\r\n') % (hx, root, exe, os.path.join(sd, "keep_helper.log"))
    if kind == "v1":
        hx = os.path.join(sd, "keep_release_helper.exe")
        return (head + 'echo Starting the KEEP helper minimized. It stays open until you close it (Ctrl+C in its window).\r\n'
                'start "KEEP helper" /min "%s" --vodka "%s" --exe "%s"\r\ntimeout /t 4 >nul\r\n') % (hx, root, exe)
    py = os.path.join(sd, "keep_release_helper.py")
    return (head + 'where pyw >nul 2>nul && (start "" pyw -3 "%s" --vodka "%s" --exe "%s" & goto ok)\r\n'
            'where pythonw >nul 2>nul && (start "" pythonw "%s" --vodka "%s" --exe "%s" & goto ok)\r\n'
            'echo Python 3 was not found. Install it from https://www.python.org/downloads/ (tick "Add python.exe to PATH"), then run this again.\r\n'
            'pause\r\ngoto end\r\n:ok\r\necho The KEEP helper is running in the background (no window). It closes by itself when the game closes.\r\n'
            'echo If something goes wrong, see %s\r\ntimeout /t 4 >nul\r\n:end\r\n') % (py, root, exe, py, root, exe, os.path.join(sd, "keep_helper.log"))

def play_bat(root, exe, kind):
    """Optional one-click launcher: starts the KEEP helper in the background, then the game program the user gave the installer."""
    sd = state_dir(root)
    head = '@echo off\r\ntitle Fishing Reimagined - Play\r\n'
    if kind == "new": start = 'start "" "%s" --vodka "%s" --exe "%s"\r\n' % (os.path.join(sd, "FishingReimagined_KeepHelper.exe"), root, exe)
    elif kind == "v1": start = 'start "KEEP helper" /min "%s" --vodka "%s" --exe "%s"\r\n' % (os.path.join(sd, "keep_release_helper.exe"), root, exe)
    else:
        py = os.path.join(sd, "keep_release_helper.py")
        start = ('where pyw >nul 2>nul && (start "" pyw -3 "%s" --vodka "%s" --exe "%s" & goto game)\r\n'
                 'where pythonw >nul 2>nul && (start "" pythonw "%s" --vodka "%s" --exe "%s" & goto game)\r\n'
                 'echo Python 3 was not found, so the KEEP helper was not started (KEEP still saves fish; the release animation will not play).\r\n:game\r\n') % (py, root, exe, py, root, exe)
    return head + start + 'start "" /d "%s" "%s"\r\n' % (root, exe)

STOP_EVENT = "Local\\FishingReimagined_KeepHelper_Stop"
def stop_helper():
    """Asks a running v2 KEEP helper to exit (its files cannot be replaced or removed while it runs). Windows only; returns True if one answered."""
    if os.name != "nt": return False
    try:
        import ctypes
        k = ctypes.WinDLL("kernel32", use_last_error=True)
        k.OpenEventW.restype = ctypes.c_void_p; k.OpenEventW.argtypes = [ctypes.c_uint32, ctypes.c_int, ctypes.c_wchar_p]
        k.SetEvent.argtypes = [ctypes.c_void_p]; k.CloseHandle.argtypes = [ctypes.c_void_p]
        h = k.OpenEventW(0x0002, 0, STOP_EVENT)
        if not h: return False
        k.SetEvent(h); k.CloseHandle(h); time.sleep(1.5); return True
    except Exception:
        return False

def launcher_available(kind):
    """The optional startup plugin is used only with the windowless helper exe and only when the package carries it."""
    return kind == "new" and os.path.isfile(os.path.join(PKG, LAUNCHER_PLUGIN))

def consent_path(root): return os.path.join(state_dir(root), CONSENT_NAME)

def remove_launcher(root, man=None):
    """Removes the startup plugin and its consent file (idempotent). Returns True if anything was removed."""
    gone = False
    for pth in (os.path.join(root, LAUNCHER_PLUGIN), consent_path(root)):
        try:
            if os.path.isfile(pth): os.remove(pth); gone = True
        except OSError:
            say("Could not remove %s (is the game running?). Close it, then delete that file yourself." % pth)
    if man is not None:
        rel = LAUNCHER_PLUGIN
        if rel in man.get("files", []): man["files"].remove(rel)
        man.get("hashes", {}).pop(rel, None)
        man["launcher"] = False
    return gone

def remove_helper_file(path):
    try:
        if os.path.isfile(path): os.remove(path)
    except OSError:
        say("Could not remove %s (the helper may still be running). Close it, then delete that file yourself." % path)

# ---------------------------------------------------------------- install
def install(root, exe, yes, now=None, helper=True):
    if game_running(): raise Stop("the game is running. Close it completely, then run the installer again.")
    if has_earlier_install(root):
        say("An earlier install of Fishing Reimagined was found here; it will be updated (the files it replaces are backed up again).")
    progress(0.03, "Checking VISE and the game")
    for n in check_compat(root, exe): say(n)
    files = payload_files()
    kind = helper_kind() if helper else None
    hx_payload = [x for x in (NEW_HELPER_EXE, HELPER_EXE) if os.path.isfile(os.path.join(PKG, x))] if helper else []
    use_launcher = bool(helper) and launcher_available(kind)
    verify_package(files + hx_payload + ([LAUNCHER_PLUGIN] if use_launcher else []) + [x for x in ['VERSION.txt'] + list(NOTICE_FILES) if os.path.isfile(os.path.join(PKG, x))])
    progress(0.10, "Verifying the package files")
    say("Package checked: %d files match SHA256SUMS.txt." % len(files))
    prof = os.path.join(root, "profiles", PROFILE)
    raw = open(prof, "rb").read(); bom, body = split_bom(raw)
    text = body.decode("utf-8"); json.loads(text)
    pstate = profile_state(text)
    if pstate == "other":
        raise Stop('profiles\\%s already has a different "native_watch" entry: %s. I will not accept or overwrite it. Nothing was changed. Remove that entry, or send me the file.' % (PROFILE, hook_check(text)[1]))
    if pstate == "ours": say("Profile hooks checked: both weight hooks are present and their addresses and prologue bytes match build 1.0.2.1.")
    say("")
    if helper:
        say(HELPER_DISCLOSURE)
        if kind == "v1": say("  NOTE: this package carries the older build of the helper: it runs in a minimized window that you close yourself, and it does not close when the game closes.\n  (The windowless build has to be built once on Windows: see BUILD_WINDOWS_EXES.txt.)")
        elif kind == "py": say("  NOTE: this package has no helper exe, so Python 3 runs the helper script (without a window).")
        if kind == "new" and not use_launcher: say("  NOTE: this package has no startup plugin (plugins\\fr-keep-launcher.asi), so start the game with 'Fishing Reimagined - Play.bat' for the helper to run.")
    else: say("The KEEP helper will NOT be installed (--no-helper). KEEP still saves your fish; the release animation will not play.")
    if not yes:
        say("")
        say("VODKA folder : " + root)
        say("This will copy %d script files and the weight-tap plugin, edit profiles\\%s (backup first)%s." % (len(files) - 1, PROFILE, " and add the KEEP helper and its launcher" if helper else ""))
        try: ans = input("Type Y and Enter to install%s, anything else to cancel: " % (", or H and Enter to install WITHOUT the KEEP helper" if helper else "")).strip().lower()
        except EOFError: ans = ""
        if ans == "h" and helper: helper = False; kind = None; hx_payload = []; use_launcher = False; say("OK: installing without the KEEP helper.")
        elif ans != "y": raise Stop("cancelled; nothing was changed")
    stop_helper()
    for n in migrate_old_install(root): say(n)
    bdir = os.path.join(state_dir(root), "backup_" + stamp(now)); os.makedirs(bdir)
    man = {"version": package_version(), "root": root, "backup": bdir, "files": [], "replaced": [], "profile_patched": False, "plugin_preexisting": False, "helper": bool(helper), "launcher": False, "kept": [], "hashes": {}}
    old = load_manifest(root)
    if old:
        man["files"] = list(old.get("files", [])); man["replaced"] = list(old.get("replaced", []))
        man["profile_patched"] = bool(old.get("profile_patched")); man["plugin_preexisting"] = bool(old.get("plugin_preexisting"))
        man["kept"] = list(old.get("kept", [])); man["hashes"] = dict(old.get("hashes", {}))
    try:
        for i, rel in enumerate(files):
            progress(0.15 + 0.60 * i / max(1, len(files)), "Installing " + rel.replace("\\", "/"))
            dst = os.path.join(root, rel); src = os.path.join(PKG, rel)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            if os.path.isfile(dst) and rel.replace("\\", "/") in PRESERVE_EDITED and old and old.get("hashes", {}).get(rel) and sha_file(dst) not in (old["hashes"][rel], sha_file(src)):
                # the player edited this file after the last install: it stays exactly as they left it; the new default is put beside the backups for them to compare
                nd = os.path.join(state_dir(root), "new_defaults", os.path.basename(bdir)); os.makedirs(os.path.dirname(os.path.join(nd, rel)), exist_ok=True)
                shutil.copyfile(src, os.path.join(nd, rel))
                say("Kept your edited settings file (%s). The new default is saved in %s." % (rel.replace("\\", "/"), nd))
                continue
            if os.path.isfile(dst):
                if sha_file(dst) == sha_file(src):
                    # Identical file that was already there: it is NOT ours, so uninstall must never delete it.
                    if rel not in man["files"] and rel not in man["replaced"] and rel not in man["kept"]: man["kept"].append(rel)
                    continue
                bk = os.path.join(bdir, rel); os.makedirs(os.path.dirname(bk), exist_ok=True); shutil.copy2(dst, bk)
                if sha_file(bk) != sha_file(dst): raise Stop("backup of %s did not verify; stopping" % rel)
                if rel in man["kept"]: man["kept"].remove(rel)
                if rel not in man["replaced"] and rel not in man["files"]: man["replaced"].append(rel)
                if rel == PLUGIN and not (old and PLUGIN in old.get("files", [])): man["plugin_preexisting"] = True
            elif rel not in man["files"]: man["files"].append(rel)
            tmp = dst + ".fbtmp"; shutil.copyfile(src, tmp); os.replace(tmp, dst)
            if sha_file(dst) != sha_file(src): raise Stop("copy of %s did not verify; stopping" % rel)
            man["hashes"][rel] = sha_file(src)
        progress(0.80, "Configuring the weight hooks")
        if pstate == "absent":
            pbk = os.path.join(bdir, "profiles"); os.makedirs(pbk)
            with open(os.path.join(pbk, PROFILE), "wb") as f: f.write(raw)
            tmp = prof + ".fbtmp"
            with open(tmp, "wb") as f: f.write(bom + patch_text(text).encode("utf-8"))
            os.replace(tmp, prof); man["profile_patched"] = True
            say("Profile edited (backup in %s)." % os.path.join(bdir, "profiles"))
        else:
            say("Profile already has the two weight hooks; left as it is.")
        nd = os.path.join(state_dir(root), "notices"); os.makedirs(nd, exist_ok=True)
        for rel in NOTICE_FILES:
            if os.path.isfile(os.path.join(PKG, rel)): shutil.copyfile(os.path.join(PKG, rel), os.path.join(nd, os.path.basename(rel)))
        progress(0.90, "Setting up the KEEP helper" if helper else "Finishing")
        for hn in HELPER_FILES: remove_helper_file(os.path.join(state_dir(root), hn))      # no stale copy of another helper build is left behind
        if not helper:
            if remove_launcher(root, man): say("Removed the KEEP helper startup plugin and its consent file.")
            for lb in (BAT_NAME, PLAY_NAME):
                if os.path.isfile(os.path.join(root, lb)): os.remove(os.path.join(root, lb)); say("Removed the earlier KEEP helper launcher: " + lb)
        if helper:
            shutil.copyfile(os.path.join(PKG, "tools", "keep_release_helper.py"), os.path.join(state_dir(root), "keep_release_helper.py"))
            if kind == "new": shutil.copyfile(os.path.join(PKG, NEW_HELPER_EXE), os.path.join(state_dir(root), "FishingReimagined_KeepHelper.exe"))
            if kind == "v1": shutil.copyfile(os.path.join(PKG, HELPER_EXE), os.path.join(state_dir(root), "keep_release_helper.exe"))
            if use_launcher:
                lp = os.path.join(root, LAUNCHER_PLUGIN); src = os.path.join(PKG, LAUNCHER_PLUGIN); os.makedirs(os.path.dirname(lp), exist_ok=True)
                foreign = os.path.isfile(lp) and LAUNCHER_PLUGIN not in man["files"] and LAUNCHER_PLUGIN not in man["replaced"] and sha_file(lp) != sha_file(src)
                if foreign:                                    # a different file of that name was already there: backed up first, put back on uninstall
                    bk = os.path.join(bdir, LAUNCHER_PLUGIN); os.makedirs(os.path.dirname(bk), exist_ok=True); shutil.copy2(lp, bk)
                    if sha_file(bk) != sha_file(lp): raise Stop("backup of the existing %s did not verify; stopping" % LAUNCHER_PLUGIN)
                    man["replaced"].append(LAUNCHER_PLUGIN)
                tmp = lp + ".fbtmp"; shutil.copyfile(src, tmp); os.replace(tmp, lp)
                if sha_file(lp) != sha_file(src): raise Stop("copy of the startup plugin did not verify; stopping")
                if LAUNCHER_PLUGIN not in man["files"] and LAUNCHER_PLUGIN not in man["replaced"]: man["files"].append(LAUNCHER_PLUGIN)
                man["hashes"][LAUNCHER_PLUGIN] = sha_file(src); man["launcher"] = True
                # consent: written LAST, only now that the helper exe and the plugin are both in place; it records the exact helper the plugin may start
                hsha = sha_file(os.path.join(state_dir(root), "FishingReimagined_KeepHelper.exe"))
                tmp = consent_path(root) + ".fbtmp"
                with open(tmp, "w", encoding="ascii", newline="\r\n") as f: f.write("# Written by the Fishing Reimagined installer because you chose the KEEP helper. Delete this file to stop the plugin from starting it.\nversion=%s\nsha256=%s\n" % (package_version(), hsha))
                os.replace(tmp, consent_path(root))
            else:
                remove_launcher(root, man)
            with open(os.path.join(root, BAT_NAME), "w", newline="") as f: f.write(helper_bat(root, exe, kind))
            with open(os.path.join(root, PLAY_NAME), "w", newline="") as f: f.write(play_bat(root, exe, kind))
    finally:
        with open(manifest_path(root), "w", encoding="utf-8") as f: json.dump(man, f, indent=1)
    progress(1.0, "Done")
    say("")
    if not helper:
        say("DONE (without the KEEP helper). Start the game. KEEP saves your fish; the release animation will not play. Run the installer again to add the helper later.")
    else:
        if use_launcher:
            say("DONE. Start the game the way you always do, from your normal VODKA launcher. A few seconds after the game loads, the startup plugin (plugins\\fr-keep-launcher.asi) starts the KEEP helper in the background, so the KEEP cinematic works without anything else. Nothing needs starting by hand.")
            say("'Fishing Reimagined - Play.bat' and 'Fishing Reimagined - Start KEEP helper.bat' are still in your VODKA folder as optional extras. Only one helper ever runs.")
        else:
            say("DONE. Next: EITHER double-click 'Fishing Reimagined - Play.bat' in your VODKA folder (starts the helper in the background, then your game program), OR double-click 'Fishing Reimagined - Start KEEP helper.bat' and then start the game yourself as usual. Do one of them each time before you play.")
        say({"new": "The helper runs without Python, without a window, and closes when the game closes. Its log: FishingReimagined_install\\keep_helper.log.",
             "v1": "NOTE: this package has the older console build of the helper (a minimized window that you close yourself). The windowless build was not included: see BUILD_WINDOWS_EXES.txt.",
             "py": "The helper needs Python 3 (https://www.python.org/downloads/, tick 'Add python.exe to PATH'); it runs without a window."}[kind])
    say("Check vise.log for:  loaded plugin 'weight-tap.asi'  and  [Fishing Reimagined v1.0.0].")

# ---------------------------------------------------------------- uninstall
def uninstall(root, yes):
    if game_running(): raise Stop("the game is running. Close it completely, then run uninstall again.")
    man = load_manifest_any(root)
    if man is None: raise Stop("no install record found in this folder (FishingReimagined_install\\manifest.json): nothing to uninstall.")
    if not yes and input("Remove Fishing Reimagined v1.0.0 from %s? Your saved fish are kept. Type Y and Enter: " % root).strip().lower() != "y": raise Stop("cancelled; nothing was changed")
    progress(0.10, "Stopping the KEEP helper")
    stop_helper()
    for n in migrate_old_install(root): say(n)
    man = load_manifest(root) or man
    bdir = man["backup"]; removed = restored = 0
    # Only files this installer put there are removed, and only if they are still exactly what it put there.
    # Files that already existed identical to ours (man["kept"]) are not ours and are never touched.
    edited = []
    for rel in man.get("files", []) + man.get("replaced", []):
        dst = os.path.join(root, rel)
        if not os.path.isfile(dst): continue
        want = man.get("hashes", {}).get(rel)
        if want is not None and sha_file(dst) != want: edited.append(rel); continue
        os.remove(dst); removed += 1
    progress(0.50, "Restoring your earlier files")
    for rel in edited: say("Left in place (you changed it after install): " + rel)
    # put back what was there before the first install (the oldest backup that holds the file)
    backups = sorted(d for d in os.listdir(state_dir(root)) if d.startswith("backup_"))
    for rel in man.get("replaced", []):
        if rel in edited: continue
        for d in backups:
            bk = os.path.join(state_dir(root), d, rel)
            if os.path.isfile(bk):
                os.makedirs(os.path.dirname(os.path.join(root, rel)), exist_ok=True); shutil.copyfile(bk, os.path.join(root, rel)); restored += 1; break
    prof = os.path.join(root, "profiles", PROFILE)
    if man.get("profile_patched"):
        raw = open(prof, "rb").read(); bom, body = split_bom(raw); out = unpatch_text(body.decode("utf-8"))
        if out is None: say("The profile was edited by hand since install, so its weight hooks were left in place.")
        else:
            with open(prof + ".fbtmp", "wb") as f: f.write(bom + out.encode("utf-8"))
            os.replace(prof + ".fbtmp", prof); say("Profile: the two weight hooks were removed.")
    progress(0.85, "Removing the launchers and helper")
    if LAUNCHER_PLUGIN in edited or LAUNCHER_PLUGIN in man.get("replaced", []):    # changed by hand (left, said above) or an earlier file of that name was put back: only the consent goes
        try: os.path.isfile(consent_path(root)) and os.remove(consent_path(root))
        except OSError: pass
    elif remove_launcher(root): say("Removed the KEEP helper startup plugin and its consent file.")
    bat = os.path.join(root, BAT_NAME)
    if os.path.isfile(bat): os.remove(bat)
    if os.path.isfile(os.path.join(root, PLAY_NAME)): os.remove(os.path.join(root, PLAY_NAME))
    for hn in ("keep_release_helper.py", "keep_release_helper.exe", "FishingReimagined_KeepHelper.exe"):
        remove_helper_file(os.path.join(state_dir(root), hn))
    os.replace(manifest_path(root), os.path.join(state_dir(root), "manifest_uninstalled_" + stamp() + ".json"))
    say("Removed %d files, restored %d earlier files, left %d pre-existing identical files alone. Backups stay in %s." % (removed, restored, len(man.get("kept", [])), state_dir(root)))
    say("To also delete the backups, delete that folder. Saved fish are untouched.")
    progress(1.0, "Done")

def status(root):
    man = load_manifest(root)
    say("VODKA folder: " + root)
    say("Installed by this installer: " + ("yes (v%s)" % man["version"] if man else "no"))
    if old_install_present(root): say("Note: an install made under the development name (%s) is here; Install or Uninstall will move it to %s without losing anything." % (OLD_STATE_DIR, STATE_DIR))
    for rel in (os.path.join("scripts", SCRIPT_NAME), PLUGIN, BAT_NAME):
        say("  %-60s %s" % (rel, "present" if os.path.isfile(os.path.join(root, rel)) else "MISSING"))
    t = open(os.path.join(root, "profiles", PROFILE), "rb").read().decode("utf-8-sig")
    say("  profile weight hooks: " + {"ours": "present", "absent": "MISSING", "other": "different native_watch entry"}[profile_state(t)])

def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("cmd", nargs="?", choices=("install", "uninstall", "status"))
    ap.add_argument("--root"); ap.add_argument("--exe"); ap.add_argument("--yes", action="store_true")
    ap.add_argument("--no-helper", action="store_true", help="install without the KEEP helper (KEEP saves fish but the release animation does not play)")
    a = ap.parse_args(argv)
    menu = a.cmd is None
    if menu:   # started by double-clicking the exe
        say("Fishing Reimagined v1.0.0\n  1 = Install\n  2 = Uninstall\n  3 = Status")
        try: a.cmd = {"1": "install", "2": "uninstall", "3": "status"}.get(input("Type 1, 2 or 3 and press Enter: ").strip())
        except EOFError: a.cmd = None
        if a.cmd is None: say("NOT DONE: nothing chosen."); return 1
    try:
        root = find_root(a.root, a.yes)
        if a.cmd == "install":
            exe = a.exe or os.path.join(root, GAME_EXE)
            if not os.path.isfile(exe) and not a.yes:
                say("%s was not found in that folder. Paste the full path of the game exe (the program you start the game with)." % GAME_EXE)
                exe = input("> ").strip().strip('"')
            if not os.path.isfile(exe) and not a.yes: raise Stop("that exe does not exist; nothing was changed")
            install(root, exe, a.yes, helper=not a.no_helper)
        elif a.cmd == "uninstall": uninstall(root, a.yes)
        else: status(root)
    except Stop as e:
        say("NOT DONE: %s" % e); return 1
    except (OSError, ValueError) as e:
        say("NOT DONE: %s (nothing else was changed after this point; see FishingReimagined_install if it was partway)" % e); return 1
    return 0

if __name__ == "__main__":
    rc = main()
    if len(sys.argv) == 1:   # double-clicked: keep the window open so the result can be read
        try: input("\nPress Enter to close this window.")
        except EOFError: pass
    sys.exit(rc)
