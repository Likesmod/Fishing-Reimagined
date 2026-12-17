"""Fishing Reimagined - KEEP helper (v2.1.0). Optional, local, single-player only.

WHAT IT DOES
  The KEEP cinematic needs one real press of the R key (the game does not accept it from a script). The mod writes a line
  "[Fishing KEEP Scene v1.x.y] RELEASE_R_REQUEST | id=N" to VISE's vise*.log. This helper reads those log files and, for each fresh
  request, taps R once, but only while the game window is in front and no R / Shift / Ctrl / Alt / Windows key is held.

WHAT IT DOES NOT DO
  No administrator rights, no Windows startup entry or scheduled task, no network, no reading or writing of game memory, no DLL
  injection. It starts only when the mod's launcher starts it, waits for the game, and exits by itself when the game closes.

BEHAVIOUR
  * Windowless when built as an exe (or started with pythonw). Everything it says goes to a log file (default:
    <VODKA folder>\\FishingReimagined_install\\keep_helper.log; about 200 KB at most, then the old part is kept as .old).
  * Only one copy runs at a time (a per-user Windows mutex). A second start exits at once.
  * Waits up to 15 minutes for the game to start, then exits. Exits when the game session has really ended, or when started with --stop.
  * v2.1 process lifecycle: the game program (vodka.exe) can start a short-lived first process and then continue as another one (vise.log of 2026-12-17:
    the helper bound to the first process, saw it end 0.13-0.20 s later, exited, and the KEEP release request was never answered). The helper now
    follows the game by its exe path, not by one process id: a process that ends within 30 s of being found is a temporary startup process and the helper goes
    back to waiting for the real one; a longer-lived process that ends is confirmed gone (no replacement for 20 s AND no vise*.log written for 20 s) before the
    helper exits, and a replacement process is taken over at once. Everything is written to keep_helper.log.
  * Idle cost: about 20 very small wake-ups a second while the game runs (one file-size check each); 1 every 2 s while waiting.

Command line:
  keep_release_helper --vodka "<VODKA folder>" --exe "<game exe>"   [--log FILE] [--wait-minutes N] [--quiet] [--origin NAME]
  keep_release_helper --stop        asks a running helper to exit
  keep_release_helper --selftest    checks the Windows parts (mutex, stop signal, process detection) and writes PASS/FAIL to the log
"""
import argparse, ntpath, os, re, sys, time, traceback
from pathlib import Path

VERSION = "2.1.0"
# The scene's own log tags are unchanged on purpose (the same patterns the verified v1 helper used).
MARK = re.compile(rb'\[Fishing KEEP Scene v(?:0\.36|1\.[0-9]+)\.[0-9]+\] RELEASE_R_REQUEST \| id=(\d+)\s*$')
STOP = re.compile(rb'\[Fishing KEEP Scene v(?:0\.36|1\.[0-9]+)\.[0-9]+\] (END \||RELEASE CONFIRMED \|)')
MUTEX_NAME = "Local\\FishingReimagined_KeepHelper"
STOP_EVENT_NAME = "Local\\FishingReimagined_KeepHelper_Stop"
STATE_DIR = "FishingReimagined_install"
TICK_MS = 50            # how often the log files are looked at while the game runs
GLOB_EVERY = 2.0        # seconds between looks for new vise*.log files
MAX_LOG_BYTES = 200 * 1024
STARTUP_LIFETIME = 30.0 # seconds: a game process that ends sooner than this was a temporary startup process, not the session
GRACE_SECONDS = 20.0    # seconds without any game process AND without a vise*.log write before the session counts as ended
PROBE_EVERY = 0.25      # seconds between looks for a replacement process while one is being confirmed gone
STARTUP_PROBE = 2.0     # seconds a replacement is looked for at this pace after a temporary startup process, before waiting normally


