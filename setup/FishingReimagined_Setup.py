#!/usr/bin/env python3
"""Fishing Reimagined v1.0.0 - graphical setup, by LikesMod.   Reel In. Cash Out.

A windowed front end for the tested installer in install.py (it does ALL the work: checksum checks, backups, migration, hook
verification, uninstall). This file only adds the screens, the detection / compatibility report, an optional desktop shortcut and
a Launch Game button. Built as FishingReimagined_Setup.exe (PyInstaller --windowed): no console window, no Python needed.
The command-line installer (install.py / INSTALL.bat) still works and is the developer fallback.

Options:  --root "<VODKA folder>"   preselect a folder        --action install|repair|uninstall   preselect an action
          --no-update-check   do not look for updates when the window opens (also: environment FR_NO_UPDATE_CHECK=1)

After an install, a copy of this program is kept in the install folder (FishingReimagined_install\\FishingReimagined_Launcher.exe) so the optional
desktop shortcut can open the launcher later: Launch Game, Check for updates, Repair / Reinstall and Uninstall work without the original zip.
"""
import json, os, queue, shutil, subprocess, sys, threading, time, traceback

if not getattr(sys, "frozen", False):
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import install as B                                    # the tested backend
import fr_update as fru                                # update checks and verified downloads (GitHub Releases)

VERSION = B.package_version()
TITLE = "Fishing Reimagined"
TAGLINE = "Reel In. Cash Out."
CREATOR = "LikesMod"
SETUP_LOG = os.path.join(os.environ.get("TEMP") or os.path.expanduser("~"), "FishingReimagined_setup.log")
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)

# Palette taken from the in-game inventory UI (scripts/fishing_ui art and the colour tables in the inventory script):
#   panel {16,20,27} (#10141b), border gradient orange #fd9650 > pink #e74372 > cyan #47c5d7, selected row {87,35,58} (#57233a),
#   pink {238,71,120}, cyan {43,231,244}, orange {255,166,90}, gold {255,208,90}, money green {52,238,106}, muted {196,196,204}.
BG, PANEL, PANEL2, INPUT, LINE = "#0b0d11", "#12151c", "#1a1e27", "#0e1117", "#2a2f3b"
PINK, ORANGE, CYAN, GOLD, GREEN = "#ee4778", "#ffa65a", "#2be7f4", "#ffd05a", "#34ee6a"
TEXT, MUTED, DIM, ERR = "#f5f5f7", "#c4c4cc", "#8c8f9c", "#ff5c5c"
SELECTED = "#57233a"
BORDER_STOPS = ((0.0, "#fd9650"), (0.5, "#e74372"), (1.0, "#47c5d7"))      # the inventory panel outline, left to right
HOT_STOPS = ((0.0, "#e0346b"), (1.0, "#f4673f"))                           # primary button: pink to orange
FONT = "Segoe UI"


def _rgb(c):
    return int(c[1:3], 16), int(c[3:5], 16), int(c[5:7], 16)


def mix(stops, t):
    """Colour at position t (0..1) along a list of (position, '#rrggbb') stops."""
    if isinstance(stops, str): return stops
    t = min(1.0, max(0.0, t))
    for (p0, c0), (p1, c1) in zip(stops, stops[1:]):
        if t <= p1:
            f = 0.0 if p1 == p0 else (t - p0) / (p1 - p0); a, b = _rgb(c0), _rgb(c1)
            return "#%02x%02x%02x" % tuple(int(round(x + (y - x) * f)) for x, y in zip(a, b))
    return stops[-1][1]


def blend(c0, c1, f):
    a, b = _rgb(c0), _rgb(c1)
    return "#%02x%02x%02x" % tuple(int(round(x + (y - x) * f)) for x, y in zip(a, b))


