#!/usr/bin/env python3
"""Offline tests of tools/keep_release_helper.py (v2.1.0): log scanning rules, run loop, tap rules, log file, single-instance / stop / game-exit logic
against a FAKE Windows layer. The real Windows calls (ctypes) are NOT exercised here: run  keep_release_helper.exe --selftest  on Windows for those."""
import importlib.util, io, os, re, sys, tempfile, time
from pathlib import Path
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(HERE)
spec = importlib.util.spec_from_file_location("krh", os.path.join(ROOT, "tools", "keep_release_helper.py")); H = importlib.util.module_from_spec(spec); spec.loader.exec_module(H)
ok = fails = 0
def check(name, cond, info=""):
    global ok, fails
    if cond: ok += 1; print("PASS", name)
    else: fails += 1; print("FAIL", name, info)

T = Path(tempfile.mkdtemp(prefix="krh_"))
TAG = "[Fishing KEEP Scene v1.0.0]"
def mk(name="vise.log", text=""):
    p = T / name; p.write_bytes(text.encode()); return p
class Clock:
    def __init__(s): s.t = 1000.0
    def __call__(s): return s.t
def scanner(vodka, wall=None):
    c = Clock(); sc = H.Scanner(vodka, wall=wall or time.time, mono=c); return sc, c

# ---- scanning rules (same as the verified v1 helper)
d = T / "a"; d.mkdir(); log = d / "vise.log"; log.write_bytes(("old line\n" + TAG + " RELEASE_R_REQUEST | id=1\n").encode())
sc, c = scanner(d); sc.prime(); c.t += 3
check("scan: a request already in the log at start is never replayed", sc.poll() is None)
with open(log, "ab") as f: f.write((TAG + " RELEASE_R_REQUEST | id=2\n").encode())
c.t += 3; check("scan: a fresh request fires once, with its id", sc.poll() == "2")
c.t += 3; check("scan: ... and not again", sc.poll() is None)
with open(log, "ab") as f: f.write((TAG + " RELEASE_R_REQUEST | id=3\n").encode())
c.t += 1; check("scan: a second request within 4 s of the last tap is held back (throttle)", sc.poll() is None)
with open(log, "ab") as f: f.write((TAG + " RELEASE_R_REQUEST | id=4\n" + TAG + " RELEASE CONFIRMED | 1.2 s\n").encode())
c.t += 5; check("scan: a request already followed by RELEASE CONFIRMED in the same batch does not fire", sc.poll() is None)
with open(log, "ab") as f: f.write((TAG + " RELEASE_R_REQUEST | id=5\n" + TAG + " END | done\n").encode())
c.t += 5; check("scan: a request followed by END does not fire", sc.poll() is None)
with open(log, "ab") as f: f.write(b"[Fishing KEEP Scene v0.36.9] RELEASE_R_REQUEST | id=6\n")
c.t += 5; check("scan: the older v0.36.x label still matches", sc.poll() == "6")
with open(log, "ab") as f: f.write((TAG + " RELEASE_R_REQUEST | id=7").encode())
c.t += 5; check("scan: a half-written line (no newline yet) waits", sc.poll() is None)
with open(log, "ab") as f: f.write(b"\n")
c.t += 5; check("scan: ... and fires when the line is complete", sc.poll() == "7")
with open(log, "ab") as f: f.write((TAG + " RELEASE_R_REQUEST | id=8\n").encode())
old = time.time() - 30; os.utime(log, (old, old)); c.t += 5
check("scan: a batch whose file was last written more than 1 s ago never fires (delayed batch)", sc.poll() is None)
log.write_bytes(b"short\n" + (TAG + " RELEASE_R_REQUEST | id=9\n").encode()); c.t += 5
check("scan: a log that was replaced by a shorter one (new session) is read from the start", sc.poll() == "9")
log.write_bytes(("noise\n" + "[Fishing Business v1.0.0] RELEASE_R_REQUEST | id=1\n" + "[Fishing KEEP Scene v2.0.0] RELEASE_R_REQUEST | id=1\n").encode()); c.t += 5
check("scan: other labels never match (no accidental taps)", sc.poll() is None)
d2 = T / "b"; d2.mkdir(); sc2, c2 = scanner(d2); sc2.prime()
(d2 / "vise-20261216.log").write_bytes((TAG + " RELEASE_R_REQUEST | id=11\n").encode()); c2.t += 3
check("scan: a log file that appears after the helper started (the game's new session) is picked up", sc2.poll() == "11")