# ----------------------------------------------------------------------------------------------------------------- log file
class Log:
    """Best-effort file log. Never raises: a log problem must never stop the helper or the game."""
    def __init__(self, path):
        self.path = Path(path) if path else None
        if self.path:
            try:
                self.path.parent.mkdir(parents=True, exist_ok=True)
                if self.path.exists() and self.path.stat().st_size > MAX_LOG_BYTES:
                    old = self.path.with_suffix(self.path.suffix + ".old")
                    if old.exists(): old.unlink()
                    self.path.replace(old)
            except OSError:
                self.path = None
    def __call__(self, msg):
        if not self.path: return
        try:
            t = time.time()
            line = "%s.%03d  %s\n" % (time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(t)), int(t * 1000) % 1000, msg)
            with open(self.path, "a", encoding="utf-8") as f: f.write(line)
        except OSError:
            pass


# ----------------------------------------------------------------------------------------------------------------- log scanning
class Scanner:
    """Reads new lines of vise*.log. Same rules as the v1 helper: start at the end of existing logs (old requests are never replayed);
    a batch whose file was last written more than 1 s ago, or a request already followed by END / RELEASE CONFIRMED, never fires;
    at most one tap per 4 s."""
    def __init__(self, vodka, wall=time.time, mono=time.monotonic):
        self.vodka = Path(vodka); self.wall = wall; self.mono = mono
        self.state = {}; self.paths = []; self.last_glob = -1e9; self.last_send = 0.0
        self.events = []            # diagnostic lines for the helper log (drained by run())
        self.handled = set()        # (file, inode, request id): one request is never answered twice
        self.newest_mtime = None    # wall-clock time of the newest write seen in any vise*.log
    def prime(self):
        for path in self.vodka.glob("vise*.log"):
            try:
                st = path.stat(); self.state[path] = (st.st_ino, st.st_size, b"")
            except OSError:
                pass
    def idle_seconds(self):
        """Seconds since any vise*.log was last written (a large number when none exists)."""
        newest = self.newest_mtime
        try:
            for path in self.vodka.glob("vise*.log"):
                try: newest = max(newest or 0, path.stat().st_mtime)
                except OSError: pass
        except OSError: pass
        if not newest: return 1e9
        d = self.wall() - newest
        return 1e9 if d < -60 else max(0.0, d)       # a file time far in the future (clock change) is not evidence of a live session
    def poll(self):
        now = self.mono()
        if now - self.last_glob >= GLOB_EVERY:
            self.last_glob = now
            try: self.paths = list(self.vodka.glob("vise*.log"))
            except OSError: self.paths = []
        for path in self.paths:
            try:
                st = path.stat(); ino, offset, partial = self.state.get(path, (st.st_ino, 0, b""))
                self.newest_mtime = max(self.newest_mtime or 0, st.st_mtime)
                if st.st_ino != ino or st.st_size < offset: offset = 0; partial = b""
                if st.st_size == offset: continue
                with path.open("rb") as f:
                    f.seek(offset); data = f.read(); pos = f.tell()
                lines = (partial + data).split(b"\n"); self.state[path] = (st.st_ino, pos, lines.pop())
                seen = [m.group(1).decode() for m in (MARK.search(l) for l in lines) if m]
                if self.wall() - st.st_mtime > 1.0:                    # a delayed batch must never fire an old request
                    if seen: self.events.append("request id=%s in %s ignored: the batch was written %.1f s ago (delayed batch, never answered late)" % (seen[-1], path.name, self.wall() - st.st_mtime))
                    continue
                request = None
                for line in lines:
                    m = MARK.search(line)
                    if m: request = m.group(1)
                    if STOP.search(line):
                        if request: self.events.append("request id=%s in %s ignored: the scene had already ended in the same batch" % (request.decode(), path.name))
                        request = None
                if request:
                    key = (str(path), st.st_ino, request)
                    if key in self.handled:
                        self.events.append("request id=%s in %s ignored: already answered once" % (request.decode(), path.name)); continue
                    if self.mono() - self.last_send > 4:
                        self.handled.add(key); self.last_send = self.mono()
                        self.events.append("request id=%s read from %s" % (request.decode(), path.name))
                        return request.decode()
                    self.events.append("request id=%s in %s held back: less than 4 s after the last tap (duplicate protection)" % (request.decode(), path.name))
            except OSError:
                continue
        return None