def round_points(w, h, r, step=6):
    """Outline of a rounded rectangle (0,0)-(w,h) as a flat point list; long edges are split so a gradient can follow them."""
    import math
    pts = []
    def edge(x0, y0, x1, y1):
        n = max(1, int(math.hypot(x1 - x0, y1 - y0) // step))
        for i in range(n): pts.extend((x0 + (x1 - x0) * i / n, y0 + (y1 - y0) * i / n))
    def arc(cx, cy, a0):
        for i in range(7):
            a = math.radians(a0 + 90 * i / 6.0); pts.extend((cx + r * math.cos(a), cy + r * math.sin(a)))
    edge(r, 0, w - r, 0); arc(w - r, r, -90); edge(w, r, w, h - r); arc(w - r, h - r, 0)
    edge(w - r, h, r, h); arc(r, h - r, 90); edge(0, h - r, 0, r); arc(r, r, 180)
    return pts


# =============================================================================================================== logic (no GUI)
def log_file(msg):
    try:
        with open(SETUP_LOG, "a", encoding="utf-8") as f: f.write("%s  %s\n" % (time.strftime("%Y-%m-%d %H:%M:%S"), msg))
    except OSError:
        pass

def fixed_drive_roots():
    if os.name != "nt": return []
    try:
        import ctypes
        mask = ctypes.windll.kernel32.GetLogicalDrives(); out = []
        for i in range(26):
            if mask & (1 << i):
                d = "%s:\\" % chr(65 + i)
                if ctypes.windll.kernel32.GetDriveTypeW(d) == 3: out.append(d)       # DRIVE_FIXED
        return out
    except Exception:
        return []

def detect_vodka():
    """Read-only search: next to the setup program, the usual user folders, and one level below each fixed drive."""
    found = []
    def add(p):
        if p and B.looks_like_root(p):
            p = os.path.abspath(p)
            if p not in found: found.append(p)
    for p in (os.path.dirname(B.HERE), B.HERE, os.getcwd()): add(p)
    for p in B.find_candidates(): add(p)
    for d in fixed_drive_roots():
        try:
            for n in sorted(os.listdir(d)): add(os.path.join(d, n))
        except OSError:
            pass
    return found

def inspect(root, exe=None):
    """Compatibility / state report for `root`. Returns a dict: items [(level, label, detail)], ok_install, ok_uninstall, state, exe, kind."""
    items = []; r = {"items": items, "ok_install": False, "ok_uninstall": False, "state": "none", "exe": None, "kind": B.helper_kind()}
    if not root or not os.path.isdir(root):
        items.append(("error", "VODKA folder", "Choose the folder that contains vodka.exe, plugins and profiles.")); return r
    if not B.looks_like_root(root):
        items.append(("error", "VODKA folder", "This is not a VODKA folder: it must contain profiles\\%s and plugins\\ (VISE creates both on its first start)." % B.PROFILE)); return r
    items.append(("ok", "VODKA folder", root))
    blocking = False
    # VISE
    if os.path.isfile(os.path.join(root, "plugins", "vise-luau.asi")): items.append(("ok", "VISE Luau scripting plugin", "plugins\\vise-luau.asi found"))
    else: items.append(("error", "VISE Luau scripting plugin", "plugins\\vise-luau.asi is missing. Install VISE (with its Luau plugin) and start the game once first.")); blocking = True
    # game build / profile hooks
    try:
        raw = open(os.path.join(root, "profiles", B.PROFILE), "rb").read(); body = B.split_bom(raw)[1].decode("utf-8"); prof = json.loads(body)
        build = str(prof.get("build", "1.0.2.1"))
        st = B.profile_state(body)
        if build != "1.0.2.1": items.append(("error", "Game build 1.0.2.1", "The profile says build %s. The weight hooks are for 1.0.2.1 only." % build)); blocking = True
        elif st == "other": items.append(("error", "Game build 1.0.2.1", "The profile already has a different native_watch entry (%s). It will not be changed." % B.hook_check(body)[1])); blocking = True
        elif st == "ours": items.append(("ok", "Game build 1.0.2.1", "profile found; the two weight hooks are present and verified"))
        else: items.append(("ok", "Game build 1.0.2.1", "profile found; the two weight hooks will be added (backup first)"))
    except (OSError, ValueError) as e:
        items.append(("error", "Game build 1.0.2.1", "profiles\\%s could not be read (%s)." % (B.PROFILE, e))); blocking = True
    # overlay
    try:
        t = open(os.path.join(root, "vise.ini"), encoding="utf-8", errors="replace").read().replace(" ", "").lower()
        if "enable_overlay=false" in t: items.append(("warn", "VISE overlay", "vise.ini has enable_overlay = false: the inventory and cards will not show until you set it to true."))
        elif "enable_overlay=true" in t: items.append(("ok", "VISE overlay", "enable_overlay = true"))
        else: items.append(("warn", "VISE overlay", "vise.ini does not say enable_overlay = true; add it if no cards appear in game."))
    except OSError:
        items.append(("warn", "VISE overlay", "vise.ini not found: the overlay setting could not be checked."))
    # game program
    gexe = exe or os.path.join(root, B.GAME_EXE)
    r["exe"] = gexe if os.path.isfile(gexe) else None
    if r["exe"]: items.append(("ok", "Game program", os.path.basename(gexe)))
    else: items.append(("error", "Game program", "%s was not found in this folder. Use Locate to pick the program you start the game with." % B.GAME_EXE)); blocking = True
    # game running
    running = B.game_running()
    if running: items.append(("error", "Game closed", "The game is running. Close it completely first.")); blocking = True
    else: items.append(("ok", "Game closed", "the game is not running"))
    # package
    try:
        files = B.payload_files(); extra = [x for x in (B.NEW_HELPER_EXE, B.HELPER_EXE, B.LAUNCHER_PLUGIN) if os.path.isfile(os.path.join(B.HERE, x))]
        B.verify_package(files + extra)
        items.append(("ok", "Package files", "%d files verified against SHA256SUMS.txt" % (len(files) + len(extra))))
        pkg_ok = True
    except B.Stop as e:
        items.append(("error", "Package files", str(e))); pkg_ok = False
    r["kind"] = B.helper_kind()
    # existing install
    if B.load_manifest(root) is not None: r["state"] = "installed"; items.append(("info", "Existing install", "Fishing Reimagined is already installed here (Repair / Reinstall or Uninstall)."))
    elif B.old_install_present(root): r["state"] = "migrate"; items.append(("info", "Existing install", "An install from a development build was found; it will be moved to the new names, with all backups kept."))
    r["ok_install"] = (not blocking) and pkg_ok
    r["ok_uninstall"] = r["state"] in ("installed", "migrate") and not running
    return r

def disclosure_items():
    """The backend's helper disclosure as [(label, text)] paragraphs (its hard line breaks are joined)."""
    import re
    items = []
    for line in B.HELPER_DISCLOSURE.split("\n")[1:]:
        m = re.match(r"^\s*(Why|What it does not do|What it does|When it runs|Where it writes|Without it):\s*(.*)$", line)
        if m: items.append([m.group(1), m.group(2).strip()])
        elif items and line.strip(): items[-1][1] += " " + line.strip()
    return [(a, b) for a, b in items]

def friendly_error(e):
    if isinstance(e, PermissionError):
        return ("Windows did not allow Setup to write there (%s). Choose a VODKA folder that your own account can change, "
                "or move it out of Program Files, and try again. Nothing else was changed after this point." % e)
    if isinstance(e, B.Stop):
        m = str(e).replace(", then run the installer again.", ".").replace(", then run uninstall again.", ".").replace("run the installer again", "try again")
        return m[:1].upper() + m[1:]
    if isinstance(e, (OSError, ValueError)): return "%s. Nothing else was changed after this point; the backups made so far are in FishingReimagined_install." % e
    return "Unexpected problem: %s" % e

def desktop_dir():
    if os.name == "nt":
        try:
            import ctypes
            buf = ctypes.create_unicode_buffer(520)
            if ctypes.windll.shell32.SHGetFolderPathW(None, 0x10, None, 0, buf) == 0 and buf.value: return buf.value     # CSIDL_DESKTOPDIRECTORY
        except Exception:
            pass
    return os.path.join(os.path.expanduser("~"), "Desktop")

def helper_command(root, exe):
    """(command list, minimized) for the helper that is installed in root, or None."""
    sd = B.state_dir(root)
    new = os.path.join(sd, "FishingReimagined_KeepHelper.exe"); v1 = os.path.join(sd, "keep_release_helper.exe"); py = os.path.join(sd, "keep_release_helper.py")
    args = ["--vodka", root, "--exe", exe]
    if os.path.isfile(new): return [new] + args, False
    if os.path.isfile(v1): return [v1] + args, True
    if os.path.isfile(py):
        w = shutil.which("pythonw") or shutil.which("pyw")
        if w: return ([w, py] if "pythonw" in os.path.basename(w).lower() else [w, "-3", py]) + args, False
    return None

def helper_installed(root): return os.path.isfile(os.path.join(root, B.BAT_NAME))

def make_shortcut(root, exe, with_helper):
    """Desktop shortcut that starts the game (through Play.bat, minimized, when the helper is installed). Returns (path, how)."""
    target = os.path.join(root, B.PLAY_NAME) if with_helper and os.path.isfile(os.path.join(root, B.PLAY_NAME)) else exe
    return _shortcut("Fishing Reimagined", target, root, exe, "Fishing Reimagined - " + TAGLINE, 7)

def make_launcher_shortcut(root, launcher):
    """Desktop shortcut that opens the launcher (Launch Game, Check for updates, Repair, Uninstall). Returns (path, how)."""
    return _shortcut("Fishing Reimagined Launcher", launcher, os.path.dirname(launcher), launcher, "Fishing Reimagined Launcher - " + TAGLINE, 1)

def _shortcut(name, target, workdir, icon, desc, style):
    d = desktop_dir(); os.makedirs(d, exist_ok=True)
    if os.name == "nt":
        lnk = os.path.join(d, name + ".lnk")
        q = lambda s: "'" + s.replace("'", "''") + "'"
        ps = ("$s=(New-Object -ComObject WScript.Shell).CreateShortcut(%s);$s.TargetPath=%s;$s.WorkingDirectory=%s;"
              "$s.Description=%s;$s.WindowStyle=%d;$s.IconLocation=%s;$s.Save()") % (q(lnk), q(target), q(workdir), q(desc), style, q(icon + ",0"))
        try:
            subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-Command", ps],
                           capture_output=True, timeout=40, creationflags=NO_WINDOW, check=True)
            if os.path.isfile(lnk): return lnk, "shortcut"
        except Exception as e:
            log_file("shortcut via Windows scripting failed: %s" % e)
    url = os.path.join(d, name + ".url")
    with open(url, "w", encoding="utf-8", newline="") as f:
        f.write("[InternetShortcut]\r\nURL=file:///%s\r\nIconFile=%s\r\nIconIndex=0\r\n" % (target.replace("\\", "/"), icon))
    return url, "internet shortcut"

LAUNCHER_NAME = "FishingReimagined_Launcher.exe"
PAYLOAD_CACHE = "payload_current"
def installed_version(root):
    try:
        m = B.load_manifest(root) if root and os.path.isdir(root) else None
    except (OSError, ValueError):
        m = None
    return str(m.get("version")) if m and m.get("version") else None

def cached_package(root):
    """The newest verified package this install already has on disk (left by an update), when it is newer than the one inside this program; else None.
    It lets Repair / Reinstall from the launcher put back the UPDATED files without the zip and without going back to an older version."""
    d = os.path.join(B.state_dir(root), PAYLOAD_CACHE)
    try:
        if os.path.isfile(os.path.join(d, "SHA256SUMS.txt")) and fru.newer(open(os.path.join(d, "VERSION.txt"), encoding="utf-8").read().strip(), B.package_version(B.BUNDLED)): return d
    except OSError:
        pass
    return None

def keep_launcher(root):
    """Keeps a copy of this program in the install folder (frozen exe only). Returns its path, or None."""
    if not getattr(sys, "frozen", False): return None
    dst = os.path.join(B.state_dir(root), LAUNCHER_NAME)
    try:
        if os.path.abspath(sys.executable).lower() == os.path.abspath(dst).lower(): return dst
        tmp = dst + ".new"; shutil.copyfile(sys.executable, tmp)
        try: os.replace(tmp, dst)
        except OSError:
            os.replace(dst, dst + ".old"); os.replace(tmp, dst)          # a running launcher cannot be overwritten, but it can be renamed
        return dst
    except OSError as e:
        log_file("could not keep a copy of the launcher: %s" % e); return None

def drop_launcher(root, log=lambda m: None):
    d = B.state_dir(root)
    for n in (LAUNCHER_NAME, LAUNCHER_NAME + ".old", LAUNCHER_NAME + ".new"):
        p = os.path.join(d, n)
        if os.path.isfile(p):
            try: os.remove(p)
            except OSError:
                try: os.replace(p, p + ".old"); log("The launcher copy is in use; it was renamed and can be deleted from FishingReimagined_install once this window is closed.")
                except OSError: pass
    shutil.rmtree(os.path.join(d, PAYLOAD_CACHE), ignore_errors=True)

def remove_shortcut(path):
    try:
        if path and os.path.isfile(path) and path.lower().endswith((".lnk", ".url")) and os.path.basename(path).startswith("Fishing Reimagined"):
            os.remove(path); return True
    except OSError:
        pass
    return False

def launch_game(root, exe):
    """Starts the KEEP helper (if installed) and then the game program. Returns a status string."""
    msg = []
    hc = helper_command(root, exe) if helper_installed(root) else None
    if hc:
        cmd, minimized = hc
        si = None
        if minimized and os.name == "nt":
            si = subprocess.STARTUPINFO(); si.dwFlags |= 1; si.wShowWindow = 7        # STARTF_USESHOWWINDOW, SW_SHOWMINNOACTIVE
        subprocess.Popen(cmd, cwd=root, startupinfo=si, creationflags=0 if minimized else NO_WINDOW, close_fds=True)
        msg.append("KEEP helper started in the background.")
    try:
        try: os.startfile(exe, cwd=root)                 # Python 3.10+; ShellExecute also handles programs that ask for elevation
        except TypeError:
            os.chdir(root); os.startfile(exe)
    except AttributeError:                               # not Windows (tests)
        subprocess.Popen([exe], cwd=root)
    msg.append("Game started.")
    return " ".join(msg)

def run_action(action, root, exe, helper, want_shortcut, log, progress, info=None, want_launcher_shortcut=False):
    """Runs install / repair / update / uninstall through the backend. Returns a result dict (never raises).
    update: info is the fr_update.Info of the release; its package is downloaded, verified (published SHA-256, then SHA256SUMS.txt) and installed by the same backend."""
    B.say = lambda m="": (log(m), log_file(m)); B.progress = progress
    res = {"ok": False, "action": action, "root": root, "error": None, "notes": [], "shortcut": None, "launcher_shortcut": None}
    log_file("---- %s | %s | helper=%s shortcut=%s launcher_shortcut=%s" % (action, root, helper, want_shortcut, want_launcher_shortcut))
    work = None
    try:
        prev = B.load_manifest_any(root) or {}
        if action == "update":
            if info is None or not info.can_install: raise B.Stop("there is no verified update package to install")
            if B.game_running(): raise B.Stop("the game is running. Close it completely, then update. Nothing was changed.")
            helper = helper_installed(root)
            work = fru.make_work_dir()
            log("Downloading Fishing Reimagined %s from GitHub (nothing is changed until it is verified)." % info.latest)
            last = [0.0]
            def dl(n, total):
                f = (n / float(total)) if total else 0.0
                if f - last[0] >= 0.02 or f >= 1.0: last[0] = f; progress(0.02 + 0.18 * f, "Downloading %d%%" % int(f * 100))
            try: pkg = fru.prepare(info, work, dl)
            except fru.UpdateError as e: raise B.Stop(str(e))
            log("Verified: the download matches its published SHA-256 checksum and says it is version %s." % info.latest)
            B.set_package_root(pkg)
        elif action in ("install", "repair"):
            cp = cached_package(root) if action == "repair" else None
            if cp:
                B.set_package_root(cp); log("Using the newer package already stored with this install (version %s)." % B.package_version())
        if action in ("install", "repair", "update"):
            B.install(root, exe, True, helper=bool(helper))
            res["helper"] = bool(helper); res["version"] = B.package_version()
            if action == "update":                                     # keep the verified package: Repair from the launcher must not go back to an older version
                try:
                    dst = os.path.join(B.state_dir(root), PAYLOAD_CACHE); shutil.rmtree(dst + ".tmp", ignore_errors=True)
                    shutil.copytree(B.PKG, dst + ".tmp"); shutil.rmtree(dst, ignore_errors=True); os.replace(dst + ".tmp", dst)
                except OSError as e: log_file("could not store the update package: %s" % e)
            B.set_package_root(None)
            m = B.load_manifest(root) or {}
            sc = prev.get("shortcut"); lsc = prev.get("launcher_shortcut")
            if action == "update":
                want_shortcut = bool(sc); want_launcher_shortcut = bool(lsc)       # an update never adds or removes shortcuts
            launcher = keep_launcher(root)
            if launcher: m["launcher"] = launcher
            if want_shortcut:
                path, how = make_shortcut(root, exe, bool(helper)); res["shortcut"] = path; m["shortcut"] = path
                log("Desktop shortcut (starts the game) created: " + path)
            elif sc and remove_shortcut(sc): log("Removed the earlier desktop shortcut."); m.pop("shortcut", None)
            if want_launcher_shortcut and launcher:
                path, how = make_launcher_shortcut(root, launcher); res["launcher_shortcut"] = path; m["launcher_shortcut"] = path
                log("Desktop shortcut (opens the launcher) created: " + path)
            elif lsc and not want_launcher_shortcut and remove_shortcut(lsc): log("Removed the earlier launcher shortcut."); m.pop("launcher_shortcut", None)
            elif want_launcher_shortcut and not launcher: res["notes"].append("The launcher shortcut needs the Setup program (.exe); it was not created from a script.")
            with open(B.manifest_path(root), "w", encoding="utf-8") as f: json.dump(m, f, indent=1)
            res["backup"] = m.get("backup")
        else:
            sc = prev.get("shortcut"); lsc = prev.get("launcher_shortcut")
            B.uninstall(root, True)
            for p_ in (sc, lsc):
                if p_ and remove_shortcut(p_): log("Removed the desktop shortcut.")
            drop_launcher(root, log)
        res["ok"] = True
    except B.Stop as e:
        res["error"] = friendly_error(e)
    except (OSError, ValueError) as e:
        res["error"] = friendly_error(e); log_file(traceback.format_exc())
    except Exception as e:
        res["error"] = friendly_error(e); log_file(traceback.format_exc())
    finally:
        B.set_package_root(None)
        if work: fru.cleanup(work)
    if res["error"]: log_file("ERROR: " + res["error"])
    return res


# =============================================================================================================== GUI
def build_app(argv=None):
    import tkinter as tk
    from tkinter import filedialog, messagebox

    class _Scale:
        """Pixel sizes for images and shapes follow the display scaling Tk reports (fonts are in points and scale by themselves)."""
        k = 1.0
    def u(n): return max(1, int(round(n * _Scale.k)))

    def grad_image(win, w, h, stops, r=0, bg=BG, vertical=False, edge=None):
        """A pure-Tk gradient (no extra libraries): w x h pixels, optional rounded corners drawn against bg, optional 1px edge colour."""
        import math
        img = tk.PhotoImage(master=win, width=w, height=h)
        cols = [mix(stops, x / float(w - 1 or 1)) for x in range(w)] if not vertical else None
        for y in range(h):
            row = [mix(stops, y / float(h - 1 or 1))] * w if vertical else list(cols)
            if edge and (y == 0 or y == h - 1): row = [edge] * w
            elif edge: row[0] = row[-1] = edge
            if r:
                dy = (r - y - 0.5) if y < r else ((y - (h - r) + 0.5) if y >= h - r else 0)
                if dy > 0:
                    inset = r - math.sqrt(max(0.0, r * r - dy * dy))
                    for x in range(int(inset) + 2):
                        cov = min(1.0, max(0.0, (x + 1) - inset))
                        if x < w: row[x] = blend(bg, row[x], cov)
                        if w - 1 - x >= 0: row[w - 1 - x] = blend(bg, row[w - 1 - x], cov)
            img.put("{" + " ".join(row) + "}", to=(0, y))
        return img

    class Btn(tk.Label):
        """Rounded button. Primary = the pink-to-orange of the inventory banner, ghost = dark with a thin outline, danger = deeper red."""
        _cache = {}
        def __init__(self, parent, text, command, kind="primary", width=14):
            super().__init__(parent, text=text, font=(FONT, 10, "bold"), compound="center", bd=0, bg=BG, cursor="hand2")
            self.cmd, self.kind, self.enabled, self._hover = command, kind, True, False
            import tkinter.font as tkfont
            self._bw = max(u(int(width * 8.4) + 18), tkfont.Font(font=(FONT, 10, "bold")).measure(text) + u(40)); self._bh = u(36)
            self.bind("<Button-1>", lambda e: self.enabled and self.cmd()); self.bind("<Enter>", lambda e: self._paint(True)); self.bind("<Leave>", lambda e: self._paint(False))
            self._paint(False)
        def _look(self, hover):
            k = self.kind
            if not self.enabled: return grad_image(self.winfo_toplevel(), self._bw, self._bh, "#1b1f28", r=u(9), edge="#232833"), DIM
            if k == "primary":
                st = HOT_STOPS if not hover else ((0.0, "#f2437c"), (1.0, "#ff7a4a")); return grad_image(self.winfo_toplevel(), self._bw, self._bh, st, r=u(9)), "#ffffff"
            if k == "danger":
                st = ((0.0, "#b8274a"), (1.0, "#d8503a")) if not hover else ((0.0, "#cf3358"), (1.0, "#ee6246")); return grad_image(self.winfo_toplevel(), self._bw, self._bh, st, r=u(9)), "#ffffff"
            return grad_image(self.winfo_toplevel(), self._bw, self._bh, "#232833" if hover else PANEL2, r=u(9), edge=(CYAN if hover else "#353b49")), TEXT
        def _paint(self, hover):
            key = (id(self.tk), self.kind, self.enabled, hover, self._bw, self._bh)
            hit = Btn._cache.get(key)
            if hit is None: hit = Btn._cache[key] = self._look(hover)
            self._img = hit[0]; self.configure(image=hit[0], fg=hit[1], activeforeground=hit[1], bg=BG, activebackground=BG, cursor="hand2" if self.enabled else "arrow")
        def set_enabled(self, on): self.enabled = bool(on); self._paint(False)
        def set_text(self, t): self.configure(text=t)

    class RPanel(tk.Canvas):
        """A rounded panel with a thin outline (a flat colour or the orange > pink > cyan gradient of the inventory panels).
        Put widgets in .inner; the panel is as tall as its content."""
        def __init__(self, parent, fill=PANEL, border=BORDER_STOPS, radius=10, outer=BG):
            super().__init__(parent, bg=outer, highlightthickness=0, bd=0, height=u(20))
            self.fill, self.border, self.rad = fill, border, u(radius)
            self.pad = int(0.3 * self.rad) + 2; self.minh = 0          # keeps the content's square corners inside the rounded outline
            self.inner = tk.Frame(self, bg=fill); self._win = self.create_window(self.pad, self.pad, window=self.inner, anchor="nw")
            self._wd = 0
            self.bind("<Configure>", self._on_cfg); self.inner.bind("<Configure>", self._on_inner)
        def style(self, fill=None, border=None):
            if fill is not None: self.fill = fill; self.inner.configure(bg=fill)
            if border is not None: self.border = border
            self._draw()
        def _on_cfg(self, e):
            self._wd = e.width; self.itemconfigure(self._win, width=max(1, e.width - 2 * self.pad)); self._fit(); self._draw()
        def _on_inner(self, e): self._fit()
        def _fit(self):
            h = max(self.inner.winfo_reqheight() + 2 * self.pad, self.minh)
            if int(self.cget("height")) != h: self.configure(height=h)
        def _draw(self):
            self.delete("shape")
            w, h = self._wd, int(self.cget("height"))
            if w < 8 or h < 8: return
            pts = round_points(w - 1, h - 1, self.rad)
            self.create_polygon(pts, fill=self.fill, outline="", tags="shape")
            n = len(pts) // 2
            for i in range(n):
                x0, y0, x1, y1 = pts[2 * i], pts[2 * i + 1], pts[(2 * i + 2) % len(pts)], pts[(2 * i + 3) % len(pts)]
                self.create_line(x0, y0, x1, y1, fill=mix(self.border, ((x0 + x1) / 2.0) / float(w - 1)), tags="shape")
            self.tag_lower("shape")

    class Card(RPanel):
        """A selectable option card."""
        def __init__(self, parent, title, desc, on_click, wrap=210):
            super().__init__(parent, fill=PANEL, border=LINE, radius=10)
            self.on_click, self.enabled, self.selected = on_click, True, False
            self.t = tk.Label(self.inner, text=title, font=(FONT, 11, "bold"), bg=PANEL, fg=TEXT, anchor="w", justify="left"); self.t.pack(fill="x", padx=14, pady=(10, 2))
            self.d = tk.Label(self.inner, text=desc, font=(FONT, 9), bg=PANEL, fg=MUTED, anchor="nw", justify="left", wraplength=wrap); self.d.pack(fill="both", expand=True, padx=14, pady=(0, 10))
            for w in (self, self.inner, self.t, self.d): w.bind("<Button-1>", lambda e: self.enabled and self.on_click(self))
            self.inner.bind("<Configure>", lambda e: self.fit_wrap(), add="+")
            self.refresh()
        def fit_wrap(self):
            """Wrap the texts to the card's real inner width (a fixed wrap width was a few pixels wider than the card and clipped the last letters)."""
            avail = self.winfo_width() - 2 * self.pad - 2 * 14 - 6
            if avail > 60:
                for lab in (self.t, self.d):
                    if int(lab.cget("wraplength")) != avail: lab.configure(wraplength=avail)
        def refresh(self):
            if not self.enabled: bg, bd, fg, mf = BG, "#1c2029", "#4d515e", "#3d414c"
            elif self.selected: bg, bd, fg, mf = SELECTED, ((0.0, "#ff8a4c"), (1.0, PINK)), TEXT, "#e3c9d3"
            else: bg, bd, fg, mf = PANEL, "#303644", TEXT, MUTED
            self.style(fill=bg, border=bd); self.t.configure(bg=bg, fg=fg); self.d.configure(bg=bg, fg=mf)
            for w in (self, self.inner, self.t, self.d): w.configure(cursor="hand2" if self.enabled else "arrow")
        def set(self, selected=None, enabled=None):
            if selected is not None: self.selected = selected
            if enabled is not None: self.enabled = enabled
            self.refresh()

    class App:
        def __init__(self, argv):
            opts = {}
            a = list(argv or [])
            while a:
                k = a.pop(0)
                if k in ("--root", "--action") and a: opts[k[2:]] = a.pop(0)
                elif k == "--no-update-check": opts["no_update_check"] = True
            self.q = queue.Queue(); self.busy = False; self.result = None; self.page = None
            self.root_path = ""; self.exe_path = None; self.report = None; self.how = ""; self.found = []
            self.action = opts.get("action"); self.helper_choice = None; self.shortcut_on = False; self.launcher_sc_on = False
            self.upd = None; self.upd_checking = False; self.notice_dismissed = False; self.auto_check = not (opts.get("no_update_check") or os.environ.get("FR_NO_UPDATE_CHECK"))
            self.win = tk.Tk(); w = self.win
            _Scale.k = max(1.0, float(w.tk.call("tk", "scaling")) / 1.3333333)
            w.title("%s %s - Setup" % (TITLE, VERSION)); w.configure(bg=BG); w.resizable(False, False)
            W, H = u(860), u(700); self.W = W
            w.geometry("%dx%d+%d+%d" % (W, H, max(0, (w.winfo_screenwidth() - W) // 2), max(0, (w.winfo_screenheight() - H) // 3)))
            try:
                ico = os.path.join(getattr(sys, "_MEIPASS", os.path.dirname(os.path.abspath(__file__))), "FishingReimagined_Setup.ico")
                if os.path.isfile(ico): w.iconbitmap(default=ico)
            except Exception:
                pass
            w.protocol("WM_DELETE_WINDOW", self.close)
            self.header(); self.body = tk.Frame(w, bg=BG); self.body.pack(fill="both", expand=True, padx=32, pady=(10, 0))
            self.foot = tk.Frame(w, bg=BG); self.foot.pack(fill="x", padx=32, pady=(8, 16))
            self.w = w
            self.found = detect_vodka()
            first = opts.get("root") or (self.found[0] if self.found else "")
            self.how = "Detected automatically" if (not opts.get("root") and first) else ("Preselected" if first else "")
            self.root_path = first
            self.show_main(); self._after = self.w.after(40, self.poll)
            if self.auto_check: self.w.after(300, self.start_check)             # automatic check when the window opens: a background thread, never blocks, never installs

        # ---- chrome
        def header(self):
            W, HH = self.W, u(104)
            cv = tk.Canvas(self.win, width=W, height=HH + u(3), bg=BG, highlightthickness=0, bd=0); cv.pack(fill="x")
            self._hdr = cv; self._hdr_imgs = []
            x1, slant = W - u(214), u(30)
            # banner: the pink-to-orange of the inventory title bar, slanted on the right like the in-game one
            import math
            img = tk.PhotoImage(master=self.win, width=x1, height=HH); self._hdr_imgs.append(img)
            stops = ((0.0, "#c42f70"), (0.34, "#e64a68"), (0.78, "#f66a4c"), (1.0, "#ff9a58"))
            cols = [mix(stops, x / float(x1 - 1)) for x in range(x1)]
            for y in range(HH):
                cut = int(x1 - slant * y / float(HH - 1)); f = 0.10 * (1 - y / float(HH)) - 0.06 * (y / float(HH))
                row = [blend(c, "#ffffff" if f > 0 else "#7a1646", abs(f)) if x < cut else BG for x, c in zip(range(x1), cols)]
                img.put("{" + " ".join(row) + "}", to=(0, y))
            cv.create_image(0, 0, image=img, anchor="nw")
            # sun and two palms, drawn in the same plum silhouette as the banner art
            sil = "#4a123f"; sx, sy = x1 - u(150), HH - u(26)
            cv.create_oval(sx - u(17), sy - u(17), sx + u(17), sy + u(17), fill="#ffc46a", outline="")
            for k in range(4): cv.create_line(sx - u(40), sy + u(4) + k * u(5), sx + u(40), sy + u(4) + k * u(5), fill=blend("#f66a4c", "#ffb35e", 0.5 + 0.1 * k), width=u(2))
            def palm(px, base, hgt, lean, fr):
                tx, ty = px + lean, base - hgt
                cv.create_line(px, base, px + lean * 0.15, base - hgt * 0.5, tx, ty, smooth=True, fill=sil, width=max(2, u(3)))
                for ang in (-165, -128, -92, -56, -18, 10):
                    r = fr * (0.8 + 0.2 * abs(math.sin(math.radians(ang * 2))))
                    ex, ey = tx + r * math.cos(math.radians(ang)), ty + r * math.sin(math.radians(ang))
                    cv.create_line(tx, ty, tx + (ex - tx) * 0.55, ty + (ey - ty) * 0.55 - fr * 0.30, ex, ey + fr * 0.34, smooth=True, fill=sil, width=max(2, u(2)))
            palm(x1 - u(86), HH - u(6), u(60), u(-10), u(30)); palm(x1 - u(52), HH - u(6), u(46), u(8), u(24))
            cv.create_rectangle(0, HH - u(6), x1 - slant, HH, fill=sil, outline="")
            # hook mark (pink-to-orange square) and the name / slogan
            lg = u(54); lx, ly = u(26), (HH - lg) // 2
            tile = grad_image(self.win, lg, lg, ((0.0, "#ff8a4c"), (1.0, PINK)), r=u(12), bg="#d9405f", vertical=False); self._hdr_imgs.append(tile)
            cv.create_image(lx, ly, image=tile, anchor="nw")
            k = lg / 1024.0
            ink = "#2a0c24"
            cv.create_line(lx + 620 * k, ly + 300 * k, lx + 620 * k, ly + 560 * k, fill=ink, width=max(3, u(5)))
            cv.create_arc(lx + 300 * k, ly + 400 * k, lx + 620 * k, ly + 720 * k, start=0, extent=-205, style="arc", outline=ink, width=max(3, u(5)))
            cv.create_polygon(lx + 250 * k, ly + 560 * k, lx + 372 * k, ly + 520 * k, lx + 300 * k, ly + 400 * k, fill=ink, outline="")
            cv.create_oval(lx + 560 * k, ly + 150 * k, lx + 680 * k, ly + 270 * k, outline=ink, width=max(2, u(3)))
            tx = lx + lg + u(18)
            cv.create_text(tx + 1, HH * 0.40 + 1, text="FISHING REIMAGINED", font=(FONT, 22, "bold italic"), fill="#7a1646", anchor="w")
            cv.create_text(tx, HH * 0.40, text="FISHING REIMAGINED", font=(FONT, 22, "bold italic"), fill="#ffffff", anchor="w")
            cv.create_text(tx + 2, HH * 0.74, text=TAGLINE.upper(), font=(FONT, 10, "bold"), fill="#fff0e6", anchor="w")
            # LikesMod + version, on a dark slanted chip like the "interaction menu" tag
            cx0, cx1, cy0, cy1 = x1 + u(10), W - u(26), HH * 0.5 - u(26), HH * 0.5 + u(26)
            sl = u(12)
            chip = [cx0 + sl, cy0, cx1, cy0, cx1 - sl, cy1, cx0, cy1]
            cv.create_polygon(chip, fill="#0e1015", outline="")
            segs = 24
            cv.create_line(chip[6], chip[7], chip[0], chip[1], fill="#fd9650"); cv.create_line(chip[2], chip[3], chip[4], chip[5], fill="#47c5d7")
            for i in range(segs):
                fa, fb = i / float(segs), (i + 1) / float(segs); col = mix(BORDER_STOPS, (fa + fb) / 2)
                cv.create_line(chip[0] + (chip[2] - chip[0]) * fa, cy0, chip[0] + (chip[2] - chip[0]) * fb, cy0, fill=col)
                cv.create_line(chip[6] + (chip[4] - chip[6]) * fa, cy1, chip[6] + (chip[4] - chip[6]) * fb, cy1, fill=col)
            mid = (cx0 + cx1) / 2.0 + sl / 2
            cv.create_text(mid, cy0 + (cy1 - cy0) * 0.34, text="by " + CREATOR, font=(FONT, 11, "bold italic"), fill=TEXT)
            cv.create_text(mid, cy0 + (cy1 - cy0) * 0.72, text="Version " + VERSION, font=(FONT, 9, "bold"), fill=CYAN)
            # the thin gradient line under the header
            for i in range(60):
                cv.create_line(W * i / 60.0, HH + 1, W * (i + 1) / 60.0 + 1, HH + 1, fill=mix(BORDER_STOPS, (i + 0.5) / 60), width=u(2))

        def ensure_height(self):
            """If this page needs more room than the window has (larger fonts or display scaling), the window grows so nothing is cut off."""
            try:
                self.win.update_idletasks()
                need = self._hdr.winfo_reqheight() + self.body.winfo_reqheight() + self.foot.winfo_reqheight() + 10 + 26
                have = self.win.winfo_height()
                if need > have and have > 100:
                    limit = max(have, self.win.winfo_screenheight() - 60)
                    self.win.geometry("%dx%d" % (self.win.winfo_width(), min(need, limit)))
            except Exception:
                pass
        def clear(self):
            for f in (self.body, self.foot):
                for c in f.winfo_children(): c.destroy()
        def section(self, text, parent=None):
            tk.Label(parent or self.body, text=text, font=(FONT, 9, "bold"), bg=BG, fg=ORANGE, anchor="w").pack(fill="x", pady=(10, 4))
        def footer(self, left=None, right=(), updates=True):
            lf = tk.Frame(self.foot, bg=BG); lf.pack(side="left")
            if updates:
                if updates is True: self.upd_btn = Btn(lf, "Updates", self.show_updates, "ghost", 9); self.upd_btn.pack(side="left")
                col = tk.Frame(lf, bg=BG); col.pack(side="left", padx=(10 if updates is True else 0, 0))
                self.ver_lbl = tk.Label(col, font=(FONT, 9, "bold"), bg=BG, anchor="w"); self.ver_lbl.pack(fill="x")
                self.upd_lbl = tk.Label(col, font=(FONT, 8), bg=BG, anchor="w"); self.upd_lbl.pack(fill="x")
                self.paint_footer_status()
            else:
                tk.Label(lf, text="LikesMod  \u00b7  " + TAGLINE, font=(FONT, 9), bg=BG, fg=DIM).pack(side="left")
            btns = []
            for text, cmd, kind in reversed(right):
                b = Btn(self.foot, text, cmd, kind); b.pack(side="right", padx=(8, 0)); btns.append(b)
            self.win.after_idle(self.ensure_height)
            return list(reversed(btns))

        # ---- version chip, update status, notification
        def current_version(self): return installed_version(self.root_path) or VERSION
        STATUS_TEXT = {"checking": ("Checking for updates...", CYAN), "uptodate": ("Up to date", GREEN), "none": ("No release published yet", DIM), "offline": ("Offline: could not check", GOLD),
                       "limited": ("GitHub is busy: try again later", GOLD), "error": ("Could not check for updates", ERR), "older": ("Newer than the latest release", CYAN)}
        def status_line(self):
            """(text, colour) for the current update state."""
            if self.upd_checking: return self.STATUS_TEXT["checking"]
            i = self.upd
            if i is None: return ("Updates: not checked yet", DIM)
            if i.status == "available": return ("Update available: v%s" % i.latest, ORANGE)
            return self.STATUS_TEXT.get(i.status, ("", DIM))
        def paint_footer_status(self):
            try:
                iv = installed_version(self.root_path)
                self.ver_lbl.configure(text=("Installed  v%s" % iv) if iv else "Not installed  \u00b7  setup v%s" % VERSION, fg=CYAN if iv else MUTED)
                t, c = self.status_line(); self.upd_lbl.configure(text=("\u25cf " if c == ORANGE else "") + t, fg=c)
            except Exception:                                      # the page was rebuilt in the meantime
                pass
        def start_check(self):
            if self.upd_checking: return
            self.upd_checking = True; self.upd = None; self.paint_footer_status()
            cur = self.current_version(); dirs = [B.state_dir(self.root_path)] if self.root_path else []; dirs.append(B.HERE)
            def work():
                try: info = fru.check(cur, dirs=dirs)
                except Exception as e: info = fru.Info("error", cur, "The update check failed (%s)." % e)
                self.q.put(("upd", info))
            threading.Thread(target=work, daemon=True).start()
            if self.page == "updates": self.render_updates()
        def got_update(self, info):
            self.upd_checking = False; self.upd = info
            log_file("update check: %s | %s | current %s latest %s" % (info.status, info.message, info.current, info.latest))
            self.paint_footer_status()
            if self.page == "main": self.render_notice()
            if self.page == "updates": self.render_updates()
        def render_notice(self):
            """The 'new version' notification on the first page (the player can dismiss it or open the Updates page; nothing happens by itself)."""
            slot = getattr(self, "notice_slot", None)
            if slot is None: return
            try:
                for c in slot.winfo_children(): c.destroy()
                i = self.upd
                if not (i and i.status == "available") or self.notice_dismissed: slot.configure(height=1); return
                p = RPanel(slot, fill="#1d1620", border=BORDER_STOPS, radius=10); p.pack(fill="x", pady=(0, 2))
                r = tk.Frame(p.inner, bg="#1d1620"); r.pack(fill="x", padx=12, pady=6)
                tk.Label(r, text="\u25cf", font=(FONT, 11), bg="#1d1620", fg=ORANGE).pack(side="left")
                tk.Label(r, text="Fishing Reimagined v%s is available (you have v%s)." % (i.latest, self.current_version()), font=(FONT, 10, "bold"), bg="#1d1620", fg=TEXT).pack(side="left", padx=(8, 0))
                x = tk.Label(r, text="\u2715", font=(FONT, 10), bg="#1d1620", fg=DIM, cursor="hand2"); x.pack(side="right"); x.bind("<Button-1>", lambda e: self.dismiss_notice())
                v = tk.Label(r, text="See what's new", font=(FONT, 10, "underline"), bg="#1d1620", fg=CYAN, cursor="hand2"); v.pack(side="right", padx=(0, 14)); v.bind("<Button-1>", lambda e: self.show_updates())
            except Exception:
                pass
        def dismiss_notice(self): self.notice_dismissed = True; self.render_notice()

        # ---- updates page
        def show_updates(self):
            if self.busy: return
            self.page = "updates"; self.clear()
            self.section("UPDATES")
            ip = RPanel(self.body); ip.pack(fill="x"); self.upd_rows = ip.inner
            self.section("WHAT'S NEW")
            cp = RPanel(self.body, fill=INPUT, border="#353b49", radius=9); cp.pack(fill="both", expand=True)
            from tkinter import ttk
            st = ttk.Style(self.win); st.theme_use("clam")
            st.configure("Fr.Vertical.TScrollbar", background="#2f3542", troughcolor=INPUT, bordercolor=INPUT, lightcolor="#2f3542", darkcolor="#2f3542", arrowcolor=MUTED, relief="flat")
            st.map("Fr.Vertical.TScrollbar", background=[("active", "#454c5d")])
            self.notes = tk.Text(cp.inner, height=12, wrap="word", font=(FONT, 10), bg=INPUT, fg=TEXT, relief="flat", padx=14, pady=10, highlightthickness=0, bd=0, cursor="arrow")
            sb = ttk.Scrollbar(cp.inner, command=self.notes.yview, style="Fr.Vertical.TScrollbar"); self.notes.configure(yscrollcommand=sb.set)
            sb.pack(side="right", fill="y", padx=(0, 4), pady=6); self.notes.pack(side="left", fill="both", expand=True)
            self.notes.tag_configure("h", font=(FONT, 11, "bold"), foreground=ORANGE); self.notes.tag_configure("dim", foreground=DIM)
            self.btn_back, self.btn_rel, self.btn_chk, self.btn_upd_now = self.footer(
                right=[("<  Back", self.show_main, "ghost"), ("Release page", self.open_release_page, "ghost"), ("Check again", self.start_check, "ghost"), ("Update now", self.update_now, "primary")], updates="chip")
            self.render_updates()
        def render_updates(self):
            try:
                for c in self.upd_rows.winfo_children(): c.destroy()
                i = self.upd; iv = installed_version(self.root_path); t, col = self.status_line()
                repo = (i.repo if i and i.repo else fru.configured_repo([B.state_dir(self.root_path)] if self.root_path else [], None)[0])
                rows = [("Installed version", ("v" + iv) if iv else "not installed in the selected VODKA folder (this setup is v%s)" % VERSION, TEXT),
                        ("Latest version", ("v%s" % i.latest + ("  (%s)" % i.published if i.published else "")) if i and i.latest else "unknown", TEXT),
                        ("Status", t, col),
                        ("Update source", "github.com/%s  (GitHub Releases, no account needed)" % repo, DIM)]
                for k, v, c in rows:
                    r = tk.Frame(self.upd_rows, bg=PANEL); r.pack(fill="x", padx=14, pady=3)
                    tk.Label(r, text=k, font=(FONT, 10, "bold"), bg=PANEL, fg=ORANGE, width=17, anchor="w").pack(side="left")
                    tk.Label(r, text=v, font=(FONT, 10, "bold" if k == "Status" else "normal"), bg=PANEL, fg=c, anchor="w", justify="left", wraplength=560).pack(side="left", fill="x", expand=True)
                if i and i.message and i.status not in ("available", "uptodate"):
                    tk.Label(self.upd_rows, text=i.message, font=(FONT, 9), bg=PANEL, fg=MUTED, anchor="w", justify="left", wraplength=700).pack(fill="x", padx=14, pady=(0, 4))
                tk.Frame(self.upd_rows, bg=PANEL, height=3).pack()
                self.notes.configure(state="normal"); self.notes.delete("1.0", "end")
                if self.upd_checking: self.notes.insert("end", "Checking GitHub for the latest release...", "dim")
                elif i and i.notes:
                    self.notes.insert("end", (i.name or "Version " + str(i.latest)) + "\n", "h"); self.notes.insert("end", i.notes)
                elif i and i.status == "none": self.notes.insert("end", "No release has been published yet, so there is nothing to show here. When a version is published, its changelog appears here.", "dim")
                elif i and i.status in ("offline", "limited", "error"): self.notes.insert("end", "The changelog could not be loaded. You can keep playing; check again later.", "dim")
                else: self.notes.insert("end", "Press Check again to look for updates.", "dim")
                self.notes.configure(state="disabled")
                can = bool(i and i.can_install and iv and not self.upd_checking)
                self.btn_upd_now.set_enabled(can); self.btn_chk.set_enabled(not self.upd_checking)
                self.btn_rel.set_enabled(True)
            except Exception:
                pass
        def open_release_page(self):
            import webbrowser
            repo = (self.upd.repo if self.upd and self.upd.repo else fru.configured_repo([B.state_dir(self.root_path)] if self.root_path else [], None)[0])
            url = (self.upd.page if self.upd and self.upd.page else "https://github.com/%s/releases" % repo)
            try: webbrowser.open(url)
            except Exception: pass
        def update_now(self):
            i = self.upd
            if not (i and i.can_install) or self.busy: return
            iv = installed_version(self.root_path)
            if not iv: messagebox.showinfo("Fishing Reimagined", "Fishing Reimagined is not installed in this VODKA folder yet. Install it first; updates come after."); return
            if B.game_running(): messagebox.showinfo("Fishing Reimagined", "The game is running. Close it completely, then press Update now. Nothing was changed."); return
            if not messagebox.askyesno("Fishing Reimagined", ("Update Fishing Reimagined from v%s to v%s?\n\n"
                    "  \u2022  The download is checked against its published SHA-256 checksum before anything is changed.\n"
                    "  \u2022  Your saved fish, your edited settings and your original backups are kept.\n"
                    "  \u2022  The files the update replaces are backed up first.\n\n"
                    "Keep the game closed while it updates.") % (iv, i.latest)): return
            self.start("update")

        # ---- page 1
        def show_main(self):
            self.page = "main"; self.clear()
            self.notice_slot = tk.Frame(self.body, bg=BG); self.notice_slot.pack(fill="x"); self.render_notice()
            self.section("1   VODKA FOLDER")
            row = tk.Frame(self.body, bg=BG); row.pack(fill="x")
            self.path_var = tk.StringVar(value=self.root_path)
            ep = RPanel(row, fill=INPUT, border="#353b49", radius=9); ep.pack(side="left", fill="x", expand=True)
            e = tk.Entry(ep.inner, textvariable=self.path_var, font=(FONT, 10), bg=INPUT, fg=TEXT, insertbackground=ORANGE, relief="flat", bd=0, highlightthickness=0)
            e.pack(fill="x", padx=12, ipady=7, pady=2); e.bind("<Return>", lambda ev: self.path_changed()); e.bind("<FocusOut>", lambda ev: self.path_changed())
            e.bind("<FocusIn>", lambda ev: ep.style(border=CYAN), add="+"); e.bind("<FocusOut>", lambda ev: ep.style(border="#353b49"), add="+")
            Btn(row, "Browse...", self.browse, "ghost", 11).pack(side="left", padx=(8, 0))
            self.how_label = tk.Label(self.body, text=self.how, font=(FONT, 9), bg=BG, fg=DIM, anchor="w"); self.how_label.pack(fill="x", pady=(3, 0))
            self.section("2   COMPATIBILITY CHECK")
            self.checks_panel = RPanel(self.body); self.checks_panel.pack(fill="x"); self.checks = self.checks_panel.inner
            self.section("3   WHAT WOULD YOU LIKE TO DO?")
            cards = tk.Frame(self.body, bg=BG); cards.pack(fill="x")
            for i in range(3): cards.grid_columnconfigure(i, weight=1, uniform="c")
            self.cards = {}
            for i, (key, title, desc) in enumerate((("install", "Install", "Put Fishing Reimagined into this VODKA folder."),
                                                    ("repair", "Repair / Reinstall", "Check and replace every file again. Your saved fish are kept."),
                                                    ("uninstall", "Uninstall", "Remove the mod and put your earlier files back. Saved fish are kept."))):
                c = Card(cards, title, desc, self.pick_action, 225); c.key = key; c.grid(row=0, column=i, sticky="nsew", padx=(0 if i == 0 else 8, 0)); self.cards[key] = c
            right = [("Close", self.close, "ghost"), ("Launch Game", self.launch, "ghost"), ("Next  >", self.go_next, "primary")]
            self.btn_close, self.btn_launch, self.btn_next = self.footer(right=right)
            self.equalize(self.cards.values())
            self.refresh()

        def equalize(self, cards):
            """Option cards in one row share the height of the tallest one."""
            cards = list(cards)
            def settle(*_):
                try:
                    for c in cards: c.fit_wrap()
                    self.win.update_idletasks()
                    mh = max(c.inner.winfo_reqheight() + 2 * c.pad for c in cards)
                    for c in cards:
                        if c.minh != mh: c.minh = mh
                        c._fit()
                    self.ensure_height()
                except Exception:                      # the window was closed in the meantime
                    pass
            self.win.update_idletasks(); settle()
            cards[0].master.bind("<Configure>", lambda e: self.win.after_idle(settle), add="+")   # again once the real widths are known (fonts differ between PCs)
        def browse(self):
            d = filedialog.askdirectory(title="Choose your VODKA folder (the one with vodka.exe)", initialdir=self.root_path or os.path.expanduser("~"))
            if d: self.root_path = os.path.normpath(d); self.how = "Selected manually"; self.path_var.set(self.root_path); self.exe_path = None; self.refresh()
        def locate_exe(self):
            f = filedialog.askopenfilename(title="Choose the program you start the game with", initialdir=self.root_path, filetypes=[("Programs", "*.exe"), ("All files", "*.*")])
            if f: self.exe_path = os.path.normpath(f); self.refresh()
        def path_changed(self):
            p = self.path_var.get().strip().strip('"')
            if p != self.root_path: self.root_path = p; self.how = "Typed in"; self.exe_path = None; self.refresh()

        def refresh(self):
            self.report = rep = inspect(self.root_path, self.exe_path)
            self.how_label.configure(text=self.how if self.root_path else "No VODKA folder found automatically: click Browse and choose it.")
            for c in self.checks.winfo_children(): c.destroy()
            colors = {"ok": GREEN, "warn": GOLD, "error": ERR, "info": CYAN}; marks = {"ok": "●", "warn": "▲", "error": "✖", "info": "ℹ"}
            for level, label, detail in rep["items"]:
                r = tk.Frame(self.checks, bg=PANEL); r.pack(fill="x", padx=12, pady=2)
                tk.Label(r, text=marks[level], font=(FONT, 10), bg=PANEL, fg=colors[level], width=2).pack(side="left")
                tk.Label(r, text=label, font=(FONT, 10, "bold"), bg=PANEL, fg=TEXT, width=24, anchor="w").pack(side="left")
                tk.Label(r, text=detail, font=(FONT, 9), bg=PANEL, fg=DIM if level != "error" else ERR, anchor="w", justify="left", wraplength=470).pack(side="left", fill="x", expand=True)
                if label == "Game program" and level == "error": Btn(r, "Locate...", self.locate_exe, "ghost", 9).pack(side="right")
            tk.Frame(self.checks, bg=PANEL, height=4).pack()
            st = rep["state"]
            avail = {"install": st == "none", "repair": st in ("installed", "migrate"), "uninstall": st in ("installed", "migrate")}
            if not os.path.isdir(self.root_path or "") or not B.looks_like_root(self.root_path): avail = {k: False for k in avail}
            if self.action not in avail or not avail.get(self.action): self.action = "install" if avail["install"] else ("repair" if avail["repair"] else None)
            for k, c in self.cards.items(): c.set(selected=(k == self.action), enabled=avail[k])
            self.update_next(); self.paint_footer_status()
            if hasattr(self, "btn_launch"): self.btn_launch.set_enabled(bool(st in ("installed", "migrate") and rep["exe"] and not B.game_running()))
        def pick_action(self, card):
            self.action = card.key
            for k, c in self.cards.items(): c.set(selected=(k == self.action))
            self.update_next()
        def update_next(self):
            if self.page != "main": return
            ok = self.report and self.action and ((self.action == "uninstall" and self.report["ok_uninstall"]) or (self.action in ("install", "repair") and self.report["ok_install"]))
            self.btn_next.set_enabled(bool(ok))
        def go_next(self):
            if self.btn_next.enabled: self.show_options()

        # ---- page 2
        def show_options(self):
            self.page = "options"; self.clear()
            exe = self.report["exe"] or self.exe_path
            if self.action == "uninstall":
                self.section("SUMMARY")
                tk.Label(self.body, text=("Fishing Reimagined will be removed from:\n    %s\n\n"
                                          "  •  The mod's scripts and the weight plugin that Setup installed are removed.\n"
                                          "  •  Files Setup replaced are put back exactly as they were (from the backups).\n"
                                          "  •  The two weight lines Setup added to the game profile are removed.\n"
                                          "  •  The KEEP helper is stopped and removed, with its launchers and desktop shortcut.\n"
                                          "  •  Your saved fish are NOT touched. They come back if you install again.\n"
                                          "  •  Backups stay in FishingReimagined_install; delete that folder yourself if you do not want them.") % self.root_path,
                         font=(FONT, 10), bg=BG, fg=TEXT, justify="left", anchor="w").pack(fill="x", pady=(4, 0))
                self.btn_back, self.btn_go = self.footer(right=[("<  Back", self.show_main, "ghost"), ("Uninstall", lambda: self.start("uninstall"), "danger")])
                return
            self.section("KEEP HELPER   -   PLEASE READ")
            bp = RPanel(self.body); bp.pack(fill="x"); box = bp.inner
            txt = tk.Text(box, height=9, wrap="word", font=(FONT, 9), bg=PANEL, fg=TEXT, relief="flat", padx=12, pady=8, highlightthickness=0, cursor="arrow")
            from tkinter import ttk
            st = ttk.Style(self.win); st.theme_use("clam")
            st.configure("Fr.Vertical.TScrollbar", background="#2f3542", troughcolor=PANEL, bordercolor=PANEL, lightcolor="#2f3542", darkcolor="#2f3542", arrowcolor=MUTED, relief="flat")
            st.map("Fr.Vertical.TScrollbar", background=[("active", "#454c5d")])
            sb = ttk.Scrollbar(box, command=txt.yview, style="Fr.Vertical.TScrollbar"); txt.configure(yscrollcommand=sb.set)
            sb.pack(side="right", fill="y", padx=(0, 4), pady=6); txt.pack(side="left", fill="both", expand=True)
            txt.tag_configure("lbl", font=(FONT, 9, "bold"), foreground=ORANGE, spacing1=6)
            for lbl, body in disclosure_items():
                txt.insert("end", lbl + ":  ", "lbl"); txt.insert("end", body + "\n")
            kind = B.helper_kind()
            if kind == "v1": txt.insert("end", "Note:  ", "lbl"); txt.insert("end", "this package carries the older build of the helper: it runs in a minimized window that stays open until you close it. The windowless build has to be built once on Windows (see BUILD_WINDOWS_EXES.txt).\n")
            elif kind == "py": txt.insert("end", "Note:  ", "lbl"); txt.insert("end", "this package has no helper program, so Python 3 would run the helper script (without a window).\n")
            txt.configure(state="disabled")
            self.section("YOUR CHOICE")
            cc = tk.Frame(self.body, bg=BG); cc.pack(fill="x")
            for i in range(2): cc.grid_columnconfigure(i, weight=1, uniform="h")
            self.hc = {}
            for i, (key, title, desc) in enumerate((("yes", "Install the KEEP helper  (recommended)", "I have read the above. The KEEP cinematic plays fully; the helper starts with the launcher and closes with the game."),
                                                    ("no", "Install without the KEEP helper", "KEEP still saves your fish, but the release animation of the cinematic will not play. You can add the helper later."))):
                c = Card(cc, title, desc, self.pick_helper, 360); c.key = key; c.grid(row=0, column=i, sticky="nsew", padx=(0 if i == 0 else 8, 0)); self.hc[key] = c
            self.equalize(self.hc.values()); self.hc["yes"].set(selected=self.helper_choice == "yes"); self.hc["no"].set(selected=self.helper_choice == "no")
            self.sc_row = tk.Frame(self.body, bg=BG); self.sc_row.pack(fill="x", pady=(12, 0))
            self.sc_lbl = tk.Label(self.sc_row, font=(FONT, 10), bg=BG, fg=TEXT, cursor="hand2"); self.sc_lbl.pack(side="left")
            self.sc_lbl.bind("<Button-1>", lambda e: self.toggle_shortcut()); self.sc_lbl2 = tk.Label(self.body, font=(FONT, 10), bg=BG, fg=TEXT, cursor="hand2"); self.sc_lbl2.pack(anchor="w", pady=(4, 0))
            self.sc_lbl2.bind("<Button-1>", lambda e: self.toggle_launcher_sc()); self.paint_shortcut()
            word = "Reinstall" if self.action == "repair" else "Install"
            self.btn_back, self.btn_go = self.footer(right=[("<  Back", self.show_main, "ghost"), (word, lambda: self.start(self.action), "primary")])
            self.btn_go.set_enabled(self.helper_choice is not None)
        def pick_helper(self, card):
            self.helper_choice = card.key
            for k, c in self.hc.items(): c.set(selected=(k == self.helper_choice))
            self.btn_go.set_enabled(True)
        def toggle_shortcut(self): self.shortcut_on = not self.shortcut_on; self.paint_shortcut()
        def toggle_launcher_sc(self): self.launcher_sc_on = not self.launcher_sc_on; self.paint_shortcut()
        def paint_shortcut(self):
            self.sc_lbl.configure(text=("☑" if self.shortcut_on else "☐") + "   Create a desktop shortcut that starts the game" , fg=CYAN if self.shortcut_on else TEXT)
            self.sc_lbl2.configure(text=("☑" if self.launcher_sc_on else "☐") + "   Create a desktop shortcut to the launcher  (Launch Game, Updates, Repair, Uninstall: no zip needed)", fg=CYAN if self.launcher_sc_on else TEXT)

        # ---- page 3
        def start(self, action):
            if self.busy: return
            if action in ("install", "repair") and self.helper_choice is None: return
            self.busy = True; self.page = "progress"; self.clear()
            verb = {"install": "Installing", "repair": "Reinstalling", "update": "Updating", "uninstall": "Uninstalling"}[action]
            tk.Label(self.body, text=verb + "...", font=(FONT, 18, "bold"), bg=BG, fg=TEXT, anchor="w").pack(fill="x", pady=(20, 4))
            self.status = tk.Label(self.body, text="Starting", font=(FONT, 10), bg=BG, fg=ORANGE, anchor="w"); self.status.pack(fill="x")
            self.bar = tk.Canvas(self.body, height=u(18), bg=BG, highlightthickness=0, bd=0); self.bar.pack(fill="x", pady=(10, 12))
            self.frac = 0.0
            lp = RPanel(self.body, fill=INPUT, border="#353b49", radius=9); lp.pack(fill="x")
            self.logbox = tk.Text(lp.inner, height=13, wrap="word", font=("Consolas", 9), bg=INPUT, fg="#aeb2c0", relief="flat", padx=12, pady=10, highlightthickness=0, bd=0)
            self.logbox.pack(fill="both", expand=True); self.logbox.configure(state="disabled")
            self.footer(right=[], updates=False)
            self.paint_bar()
            root = self.root_path
            exe = (self.report or {}).get("exe") or self.exe_path or os.path.join(root, B.GAME_EXE)
            helper = self.helper_choice == "yes"; sc = self.shortcut_on; lsc = self.launcher_sc_on; info = self.upd if action == "update" else None
            def work():
                res = run_action(action, root, exe, helper, sc, lambda m: self.q.put(("log", m)), lambda f, t="": self.q.put(("progress", f, t)), info=info, want_launcher_shortcut=lsc)
                self.q.put(("done", res))
            threading.Thread(target=work, daemon=True).start()
        def show_line(self, line):
            """The progress log shows the backend's step messages; the helper disclosure (already read on the previous page) and the command-line hints are left out."""
            t = line.strip()
            if not t: return False
            if not hasattr(self, "_skip"): self._skip = {l.strip() for l in B.HELPER_DISCLOSURE.split("\n")} | {"ABOUT THE KEEP HELPER (please read)"}
            return not (t in self._skip or t.startswith(("NOTE:", "(The windowless", "DONE", "Check vise.log", "Why:", "What it", "When it", "Where it", "Without it", "ABOUT THE KEEP")) or line.startswith("  ") and any(t in x for x in self._skip))
        def paint_bar(self):
            self.bar.delete("all"); w = max(8, self.bar.winfo_width()); h = max(8, self.bar.winfo_height()); r = h // 2
            pts = round_points(w - 1, h - 1, r)
            self.bar.create_polygon(pts, fill=INPUT, outline=""); self.bar.create_line(pts + pts[:2], fill="#353b49")
            fw = int((w - 6) * min(1.0, self.frac))
            for x in range(0, fw, 3):                      # the fill: the pink-to-orange of the inventory's accent line
                xx = min(fw, x + 3); self.bar.create_rectangle(3 + x, 3, 3 + xx, h - 3, fill=mix(((0.0, "#f5317b"), (0.55, "#fa6865"), (1.0, "#ffa65a")), x / float(max(1, w - 6))), outline="")
        def poll(self):
            try:
                while True:
                    ev = self.q.get_nowait()
                    if ev[0] == "log":
                        if self.page == "progress" and self.show_line(ev[1]):
                            self.logbox.configure(state="normal"); self.logbox.insert("end", ev[1] + "\n"); self.logbox.see("end"); self.logbox.configure(state="disabled")
                    elif ev[0] == "progress":
                        if self.page == "progress": self.frac = max(self.frac, float(ev[1])); self.status.configure(text=ev[2] or self.status.cget("text")); self.paint_bar()
                    elif ev[0] == "upd":
                        self.got_update(ev[1])
                    elif ev[0] == "done":
                        self.busy = False; self.result = ev[1]; self.after_action(ev[1]); self.show_result(ev[1])
            except queue.Empty:
                pass
            self._after = self.w.after(40, self.poll)

        def after_action(self, res):
            """After a successful update the 'newer version' notice goes away: the installed version is the latest one now."""
            if res.get("ok") and res.get("action") == "update" and self.upd:
                self.upd = fru.Info("uptodate", res.get("version"), "You have the latest version.", latest=res.get("version"), name=self.upd.name, notes=self.upd.notes, page=self.upd.page, published=self.upd.published, repo=self.upd.repo)

        # ---- page 4
        def show_result(self, res):
            self.page = "result"; self.clear()
            ok = res["ok"]; act = res["action"]
            col = GREEN if ok else ERR
            c = tk.Canvas(self.body, width=64, height=64, bg=BG, highlightthickness=0); c.pack(anchor="w", pady=(18, 6))
            c.create_oval(2, 2, 62, 62, outline=col, width=4)
            if ok: c.create_line(18, 34, 28, 45, 47, 21, fill=col, width=6, capstyle="round", joinstyle="round")
            else: c.create_line(20, 20, 44, 44, fill=col, width=6, capstyle="round"); c.create_line(44, 20, 20, 44, fill=col, width=6, capstyle="round")
            if ok:
                head = {"install": "Fishing Reimagined is installed", "repair": "Fishing Reimagined was reinstalled", "update": "Fishing Reimagined was updated to v%s" % res.get("version", ""), "uninstall": "Fishing Reimagined was uninstalled"}[act]
            else:
                head = "Setup could not finish"
            tk.Label(self.body, text=head, font=(FONT, 20, "bold"), bg=BG, fg=col if not ok else TEXT, anchor="w").pack(fill="x")
            rows = []
            if ok and act in ("install", "repair", "update"):
                rows.append(("Installed in", res["root"]))
                if act == "update": rows.append(("Update", "verified against its published SHA-256 checksum, then installed. Your saved fish and your edited settings were kept; the files it replaced were backed up first."))
                rows.append(("KEEP helper", ("installed. It starts by itself in the background a few seconds after the game loads (through the small plugin fr-keep-launcher.asi, because you chose the helper) and closes when the game closes. Start the game from your normal VODKA launcher." if B.launcher_available(B.helper_kind()) else "installed. It starts in the background with the launcher and closes when the game closes.") if res.get("helper") else "not installed. KEEP saves your fish; the release animation will not play."))
                if res.get("helper") and B.helper_kind() == "v1": rows.append(("Note", "the older helper build is in use (a minimized window you close yourself)."))
                if res.get("shortcut"): rows.append(("Desktop shortcut", res["shortcut"]))
                if res.get("launcher_shortcut"): rows.append(("Launcher shortcut", res["launcher_shortcut"] + "  (opens this program: Launch Game, Updates, Repair, Uninstall)"))
                for n_ in res.get("notes", []): rows.append(("Note", n_))
                if res.get("backup"): rows.append(("Backups", str(res["backup"])))
                foot = "Start the game from your normal VODKA launcher (or click Launch Game). vise.log should show:  loaded plugin 'weight-tap.asi',  [Fishing Reimagined v1.0.0]" + (" and  fr-keep-launcher: started the windowless KEEP helper." if res.get("helper") and B.launcher_available(B.helper_kind()) else ".")
            elif ok:
                rows.append(("Removed", "the mod, its plugins (including the KEEP helper startup plugin) and the KEEP helper; your earlier files were put back."))
                rows.append(("Saved fish", "not touched."))
                rows.append(("Backups", "still in FishingReimagined_install in your VODKA folder."))
                foot = ""
            else:
                rows.append(("What happened", res["error"] or "Unknown error"))
                rows.append(("Changed?", "nothing further was changed after the problem."))
                rows.append(("Log file", SETUP_LOG))
                foot = ""
            rp = RPanel(self.body); rp.pack(fill="x", pady=(10, 0)); box = rp.inner
            for k, v in rows:
                r = tk.Frame(box, bg=PANEL); r.pack(fill="x", padx=14, pady=4)
                tk.Label(r, text=k, font=(FONT, 10, "bold"), bg=PANEL, fg=ORANGE if ok else ERR, width=16, anchor="nw").pack(side="left", anchor="n")
                tk.Label(r, text=v, font=(FONT, 10), bg=PANEL, fg=TEXT, justify="left", anchor="w", wraplength=560).pack(side="left", fill="x", expand=True)
            if foot: tk.Label(self.body, text=foot, font=(FONT, 10), bg=BG, fg=MUTED, justify="left", anchor="w", wraplength=780).pack(fill="x", pady=(12, 0))
            btns = []
            if ok and act in ("install", "repair", "update"):
                btns = [("Close", self.close, "ghost"), ("Launch Game", self.launch, "primary")]
            elif ok: btns = [("Close", self.close, "primary")]
            else: btns = [("Close", self.close, "ghost"), ("Copy details", self.copy_details, "ghost"), ("<  Back", self.show_main, "primary")]
            self.footer(right=btns)
        def launch(self):
            try:
                exe = self.report["exe"] or self.exe_path
                msg = launch_game(self.root_path, exe)
            except Exception as e:
                messagebox.showerror("Fishing Reimagined", "The game could not be started from here (%s).\nStart it the way you normally do." % e); return
            self.close()
        def copy_details(self):
            try:
                txt = open(SETUP_LOG, encoding="utf-8").read()[-6000:]
            except OSError:
                txt = (self.result or {}).get("error", "")
            self.win.clipboard_clear(); self.win.clipboard_append(txt)

        def close(self):
            if self.busy and not messagebox.askyesno("Fishing Reimagined", "Setup is still working. Closing now could leave the install half done.\n\nClose anyway?"): return
            self.destroy()
        def destroy(self):
            try: self.win.after_cancel(self._after)
            except Exception: pass
            self.win.destroy()
        def run(self): self.win.mainloop()

    return App(argv)


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    try:
        app = build_app(argv)
    except Exception:
        log_file("Setup could not start:\n" + traceback.format_exc())
        if os.name == "nt":
            try:
                import ctypes
                ctypes.windll.user32.MessageBoxW(None, "Fishing Reimagined Setup could not open its window.\nDetails: " + SETUP_LOG + "\n\nDeveloper fallback: open a command prompt in this folder and run  py install.py install", "Fishing Reimagined", 0x10)
            except Exception:
                pass
        return 1
    app.run(); return 0

if __name__ == "__main__":
    sys.exit(main())