# ---- CPU: the folder listing is throttled
class CountDir:
    def __init__(s, real): s.real = real; s.n = 0
    def glob(s, pat): s.n += 1; return s.real.glob(pat)
cd = CountDir(d); sc3, c3 = scanner(d); sc3.vodka = cd
for _ in range(200): c3.t += 0.05; sc3.poll()
check("cpu: 200 polls over 10 s list the folder at most 6 times (not 200)", cd.n <= 6, cd.n)
check("cpu: the wait slice is 40-100 ms (about 20 wake-ups a second, each a file-size check)", 40 <= H.TICK_MS <= 100, H.TICK_MS)

# ---- tap rules with a fake Windows layer
class FakeWin:
    def __init__(s, script=None):
        s.fg = True; s.mods = False; s.keys = []; s.keyup_ok = True; s.keydown_ok = True; s.closed = []; s.messages = []
        s.script = list(script or []); s.found = []; s.waits = []
    def foreground_is(s, e): return s.fg
    def modifiers_down(s): return s.mods
    def send_r(s, f):
        s.keys.append(f); return (s.keydown_ok if f == 8 else s.keyup_ok)
    def find_process(s, e): return s.found.pop(0) if s.found else None
    def open_wait_handle(s, pid): return "H%d" % pid
    def close(s, h): s.closed.append(h)
    def wait(s, h, ms):
        s.waits.append((h, ms)); return s.script.pop(0) if s.script else "stop"
    def message(s, t): s.messages.append(t)
msgs = []
lg = lambda m: msgs.append(m)
w = FakeWin(); r = H.tap(w, "x", lg, sleep=lambda _: None)
check("tap: game in front, no key held: R down (scan code) then up", r and w.keys == [8, 0xA])
w = FakeWin(); w.fg = False; r = H.tap(w, "x", lg, sleep=lambda _: None)
check("tap: game not in front: nothing is sent", not r and w.keys == [])
w = FakeWin(); w.mods = True; r = H.tap(w, "x", lg, sleep=lambda _: None)
check("tap: R / a modifier held: nothing is sent", not r and w.keys == [])
w = FakeWin(); w.keyup_ok = False; msgs.clear(); r = H.tap(w, "x", lg, sleep=lambda _: None)
check("tap: a failed key-up is logged as a warning", w.keys == [8, 0xA] and any("key-up failed" in m for m in msgs))
w = FakeWin(); w.keydown_ok = False; r = H.tap(w, "x", lg, sleep=lambda _: None)
check("tap: a rejected key-down sends no key-up", not r and w.keys == [8])

# ---- run loop and process lifecycle (v2.1): a simulated clock and a simulated game that starts, is replaced and ends at chosen times
BASE = 1.7e9
class Sim:
    """procs: [(pid, start, end)]. The helper's clock is sim.t; waits advance it. hooks: {t: fn} run once when sim.t reaches t."""
    def __init__(s, procs, stop_at=None, hooks=None):
        s.t = 0.0; s.procs = procs; s.stop_at = stop_at; s.hooks = dict(hooks or {}); s.fg = True; s.mods = False; s.keys = []; s.closed = []; s.fgpath = "C:\\other.exe"
        s.waits = 0; s.finds = 0
    def alive(s, pid): return any(p == pid and a <= s.t < b for p, a, b in s.procs)
    def find_process(s, e):
        s.finds += 1
        for p, a, b in s.procs:
            if a <= s.t < b: return p
        return None
    def open_wait_handle(s, pid): return ("H", pid)
    def process_age(s, pid): return s.t - next(a for p, a, b in s.procs if p == pid)
    def close(s, h): s.closed.append(h)
    def foreground_is(s, e): return s.fg
    def foreground_path(s): return s.fgpath
    def modifiers_down(s): return s.mods
    def send_r(s, f): s.keys.append(f); return True
    def wait(s, h, ms):
        s.waits += 1; end = s.t + ms / 1000.0
        if h:
            ends = [b for p, a, b in s.procs if p == h[1] and b > s.t]
            if ends and min(ends) <= end: s.t = min(ends); return "game"
        if s.stop_at is not None and s.t < s.stop_at <= end: s.t = s.stop_at; return "stop"
        s.t = end
        for t in sorted(s.hooks):
            if s.t >= t: s.hooks.pop(t)()
        return "tick"
def touch(path, sim): os.utime(path, (BASE + sim.t, BASE + sim.t))
def scene(name, old_log=True):
    dd = T / name; dd.mkdir(exist_ok=True); lp_ = dd / "vise.log"; lp_.write_bytes(b"[INFO] old\n")
    return dd, lp_