# ----------------------------------------------------------------------------------------------------------------- Windows
class Win32:
    """All Windows calls in one place (ctypes only, nothing to install)."""
    def __init__(self):
        import ctypes as C, ctypes.wintypes as W
        self.C, self.W = C, W
        u = self.user = C.WinDLL("user32", use_last_error=True); k = self.kernel = C.WinDLL("kernel32", use_last_error=True)
        u.GetForegroundWindow.restype = W.HWND
        u.GetWindowThreadProcessId.argtypes = [W.HWND, C.POINTER(W.DWORD)]
        u.GetAsyncKeyState.argtypes = [C.c_int]; u.GetAsyncKeyState.restype = C.c_short
        u.MessageBoxW.argtypes = [W.HWND, W.LPCWSTR, W.LPCWSTR, W.UINT]
        k.OpenProcess.argtypes = [W.DWORD, W.BOOL, W.DWORD]; k.OpenProcess.restype = W.HANDLE
        k.QueryFullProcessImageNameW.argtypes = [W.HANDLE, W.DWORD, W.LPWSTR, C.POINTER(W.DWORD)]; k.QueryFullProcessImageNameW.restype = W.BOOL
        k.CloseHandle.argtypes = [W.HANDLE]
        k.GetProcessTimes.argtypes = [W.HANDLE, C.POINTER(W.FILETIME), C.POINTER(W.FILETIME), C.POINTER(W.FILETIME), C.POINTER(W.FILETIME)]; k.GetProcessTimes.restype = W.BOOL
        k.GetSystemTimeAsFileTime.argtypes = [C.POINTER(W.FILETIME)]
        k.CreateMutexW.argtypes = [C.c_void_p, W.BOOL, W.LPCWSTR]; k.CreateMutexW.restype = W.HANDLE
        k.CreateEventW.argtypes = [C.c_void_p, W.BOOL, W.BOOL, W.LPCWSTR]; k.CreateEventW.restype = W.HANDLE
        k.OpenEventW.argtypes = [W.DWORD, W.BOOL, W.LPCWSTR]; k.OpenEventW.restype = W.HANDLE
        k.SetEvent.argtypes = [W.HANDLE]; k.SetEvent.restype = W.BOOL
        k.WaitForMultipleObjects.argtypes = [W.DWORD, C.POINTER(W.HANDLE), W.BOOL, W.DWORD]; k.WaitForMultipleObjects.restype = W.DWORD
        k.CreateToolhelp32Snapshot.argtypes = [W.DWORD, W.DWORD]; k.CreateToolhelp32Snapshot.restype = W.HANDLE
        class PE(C.Structure):
            _fields_ = [("dwSize", W.DWORD), ("cntUsage", W.DWORD), ("th32ProcessID", W.DWORD), ("th32DefaultHeapID", C.c_size_t),
                        ("th32ModuleID", W.DWORD), ("cntThreads", W.DWORD), ("th32ParentProcessID", W.DWORD), ("pcPriClassBase", W.LONG),
                        ("dwFlags", W.DWORD), ("szExeFile", W.WCHAR * 260)]
        self.PE = PE
        k.Process32FirstW.argtypes = [W.HANDLE, C.POINTER(PE)]; k.Process32FirstW.restype = W.BOOL
        k.Process32NextW.argtypes = [W.HANDLE, C.POINTER(PE)]; k.Process32NextW.restype = W.BOOL
        class KI(C.Structure):
            _fields_ = [("wVk", W.WORD), ("wScan", W.WORD), ("dwFlags", W.DWORD), ("time", W.DWORD), ("dwExtraInfo", C.c_size_t)]
        class MI(C.Structure):
            _fields_ = [("dx", W.LONG), ("dy", W.LONG), ("mouseData", W.DWORD), ("dwFlags", W.DWORD), ("time", W.DWORD), ("dwExtraInfo", C.c_size_t)]
        class HI(C.Structure):
            _fields_ = [("uMsg", W.DWORD), ("wParamL", W.WORD), ("wParamH", W.WORD)]
        class UN(C.Union):
            _fields_ = [("ki", KI), ("mi", MI), ("hi", HI)]
        class IN(C.Structure):
            _fields_ = [("type", W.DWORD), ("u", UN)]
        self.KI, self.IN = KI, IN
        u.SendInput.argtypes = [W.UINT, C.POINTER(IN), C.c_int]; u.SendInput.restype = W.UINT
        self.mutex = None; self.stop_event = None
    # -- single instance and stop signal
    def acquire_mutex(self):
        """True if this process is the only helper; False if another one already holds the mutex."""
        h = self.kernel.CreateMutexW(None, False, MUTEX_NAME)
        already = self.C.get_last_error() == 183           # ERROR_ALREADY_EXISTS
        if not h: return True                               # could not create one: do not block the helper over it
        if already:
            self.kernel.CloseHandle(h); return False
        self.mutex = h; return True
    def create_stop_event(self):
        self.stop_event = self.kernel.CreateEventW(None, True, False, STOP_EVENT_NAME)
        return bool(self.stop_event)
    def signal_stop(self):
        h = self.kernel.OpenEventW(0x0002, False, STOP_EVENT_NAME)      # EVENT_MODIFY_STATE
        if not h: return False
        try: return bool(self.kernel.SetEvent(h))
        finally: self.kernel.CloseHandle(h)
    # -- game process
    def image_path(self, pid):
        h = self.kernel.OpenProcess(0x1000, False, pid)                 # PROCESS_QUERY_LIMITED_INFORMATION
        if not h: return None
        try:
            buf = self.C.create_unicode_buffer(32768); n = self.W.DWORD(len(buf))
            return buf.value if self.kernel.QueryFullProcessImageNameW(h, 0, buf, self.C.byref(n)) else None
        finally: self.kernel.CloseHandle(h)
    def find_processes(self, expected):
        """[(pid, parent pid)] of every running process whose full image path is `expected` (already normalised)."""
        snap = self.kernel.CreateToolhelp32Snapshot(0x2, 0)             # TH32CS_SNAPPROCESS
        if snap in (None, 0, -1, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFF): return []
        out = []
        try:
            e = self.PE(); e.dwSize = self.C.sizeof(self.PE); name = os.path.basename(expected)
            ok = self.kernel.Process32FirstW(snap, self.C.byref(e))
            while ok:
                if e.szExeFile.lower() == name:
                    p = self.image_path(e.th32ProcessID)
                    if p and os.path.normcase(os.path.realpath(p)) == expected: out.append((e.th32ProcessID, e.th32ParentProcessID))
                ok = self.kernel.Process32NextW(snap, self.C.byref(e))
            return out
        finally: self.kernel.CloseHandle(snap)
    def find_process(self, expected):
        """pid of a running process whose full image path is `expected`, or None."""
        found = self.find_processes(expected)
        return found[0][0] if found else None
    def second_mutex_refused(self):
        """True if a second CreateMutex of the helper's name reports 'already exists' (what a second helper would see)."""
        h = self.kernel.CreateMutexW(None, False, MUTEX_NAME); dup = self.C.get_last_error() == 183
        if h: self.kernel.CloseHandle(h)
        return dup
    def process_age(self, pid):
        """Seconds since the process was created (Windows' own creation time), or None. Decides whether a process that ends is a temporary startup process."""
        h = self.kernel.OpenProcess(0x1000, False, pid)
        if not h: return None
        try:
            c, e, kt, ut, now = (self.W.FILETIME() for _ in range(5))
            if not self.kernel.GetProcessTimes(h, self.C.byref(c), self.C.byref(e), self.C.byref(kt), self.C.byref(ut)): return None
            self.kernel.GetSystemTimeAsFileTime(self.C.byref(now))
            f = lambda t: (t.dwHighDateTime << 32) | t.dwLowDateTime
            age = (f(now) - f(c)) / 1e7
            return age if 0 <= age < 10 * 365 * 86400 else None
        finally: self.kernel.CloseHandle(h)
    def open_wait_handle(self, pid):
        return self.kernel.OpenProcess(0x00100000 | 0x1000, False, pid) or None     # SYNCHRONIZE | query
    def close(self, h):
        if h: self.kernel.CloseHandle(h)
    def wait(self, game_handle, ms):
        """Sleeps up to ms. Returns 'game' (the process ended), 'stop' (stop requested) or 'tick'."""
        hs = [h for h in (game_handle, self.stop_event) if h]
        if not hs: time.sleep(ms / 1000.0); return "tick"
        arr = (self.W.HANDLE * len(hs))(*hs)
        r = self.kernel.WaitForMultipleObjects(len(hs), arr, False, ms)
        if r == 0xFFFFFFFF: time.sleep(ms / 1000.0); return "tick"      # WAIT_FAILED: never spin the CPU
        if r >= len(hs): return "tick"                                  # WAIT_TIMEOUT (258)
        which = hs[r]
        return "stop" if which == self.stop_event else "game"
    # -- keyboard (same logic as the verified v1 helper)
    def foreground_is(self, expected):
        u = self.user; hwnd = u.GetForegroundWindow(); pid = self.W.DWORD()
        if not hwnd or not u.GetWindowThreadProcessId(hwnd, self.C.byref(pid)): return False
        p = self.image_path(pid.value)
        return bool(p) and os.path.normcase(os.path.realpath(p)) == expected and u.GetForegroundWindow() == hwnd
    def foreground_path(self):
        u = self.user; hwnd = u.GetForegroundWindow(); pid = self.W.DWORD()
        if not hwnd or not u.GetWindowThreadProcessId(hwnd, self.C.byref(pid)): return None
        return self.image_path(pid.value)
    def modifiers_down(self):
        return any(self.user.GetAsyncKeyState(k) & 0x8000 for k in (0x52, 0x10, 0x11, 0x12, 0x5B, 0x5C))
    def send_r(self, flags):
        ev = self.IN(type=1); ev.u.ki = self.KI(0, 0x13, flags, 0, 0)      # physical R scan code, US/AU QWERTY
        return self.user.SendInput(1, self.C.byref(ev), self.C.sizeof(ev)) == 1
    def message(self, text):
        try: self.user.MessageBoxW(None, text, "Fishing Reimagined - KEEP helper", 0x10 | 0x10000)
        except Exception: pass