def rq(lp_, sim, i, extra=""):
    with open(lp_, "ab") as f: f.write((TAG + " RELEASE_R_REQUEST | id=%d\n" % i + extra).encode())
    touch(lp_, sim)
def go(sim, dd, lp_, wait_seconds=900, old=True):
    if old: os.utime(lp_, (BASE - 5000, BASE - 5000))
    m = []
    sc_ = H.Scanner(dd, wall=lambda: BASE + sim.t, mono=lambda: sim.t); sc_.prime()
    rc_ = H.run(sim, sc_, "x", m.append, wait_seconds, mono=lambda: sim.t)
    return rc_, m, sc_
has = lambda m, t: any(t in x for x in m)

# the original behaviours
d4 = T / "c"; d4.mkdir(); (d4 / "vise.log").write_bytes(b"")
dd, lp_ = scene("r1"); sim = Sim([(4242, 5.0, 400.0)])
rc, m, _ = go(sim, dd, lp_)
check("run: waits for the game (polls every 2 s), finds it, and exits 0 once the game has really ended", rc == 0 and has(m, "waiting for the game to start") and has(m, "game found (pid 4242") and has(m, "the game session ended"), m)
check("run: exit happens only after the grace period (about 20 s after the process ended), not at once", 400 + H.GRACE_SECONDS <= sim.t <= 400 + H.GRACE_SECONDS + 2, sim.t)
check("run: the game handle is closed on exit", ("H", 4242) in sim.closed)
dd, lp_ = scene("r2"); sim = Sim([(7, -100.0, 9999.0)], stop_at=30.0); rc, m, _ = go(sim, dd, lp_)
check("run: a stop request ends it (and closes the game handle)", rc == 0 and has(m, "stop requested") and ("H", 7) in sim.closed and sim.t == 30.0)
dd, lp_ = scene("r3"); sim = Sim([], stop_at=10.0); rc, m, _ = go(sim, dd, lp_)
check("run: a stop request while still waiting for the game also ends it", rc == 0 and has(m, "stop requested"))
dd, lp_ = scene("r4"); sim = Sim([]); rc, m, _ = go(sim, dd, lp_)
check("run: gives up after 15 minutes without the game and exits 0", rc == 0 and has(m, "did not start within 15 minutes") and 900 <= sim.t <= 905, (sim.t, m[-2:]))
dd, lp_ = scene("r5"); sim = Sim([(9, -100.0, 400.0)], hooks={50.0: lambda: rq(lp_, sim, 21)}); rc, m, _ = go(sim, dd, lp_)
check("run: one fresh KEEP request while the game runs sends exactly one R tap", sim.keys == [8, 0xA] and has(m, "fresh KEEP request id=21") and has(m, "request id=21 read from vise.log"), (sim.keys, m))

# THE BUG: vise.log 2026-12-17 / keep_helper.log 06:46:08 and 06:52:19: the helper found a process, it ended 0.13-0.20 s later, the helper exited, the request went unanswered
dd, lp_ = scene("r6"); sim = Sim([(4560, 0.0, 0.2), (23500, 6.0, 900.0)], hooks={100.0: lambda: rq(lp_, sim, 1)})
rc, m, _ = go(sim, dd, lp_); sim2_t = sim.t
check("BUG: a first process that ends 0.2 s after it was found is a temporary startup process, and the helper does NOT exit", has(m, "game found (pid 4560") and has(m, "a temporary startup process") and not has(m, "the game session ended: no game") or sim.t > 100, m)
check("BUG: the real game process (started 6 s later) is found and watched", has(m, "game found (pid 23500"), m)
check("BUG: the KEEP request of the real session is answered with exactly one R tap", sim.keys == [8, 0xA] and has(m, "fresh KEEP request id=1"), (sim.keys, m))
check("BUG: the helper stays until the real game ends and then leaves after the grace period", rc == 0 and has(m, "the game session ended") and 900 + H.GRACE_SECONDS <= sim.t <= 900 + H.GRACE_SECONDS + 2, (sim.t, m))
check("lifecycle summary is written on exit", has(m, "lifecycle summary | game found 2 time(s), temporary startup processes 1, replacements taken over 0, KEEP requests 1, R taps sent 1"), m[-2:])
# the same with the helper started BEFORE the game (the launcher order): the temporary process appears while the helper waits
dd, lp_ = scene("r7"); sim = Sim([(11, 3.0, 4.3), (12, 7.5, 300.0)], hooks={60.0: lambda: rq(lp_, sim, 1)}); rc, m, _ = go(sim, dd, lp_)
check("launcher order: helper waiting, a temporary process appears and ends, the real one follows: answered once, no early exit", sim.keys == [8, 0xA] and has(m, "game found (pid 12") and has(m, "temporary startup process") and rc == 0, (sim.keys, m))
# a replacement that takes much longer than the quick look: back to waiting, then found
dd, lp_ = scene("r7b"); sim = Sim([(11, 0.0, 0.15), (12, 1.5, 300.0)], hooks={60.0: lambda: rq(lp_, sim, 1)}); rc, m, _ = go(sim, dd, lp_)
check("a replacement within 2 s of the temporary process is taken over at once", has(m, "game process taken over: pid 11 -> pid 12") and has(m, "replacement of a temporary startup process") and sim.keys == [8, 0xA], (sim.keys, m))
dd, lp_ = scene("r8"); sim = Sim([(11, 0.0, 0.15), (12, 90.0, 400.0)], hooks={150.0: lambda: rq(lp_, sim, 3)}); rc, m, _ = go(sim, dd, lp_)
check("a slow replacement (90 s): the helper waits for the game again instead of exiting, then answers", has(m, "no other game process yet: waiting for the game to start") and has(m, "game found (pid 12") and sim.keys == [8, 0xA], (sim.keys, m))
dd, lp_ = scene("r9"); sim = Sim([(11, 0.0, 0.15)]); rc, m, _ = go(sim, dd, lp_)
check("only a temporary process and no game: gives up after the 15 minute wait (counted from the moment it vanished)", rc == 0 and has(m, "did not start within 15 minutes") and sim.t >= 900, sim.t)
# replacement of a session process within the grace period
dd, lp_ = scene("r10"); sim = Sim([(1, -300.0, 50.0), (2, 52.0, 600.0)], hooks={200.0: lambda: rq(lp_, sim, 4)}); rc, m, _ = go(sim, dd, lp_)
check("a long-running process replaced after 2 s: taken over (process replacement), the later request is answered", has(m, "taken over: pid 1 -> pid 2") and has(m, "process replacement") and sim.keys == [8, 0xA], (sim.keys, m))
# the session truly ends: closing the game, then nothing
dd, lp_ = scene("r11"); sim = Sim([(1, -300.0, 50.0)]); rc, m, _ = go(sim, dd, lp_)
check("a real game close: confirmed after the grace period, exit 0 (the helper never lingers)", rc == 0 and has(m, "no game process for") and 70 <= sim.t <= 73, (sim.t, m))
# the process ended but VISE is still writing: not over
dd, lp_ = scene("r12")
def keep_touching(sim_):
    def f():
        touch(lp_, sim_)
        if sim_.t < 100: sim_.hooks[sim_.t + 1.0] = f
    return f