# ----------------------------------------------------------------------------------------------------------------- main loop
def tap(win, expected, log, sleep=time.sleep):
    front = win.foreground_is(expected); mods = win.modifiers_down()
    if not front or mods:
        why = []
        if not front:
            fg = getattr(win, "foreground_path", lambda: None)()
            why.append("the game window is not in front (front window: %s)" % (ntpath.basename(fg) if fg else "unknown"))
        if mods: why.append("R / Shift / Ctrl / Alt / Windows key is held")
        log("SKIP: no R tap sent: " + " and ".join(why)); return False
    if not win.send_r(0x8): log("R key-down was rejected by Windows"); return False       # KEYEVENTF_SCANCODE
    try: sleep(.12)
    finally:
        if not win.send_r(0xA): log("WARNING: R key-up failed; tap the physical R key once")        # SCANCODE | KEYUP
    log("R tap sent (the game's acceptance cannot be verified from here)"); return True

def run(win, scanner, expected, log, wait_seconds=900, mono=time.monotonic, grace=GRACE_SECONDS):
    """Returns the exit code. States: 'waiting' (no game process), 'watching' (a game process is alive: the logs are scanned), 'confirming' (the watched process
    ended: a replacement is looked for; the helper keeps answering requests meanwhile). It leaves only when a stop is requested, the game never started within
    wait_seconds, or the session is confirmed over (no game process for `grace` s and no vise*.log written for `grace` s)."""
    state = "waiting"; proc = None; pid = None; since = 0.0; lost_at = 0.0; last_probe = -1e9; ended_pid = None; temporary = False
    deadline = mono() + wait_seconds; waited = False; notes = {"found": 0, "replaced": 0, "temporary": 0, "taps": 0, "requests": 0, "idle_note": -1e9}
    def acquire():
        p = win.find_process(expected)
        if p:
            h = win.open_wait_handle(p)
            if h: return p, h
        return None, None
    def drain():
        ev = getattr(scanner, "events", None)
        while ev:
            log(ev.pop(0))
    try:
        while True:
            if state == "waiting":
                pid, proc = acquire()
                if proc:
                    notes["found"] += 1
                    age = getattr(win, "process_age", lambda _p: None)(pid)
                    since = mono() - (age or 0.0); state = "watching"
                    log("game found (pid %d%s)" % (pid, ", started %.1f s ago" % age if age is not None else ""))
                    log("watching the log files for KEEP requests")
                    continue
                if not waited: log("waiting for the game to start"); waited = True
                r = win.wait(None, 2000)
                if r == "stop": log("stop requested"); return 0
                if mono() > deadline: log("the game did not start within %d minutes: exiting" % (wait_seconds // 60)); return 0
                continue
            r = win.wait(proc if state == "watching" else None, TICK_MS)
            if r == "stop": log("stop requested"); return 0
            if state == "watching" and r == "game":
                life = mono() - since; ended_pid = pid; win.close(proc); proc = None; lost_at = mono(); last_probe = -1e9
                temporary = life < STARTUP_LIFETIME
                state = "confirming"
                if temporary:
                    notes["temporary"] += 1
                    log("game process pid %d ended after %.2f s: a temporary startup process, not the game session; looking for the real one" % (ended_pid, life))
                else:
                    log("game process pid %d ended after %.0f s; confirming that the session is over (a replacement is looked for for %d s)" % (ended_pid, life, grace))
            if state == "confirming":
                if mono() - last_probe >= PROBE_EVERY:
                    last_probe = mono(); p2, h2 = acquire()
                    if h2:
                        notes["replaced"] += 1; pid, proc = p2, h2
                        age2 = getattr(win, "process_age", lambda _p: None)(p2); since = mono() - (age2 or 0.0); state = "watching"
                        log("game process taken over: pid %s -> pid %d after %.2f s without one (%s)" % (ended_pid, p2, mono() - lost_at, "replacement of a temporary startup process" if temporary else "process replacement"))
                        continue
                    gone = mono() - lost_at
                    if temporary:
                        if gone >= STARTUP_PROBE:
                            state = "waiting"; waited = True; deadline = mono() + wait_seconds
                            log("no other game process yet: waiting for the game to start (up to %d minutes more)" % (wait_seconds // 60))
                    elif gone >= grace:
                        idle = scanner.idle_seconds() if hasattr(scanner, "idle_seconds") else 1e9
                        if idle >= grace:
                            log("the game session ended: no game process for %.0f s and no VISE log written for %.0f s: exiting" % (gone, idle)); return 0
                        if mono() - notes["idle_note"] > 30:
                            notes["idle_note"] = mono(); log("no game process, but a VISE log was written %.1f s ago: still waiting" % idle)
            req = scanner.poll(); drain()
            if req:
                notes["requests"] += 1
                log("fresh KEEP request id=%s" % req)
                if tap(win, expected, log): notes["taps"] += 1
    finally:
        win.close(proc); drain()
        log("lifecycle summary | game found %d time(s), temporary startup processes %d, replacements taken over %d, KEEP requests %d, R taps sent %d" % (
            notes["found"], notes["temporary"], notes["replaced"], notes["requests"], notes["taps"]))

def selftest(win, log):
    """Checks the Windows parts. A PyInstaller one-file exe is TWO processes with the same image path: a small bootloader (the parent) that
    unpacks and starts a second copy of the exe (the child, which is this Python process). So 'my image path' is expected to list this process and,
    for a one-file exe, its parent as well; any other process with that path is not."""
    ok = True
    def check(name, cond):
        nonlocal ok; ok = ok and bool(cond); log("selftest %s: %s" % (name, "ok" if cond else "FAILED"))
    check("mutex acquired once", win.acquire_mutex())
    check("a second copy would be refused", win.second_mutex_refused())
    check("stop event created", win.create_stop_event())
    me = os.path.normcase(os.path.realpath(sys.executable)); mine = os.getpid()
    procs = win.find_processes(me); pids = [p for p, _ in procs]
    check("this process is found by the full path of its exe", mine in pids)
    parent = next((pp for p, pp in procs if p == mine), None)
    related = {parent} | {p for p, pp in procs if pp == mine}
    others = [p for p in pids if p != mine]
    log("selftest info: pid=%d parent=%s processes with this image path=%s (one-file bootloader parent: %s)" % (mine, parent, pids, "yes" if parent in pids else "no"))
    check("every other process with this image path is this process's parent or child (the one-file bootloader), none is a stranger", all(p in related for p in others))
    h = win.open_wait_handle(mine) if mine in pids else None
    check("a wait handle on a running process times out (no CPU spin)", h is not None and win.wait(h, 30) == "tick")
    win.close(h)
    age = win.process_age(mine); check("the creation time of a process can be read (this process: %s s old)" % (("%.1f" % age) if age is not None else "?"), age is not None and 0 <= age < 86400)
    check("stop signal is seen", win.signal_stop() and win.wait(None, 1000) == "stop")
    log("SELFTEST " + ("PASS" if ok else "FAIL")); return 0 if ok else 1

def default_log(vodka):
    return Path(vodka) / STATE_DIR / "keep_helper.log"

def main(argv=None):
    for name in ("stdout", "stderr"):                                   # a windowless exe has no console streams
        if getattr(sys, name) is None: setattr(sys, name, open(os.devnull, "w"))
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--vodka", type=Path); p.add_argument("--exe", type=Path); p.add_argument("--log", type=Path)
    p.add_argument("--wait-minutes", type=float, default=15); p.add_argument("--quiet", action="store_true")
    p.add_argument("--origin", default="", help="who started the helper (logged only): plugin, launcher, bat")
    p.add_argument("--stop", action="store_true"); p.add_argument("--selftest", action="store_true"); p.add_argument("--version", action="store_true")
    try: a = p.parse_args(argv)
    except SystemExit as e: return int(e.code or 0)
    if a.version: print("keep_release_helper " + VERSION); return 0
    if os.name != "nt": print("Windows only."); return 2
    win = None
    log = Log(a.log or (default_log(a.vodka) if a.vodka else Path(os.environ.get("TEMP", ".")) / "FishingReimagined_keep_helper.log"))
    try:
        win = Win32()
        if a.stop:
            ok = win.signal_stop(); log("--stop: " + ("signal sent" if ok else "no helper was running")); return 0
        if a.selftest:
            log("helper %s selftest" % VERSION); return selftest(win, log)
        if not a.vodka or not a.exe or not a.vodka.is_dir() or not a.exe.is_file():
            log("start refused: check the VODKA folder and game exe paths (vodka=%s exe=%s)" % (a.vodka, a.exe))
            if not a.quiet: win.message("The KEEP helper could not start: the VODKA folder or the game exe was not found.\nRun the Fishing Reimagined installer again.\nDetails: " + str(log.path))
            return 2
        if not win.acquire_mutex():
            log("another KEEP helper is already running: exiting"); return 0
        win.create_stop_event()
        expected = os.path.normcase(os.path.realpath(a.exe))
        log("helper %s started | vodka=%s | game=%s | origin=%s" % (VERSION, a.vodka, a.exe, (a.origin or "unspecified")[:20]))
        sc = Scanner(a.vodka); sc.prime()
        return run(win, sc, expected, log, int(a.wait_minutes * 60))
    except KeyboardInterrupt:
        log("stopped by Ctrl+C"); return 0
    except Exception:
        log("ERROR:\n" + traceback.format_exc())
        if win and not a.quiet:
            win.message("The KEEP helper stopped because of an error. KEEP still saves your fish; only the release animation needs the helper.\nDetails: " + str(log.path))
        return 1

if __name__ == "__main__":
    sys.exit(main())