os.utime(lp_, (BASE, BASE)); sim = Sim([(1, -300.0, 50.0)]); sim.hooks[1.0] = keep_touching(sim)
rc, m, _ = go(sim, dd, lp_, old=False)
check("process gone but a VISE log is still being written: the helper keeps waiting and says why, then exits when the log goes quiet", has(m, "a VISE log was written") and has(m, "still waiting") and rc == 0 and sim.t >= 100 + H.GRACE_SECONDS - 1, (sim.t, m))
# a request that arrives while the process is being confirmed is still answered
dd, lp_ = scene("r13"); sim = Sim([(1, -300.0, 50.0)], hooks={55.0: lambda: rq(lp_, sim, 6)}); rc, m, _ = go(sim, dd, lp_)
check("a KEEP request during the confirmation window is answered (the helper is not blind while it confirms)", sim.keys == [8, 0xA] and has(m, "fresh KEEP request id=6"), (sim.keys, m))
# stop during the confirmation
dd, lp_ = scene("r14"); sim = Sim([(1, -300.0, 50.0)], stop_at=60.0); rc, m, _ = go(sim, dd, lp_)
check("a stop request during the confirmation window ends it at once", rc == 0 and has(m, "stop requested") and sim.t == 60.0, (sim.t, m))
# safety checks are untouched and now explain themselves
dd, lp_ = scene("r15"); sim = Sim([(1, -300.0, 400.0)], hooks={40.0: lambda: rq(lp_, sim, 7)}); sim.fg = False
rc, m, _ = go(sim, dd, lp_)
check("foreground check: the game not in front sends nothing and the log names the front window", sim.keys == [] and has(m, "SKIP: no R tap sent: the game window is not in front (front window: other.exe)"), m)
dd, lp_ = scene("r16"); sim = Sim([(1, -300.0, 400.0)], hooks={40.0: lambda: rq(lp_, sim, 8)}); sim.mods = True
rc, m, _ = go(sim, dd, lp_)
check("input safety: a held R / Shift / Ctrl / Alt / Windows key sends nothing and the log says so", sim.keys == [] and has(m, "key is held"), m)
# duplicate protection
dd, lp_ = scene("r17"); sim = Sim([(1, -300.0, 400.0)], hooks={40.0: lambda: rq(lp_, sim, 9), 41.0: lambda: rq(lp_, sim, 10), 70.0: lambda: rq(lp_, sim, 11)}); rc, m, _ = go(sim, dd, lp_)
check("duplicate protection: a second request 1 s after a tap is held back and logged; a later one is answered", sim.keys == [8, 0xA, 8, 0xA] and has(m, "request id=10") and has(m, "held back: less than 4 s after the last tap"), (sim.keys, m))
d6 = T / "e"; d6.mkdir(); lg6 = d6 / "vise.log"; lg6.write_bytes(b"x" * 200 + b"\n" + (TAG + " RELEASE_R_REQUEST | id=5\n").encode())
scx = H.Scanner(d6, wall=time.time, mono=Clock()); scx.prime(); scx.state = {}; scx.mono.t += 5
check("duplicate protection: the first read of request id=5 returns it", scx.poll() == "5")
lg6.write_bytes((TAG + " RELEASE_R_REQUEST | id=5\n").encode()); scx.mono.t += 6
check("duplicate protection: the same request re-read from a rewritten file is never answered twice (and the log says so)", scx.poll() is None and any("already answered once" in e for e in scx.events), scx.events)
dd, lp_ = scene("r18"); sim = Sim([(1, -300.0, 400.0)], hooks={40.0: lambda: rq(lp_, sim, 12, TAG + " END | done\n")}); rc, m, _ = go(sim, dd, lp_)
check("a request already followed by END in the same batch is not answered, and the log says why", sim.keys == [] and has(m, "the scene had already ended in the same batch"), m)
dd, lp_ = scene("r19"); sim = Sim([(1, -300.0, 400.0)]); lp2_ = []
def late():
    with open(lp_, "ab") as f: f.write((TAG + " RELEASE_R_REQUEST | id=13\n").encode())
    os.utime(lp_, (BASE + sim.t - 30, BASE + sim.t - 30))
sim.hooks[40.0] = late; rc, m, _ = go(sim, dd, lp_)
check("a delayed batch (file written 30 s ago) is never answered late, and the log says why", sim.keys == [] and has(m, "the batch was written"), m)
# CPU: the process list is looked at only while confirming, never while the game is simply running
dd, lp_ = scene("r20"); sim = Sim([(1, -300.0, 10000.0)], stop_at=600.0); rc, m, _ = go(sim, dd, lp_)
check("cpu: while the game just runs, the process list is not scanned (one look at start)", sim.finds == 1, sim.finds)

# ---- log file
lp2 = T / "logs" / "deep" / "keep_helper.log"; L = H.Log(lp2); L("hello")
check("log: creates its folder and writes a time-stamped line", lp2.is_file() and re.match(r"\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3}  hello", lp2.read_text()))
lp2.write_text("x" * (H.MAX_LOG_BYTES + 10)); L2 = H.Log(lp2); L2("after")
check("log: a file over the size cap is kept as .old and a fresh one started", (lp2.with_suffix(".log.old")).is_file() and lp2.read_text().strip().endswith("after") and lp2.stat().st_size < 1000)
bad = H.Log("/proc/definitely/not/writable/x.log"); bad("must not raise"); check("log: an unwritable log location never raises", True)

# ---- selftest with PyInstaller one-file parent / child processes (fake Windows layer)
class STWin:
    def __init__(s, procs, mutex_ok=True, dup=True, stop_ok=True):
        s.procs = procs; s.mutex_ok = mutex_ok; s.dup = dup; s.stop_ok = stop_ok; s.stopped = False
    def acquire_mutex(s): return s.mutex_ok
    def second_mutex_refused(s): return s.dup
    def create_stop_event(s): return True
    def find_processes(s, e): return list(s.procs)
    def open_wait_handle(s, pid): return "H"
    def process_age(s, pid): return 5.0
    def wait(s, h, ms): return "tick" if h else ("stop" if s.stopped else "tick")
    def close(s, h): pass
    def signal_stop(s): s.stopped = True; return s.stop_ok
def st(procs, **kw):
    out = []; real = os.getpid; os.getpid = lambda: 200
    try: rc = H.selftest(STWin(procs, **kw), out.append)
    finally: os.getpid = real
    return rc, "\n".join(out)
rc, txt = st([(100, 50), (200, 100)]); check("selftest: one-file exe (bootloader parent 100 + child 200, same image path) passes", rc == 0 and "SELFTEST PASS" in txt and "bootloader parent: yes" in txt, txt)
rc, txt = st([(200, 100)]); check("selftest: a plain process (python script, or a one-folder exe) passes", rc == 0 and "bootloader parent: no" in txt, txt)
rc, txt = st([(200, 100), (300, 200)]); check("selftest: a child process with the same image also passes", rc == 0, txt)
rc, txt = st([(200, 100), (999, 1)]); check("selftest: an unrelated second process with the same image path fails (and says so)", rc == 1 and "stranger" in txt and "FAILED" in txt, txt)
rc, txt = st([(100, 50)]); check("selftest: this process missing from the list fails", rc == 1 and "found by the full path" in txt and "FAILED" in txt, txt)
rc, txt = st([(200, 100)], mutex_ok=False); check("selftest: another helper already holding the mutex fails the mutex check", rc == 1, txt)
rc, txt = st([(200, 100)], dup=False); check("selftest: a mutex that would not refuse a second copy fails", rc == 1, txt)
check("selftest: a timeout on a running process handle means no CPU spin (tick) and the log ends with PASS/FAIL", txt.strip().splitlines()[-1].startswith("SELFTEST"))

# ---- main() on this (non-Windows) machine and argument handling
buf = io.StringIO(); so = sys.stdout; sys.stdout = buf
try: rc = H.main(["--version"])
finally: sys.stdout = so
check("main: --version prints the version and returns 0", rc == 0 and "2.1.0" in buf.getvalue())
buf = io.StringIO(); sys.stdout = buf
try: rc = H.main(["--vodka", str(T), "--exe", str(T / "none.exe")])
finally: sys.stdout = so
check("main: off Windows it refuses cleanly (exit 2, no traceback)", rc == 2 and "Windows only" in buf.getvalue())
se = sys.stderr; sys.stdout = None; sys.stderr = None
try: rc = H.main(["--bogus"])
finally: sys.stdout = so; sys.stderr = se
check("main: a windowless process (no stdout / stderr) survives a bad argument without crashing", rc == 2)

# ---- source rules (the promises made to the player)
src = open(os.path.join(ROOT, "tools", "keep_release_helper.py"), encoding="utf-8").read()
code = "\n".join(l for l in src.split("\n") if not l.lstrip().startswith("#"))
for bad_word, why in (("winreg", "no registry (no startup entry)"), ("schtasks", "no scheduled task"), ("RunOnce", "no startup entry"), ("CurrentVersion\\\\Run", "no startup entry"),
                      ("socket", "no network"), ("urllib", "no network"), ("import requests", "no network"), ("http", "no network"), ("runas", "no elevation"),
                      ("ShellExecute", "no elevation / launching"), ("subprocess", "starts no other program"), ("WriteProcessMemory", "no memory access"), ("ReadProcessMemory", "no memory access"),
                      ("VirtualAllocEx", "no injection"), ("CreateRemoteThread", "no injection"), ("LoadLibrary", "no injection")):
    check("promise: the helper has no %s (%s)" % (bad_word, why), bad_word not in code)
check("promise: process access is limited to query + wait (0x1000 | SYNCHRONIZE), never write / read memory", "0x00100000 | 0x1000" in src and "0x1000, False" in src and "PROCESS_ALL_ACCESS" not in src and "0x1F0FFF" not in src)
check("promise: nothing is printed to a console while it runs (only --version / the non-Windows refusal print)", len(re.findall(r"\bprint\(", code)) == 2)
check("the request / stop patterns are the same text as the verified v1 helper", "RELEASE_R_REQUEST \\| id=(\\d+)\\s*$" in src and "(END \\||RELEASE CONFIRMED \\|)" in src)
check("single instance and stop use per-user (Local\\) names", H.MUTEX_NAME.startswith("Local\\") and H.STOP_EVENT_NAME.startswith("Local\\"))
print("\n%d passed, %d failed" % (ok, fails)); sys.exit(1 if fails else 0)
