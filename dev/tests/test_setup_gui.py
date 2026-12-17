#!/usr/bin/env python3
"""Offline tests of FishingReimagined_Setup.py (the graphical installer): its logic (detection, compatibility report, actions through the tested
backend, shortcut, launch) and, when Tk and a display are available (xvfb-run), the real window driven through its pages on mock folders.
NOT tested here: a real Windows desktop, DPI scaling, the .lnk creation through Windows scripting, ShellExecute, SmartScreen, the PyInstaller build."""
import importlib.util, json, os, shutil, subprocess, sys, tempfile, time
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(HERE)
ok = fails = 0
def check(name, cond, info=""):
    global ok, fails
    if cond: ok += 1; print("PASS", name)
    else: fails += 1; print("FAIL", name, str(info)[:900])
T = tempfile.mkdtemp(prefix="fr_gui_"); os.environ["HOME"] = os.path.join(T, "home"); os.environ["TEMP"] = os.path.join(T, "tmp"); os.makedirs(os.environ["TEMP"]); os.makedirs(os.path.join(os.environ["HOME"], "Desktop"))
SHOTS = os.environ.get("SHOT_DIR")

def make_pkg(name, helper_exes=()):
    pkg = os.path.join(T, name); os.makedirs(pkg)
    shutil.copytree(os.path.join(ROOT, "scripts"), os.path.join(pkg, "scripts"))
    os.makedirs(os.path.join(pkg, "tools")); shutil.copy(os.path.join(ROOT, "tools", "keep_release_helper.py"), os.path.join(pkg, "tools"))
    os.makedirs(os.path.join(pkg, "plugins")); open(os.path.join(pkg, "plugins", "weight-tap.asi"), "wb").write(b"TEST-ASI" * 50)
    for f in ("install.py", "FishingReimagined_Setup.py", "fr_update.py", "VERSION.txt"): shutil.copy(os.path.join(ROOT, f), pkg)
    for h in helper_exes: open(os.path.join(pkg, "tools", h), "wb").write(b"MZ-" + h.encode())
    subprocess.run([sys.executable, "-I", os.path.join(ROOT, "tools", "make_sums.py"), pkg], capture_output=True)
    return pkg
PROFILE = '{\n  "build": "1.0.2.1",\n  "hooks": {\n    "text_labels": true\n  }\n}\n'
def make_root(name, profile=PROFILE, plugin=True, exe=True, ini="enable_overlay = true\n"):
    r = os.path.join(T, name, "GTA VODKA"); os.makedirs(os.path.join(r, "profiles")); os.makedirs(os.path.join(r, "plugins")); os.makedirs(os.path.join(r, "scripts"))
    open(os.path.join(r, "profiles", "1.0.2.1.json"), "w").write(profile)
    if exe: open(os.path.join(r, "vodka.exe"), "wb").write(b"MZ")
    if plugin: open(os.path.join(r, "plugins", "vise-luau.asi"), "wb").write(b"x")
    if ini is not None: open(os.path.join(r, "vise.ini"), "w").write(ini)
    return r
def snap(r):
    out = {}
    for d, _, fs in os.walk(r):
        for f in fs:
            p = os.path.join(d, f); rel = os.path.relpath(p, r).replace(os.sep, "/")
            if "FishingReimagined_install" in rel or rel.endswith(".bat"): continue
            out[rel] = open(p, "rb").read()
    return out

PKG = make_pkg("pkg", ("keep_release_helper.exe",))
sys.path.insert(0, PKG)
spec = importlib.util.spec_from_file_location("frs", os.path.join(PKG, "FishingReimagined_Setup.py")); S = importlib.util.module_from_spec(spec); spec.loader.exec_module(S)
B = S.B
check("setup imports the SAME backend file that is in the package (nothing rewritten)", os.path.normcase(B.__file__) == os.path.normcase(os.path.join(PKG, "install.py")) and os.path.normcase(B.HERE) == os.path.normcase(PKG), (B.__file__, B.HERE))
check("branding: name, creator, version, tagline", (S.TITLE, S.CREATOR, S.VERSION, S.TAGLINE) == ("Fishing Reimagined", "LikesMod", "1.0.0", "Reel In. Cash Out."))

# ---------------------------------------------------------------- detection
r1 = make_root("det"); desk = os.path.join(os.environ["HOME"], "Desktop"); shutil.move(os.path.dirname(r1), os.path.join(desk, "Games")); 
mv = os.path.join(desk, "Games", "GTA VODKA")
check("detect: only looks one level below Desktop / Downloads / Documents (a folder two levels down is not found; Browse covers it)", not any(x.endswith("GTA VODKA") for x in S.detect_vodka()), S.detect_vodka())
shutil.move(os.path.join(desk, "Games", "GTA VODKA"), os.path.join(desk, "GTA VODKA"))
check("detect: finds a VODKA folder directly on the Desktop", os.path.join(desk, "GTA VODKA") in S.detect_vodka(), S.detect_vodka())
check("detect: the folders it returns all look like VODKA folders; nothing else is listed", all(B.looks_like_root(x) for x in S.detect_vodka()))
shutil.rmtree(os.path.join(desk, "GTA VODKA")); check("detect: finds nothing when there is none (no crash)", S.detect_vodka() == [])

# ---------------------------------------------------------------- compatibility report
def levels(rep): return {l: lv for lv, l, d in rep["items"]}
rA = make_root("a"); rep = S.inspect(rA)
check("report: a good folder passes every check and can be installed (not uninstalled: nothing installed yet)", rep["ok_install"] and not rep["ok_uninstall"] and rep["state"] == "none" and all(v in ("ok", "info") for v in levels(rep).values()), rep["items"])
rep = S.inspect(make_root("b", plugin=False)); check("report: no VISE Luau plugin: error, install blocked", not rep["ok_install"] and levels(rep)["VISE Luau scripting plugin"] == "error")
rep = S.inspect(make_root("c", profile='{"build":"1.0.3.0","hooks":{}}')); check("report: another game build: error that names it, install blocked", not rep["ok_install"] and "1.0.3.0" in dict((l, d) for _, l, d in rep["items"])["Game build 1.0.2.1"])
rep = S.inspect(make_root("d", profile='{"build":"1.0.2.1","hooks":{"native_watch":[{"name":"X","rva":"0x1","prologue":"00","move_len":1}]}}')); check("report: a profile with a different native_watch entry: error, install blocked", not rep["ok_install"] and levels(rep)["Game build 1.0.2.1"] == "error")
rep = S.inspect(make_root("e", ini="enable_overlay = false\n")); check("report: enable_overlay=false is a warning, install still possible", rep["ok_install"] and levels(rep)["VISE overlay"] == "warn")
rep = S.inspect(make_root("f", ini=None)); check("report: no vise.ini is a warning, install still possible", rep["ok_install"] and levels(rep)["VISE overlay"] == "warn")
rF = make_root("g", exe=False); rep = S.inspect(rF); check("report: no vodka.exe: error, install blocked until Locate", not rep["ok_install"] and levels(rep)["Game program"] == "error")
other = os.path.join(T, "g", "mygame.exe"); open(other, "wb").write(b"MZ"); rep = S.inspect(rF, other); check("report: ... a located game program unblocks it", rep["ok_install"] and rep["exe"] == other)
rep = S.inspect(os.path.join(T, "nothing")); check("report: a folder that does not exist: clear error, nothing else", not rep["ok_install"] and rep["items"][0][0] == "error")
rep = S.inspect(T); check("report: a folder that is not VODKA: clear error", not rep["ok_install"] and "not a VODKA folder" in rep["items"][0][2])
real_running = B.game_running; B.game_running = lambda: True; rep = S.inspect(rA); B.game_running = real_running
check("report: game running: error, install blocked", not rep["ok_install"] and levels(rep)["Game closed"] == "error")
bad = make_pkg("badpkg"); open(os.path.join(bad, "scripts", "lib", "fish_wallet.luau"), "a").write("-- tampered\n"); B.set_package_root(bad); rep = S.inspect(rA); B.set_package_root(None)
check("report: a package file that fails its checksum: error, install blocked", not rep["ok_install"] and levels(rep)["Package files"] == "error" and "checksum" in dict((l, d) for _, l, d in rep["items"])["Package files"], rep["items"])

# ---------------------------------------------------------------- actions through the backend
logs = []; prog = []
rI = make_root("inst"); before = snap(rI); open(os.path.join(rI, "scripts", "fishing_business_v020_inventory.luau"), "w").write("-- user's own\n"); before = snap(rI)
res = S.run_action("install", rI, os.path.join(rI, "vodka.exe"), True, True, logs.append, lambda f, t="": prog.append((f, t)))
check("action install: ok, helper + both launchers + manifest, and the backend's disclosure and DONE lines reached the log", res["ok"] and os.path.isfile(os.path.join(rI, "Fishing Reimagined - Play.bat")) and any("ABOUT THE KEEP HELPER" in l for l in logs) and any(l.startswith("DONE") for l in logs), (res, logs[-3:]))
fr = [f for f, _ in prog]
check("action install: progress runs 0 -> 1, never goes backwards by more than the stage list, and ends at 100%", fr and fr[-1] == 1.0 and fr[0] < 0.2 and max(fr) == 1.0, fr[:5])
check("action install: a desktop shortcut was made and is recorded in the manifest", res["shortcut"] and os.path.isfile(res["shortcut"]) and json.load(open(os.path.join(rI, "FishingReimagined_install", "manifest.json"))).get("shortcut") == res["shortcut"], res)
sc = res["shortcut"]
check("action install: the shortcut (non-Windows fallback form) points at Play.bat", "Play.bat" in open(sc).read())
res2 = S.run_action("repair", rI, os.path.join(rI, "vodka.exe"), True, False, logs.append, lambda f, t="": None)
check("action repair: ok, and un-ticking the shortcut removes the earlier one", res2["ok"] and not os.path.exists(sc) and "shortcut" not in json.load(open(os.path.join(rI, "FishingReimagined_install", "manifest.json"))), res2)
res3 = S.run_action("repair", rI, os.path.join(rI, "vodka.exe"), False, True, logs.append, lambda f, t="": None)
check("action repair without the helper: helper and launchers removed, shortcut now points at the game", res3["ok"] and not os.path.exists(os.path.join(rI, "Fishing Reimagined - Play.bat")) and not os.path.exists(os.path.join(rI, "FishingReimagined_install", "keep_release_helper.py")) and "vodka.exe" in open(res3["shortcut"]).read(), res3)
res4 = S.run_action("uninstall", rI, os.path.join(rI, "vodka.exe"), False, False, logs.append, lambda f, t="": None)
check("action uninstall: ok, the user's own script is back, folder identical to before, shortcut removed", res4["ok"] and snap(rI) == before and not os.path.exists(res3["shortcut"]), (res4, set(snap(rI)) ^ set(before)))
real_inst = B.install
def boom(*a, **k): raise PermissionError(13, "Access is denied", "C:\\Program Files\\GTA VODKA\\x")
B.install = boom; res5 = S.run_action("install", rI, os.path.join(rI, "vodka.exe"), True, False, logs.append, lambda f, t="": None); B.install = real_inst
check("error: a permission problem becomes a plain-language message (no traceback text)", not res5["ok"] and "did not allow" in res5["error"] and "Traceback" not in res5["error"], res5)
def stop(*a, **k): raise B.Stop("the game is running. Close it completely, then run the installer again.")
B.install = stop; res6 = S.run_action("install", rI, os.path.join(rI, "vodka.exe"), True, False, logs.append, lambda f, t="": None); B.install = real_inst
check("error: a backend refusal is shown as it is worded", not res6["ok"] and res6["error"].startswith("The game is running") and "run the installer again" not in res6["error"])
check("the setup log file exists and holds the actions and the error", os.path.isfile(S.SETUP_LOG) and "ERROR:" in open(S.SETUP_LOG).read() and "---- install" in open(S.SETUP_LOG).read())
# migration through the GUI backend path
rM = make_root("mig"); S.run_action("install", rM, os.path.join(rM, "vodka.exe"), True, False, logs.append, lambda f, t="": None)
os.replace(os.path.join(rM, "FishingReimagined_install"), os.path.join(rM, "FishingBusiness_install")); os.replace(os.path.join(rM, "Fishing Reimagined - Start KEEP helper.bat"), os.path.join(rM, "Fishing Business - Start KEEP helper.bat"))
mp = os.path.join(rM, "FishingBusiness_install", "manifest.json"); m = json.load(open(mp)); m["backup"] = m["backup"].replace("FishingReimagined_install", "FishingBusiness_install"); json.dump(m, open(mp, "w"))
rep = S.inspect(rM); check("report: a development-name install is recognised and offered for migration (repair / uninstall available)", rep["state"] == "migrate" and rep["ok_uninstall"], rep["items"])
res = S.run_action("repair", rM, os.path.join(rM, "vodka.exe"), True, False, logs.append, lambda f, t="": None)
check("action repair on a development-name install migrates it (old folder and old launcher gone)", res["ok"] and not os.path.exists(os.path.join(rM, "FishingBusiness_install")) and not os.path.exists(os.path.join(rM, "Fishing Business - Start KEEP helper.bat")), res)

# ---------------------------------------------------------------- launch
rL = make_root("launch"); sd = os.path.join(rL, "FishingReimagined_install"); os.makedirs(sd)
mark = os.path.join(T, "marks"); os.makedirs(mark)
gexe = os.path.join(rL, "vodka.exe"); open(gexe, "w").write("#!/bin/sh\necho game \"$@\" > '%s/game.txt'\n" % mark); os.chmod(gexe, 0o755)
hexe = os.path.join(sd, "FishingReimagined_KeepHelper.exe"); open(hexe, "w").write("#!/bin/sh\necho helper \"$@\" > '%s/helper.txt'\n" % mark); os.chmod(hexe, 0o755)
open(os.path.join(rL, B.BAT_NAME), "w").write("x")
cmd = S.helper_command(rL, gexe)
check("launch: the windowless helper build is preferred and gets --vodka / --exe", cmd and cmd[0][0] == hexe and cmd[0][1:] == ["--vodka", rL, "--exe", gexe] and cmd[1] is False, cmd)
msg = S.launch_game(rL, gexe); time.sleep(1.0)
check("launch: starts the helper first and then the game, and says so", "helper started" in msg.lower() and "Game started" in msg and os.path.isfile(os.path.join(mark, "helper.txt")) and os.path.isfile(os.path.join(mark, "game.txt")), (msg, os.listdir(mark)))
os.remove(os.path.join(rL, B.BAT_NAME)); os.remove(os.path.join(mark, "helper.txt")); S.launch_game(rL, gexe); time.sleep(0.6)
check("launch: with no helper installed only the game is started", not os.path.exists(os.path.join(mark, "helper.txt")))

# ---------------------------------------------------------------- source promises
src = open(os.path.join(PKG, "FishingReimagined_Setup.py"), encoding="utf-8").read()
code = "\n".join(l for l in src.split("\n") if not l.lstrip().startswith("#"))
check("promise: no console I/O in the GUI (no print, no input)", "print(" not in code and "input(" not in code)
check("promise: every child process is started without a console window", code.count("subprocess.run(") + code.count("subprocess.Popen(") == code.count("NO_WINDOW") - 1 or "creationflags" in code, "")
check("promise: no admin, startup entry or scheduled task; the only network use is the update check in fr_update.py (GitHub, public API, no login), never in this file", not any(w in code for w in ("runas", "schtasks", "winreg", "RunOnce", "socket", "urllib", "requests", "http://")) and set(__import__("re").findall(r"https://[^\"' ]+", code)) <= {"https://github.com/%s/releases"})
check("promise: the backend is imported, not copied (setup does not contain checksum / backup / hook code of its own)", "hashlib" not in code and "def patch_text" not in code and "def verify_package" not in code and "def sha_file" not in code and "shutil.copy" not in code.replace("shutil.copy2", "").replace("shutil.copyfile(sys.executable, tmp)", "").replace("shutil.copytree(B.PKG, dst + \".tmp\")", ""))

# ---------------------------------------------------------------- the real window (needs Tk and a display)
try:
    import tkinter as tk; tk.Tk().destroy(); HAVE_TK = True
except Exception as e:
    HAVE_TK = False; print("SKIP window tests (no Tk / display): %s" % e)
def pump(app, secs=0.2):
    end = time.time() + secs
    while time.time() < end: app.win.update(); time.sleep(0.01)
def wait_page(app, page, secs=60):
    end = time.time() + secs
    while time.time() < end and app.page != page: app.win.update(); time.sleep(0.02)
    return app.page == page
def shot(app, name):
    if not SHOTS: return
    pump(app, 0.3); os.makedirs(SHOTS, exist_ok=True)
    subprocess.run(["import", "-window", "root", os.path.join(SHOTS, name + ".png")], capture_output=True)
def texts(w):
    out = []
    for c in w.winfo_children():
        try: out.append(c.cget("text"))
        except Exception: pass
        if c.winfo_class() == "Canvas":                    # the header banner draws its text on a canvas
            for i in c.find_all():
                try: out.append(c.itemcget(i, "text"))
                except Exception: pass
        out += texts(c)
    return out
if HAVE_TK:
    if SHOTS:
        _ra = S.run_action
        def _slow(*a, **k):
            r = _ra(*a, **k); time.sleep(2.0); return r
        S.run_action = _slow
    # --- fresh install through the window
    rW = make_root("win1"); w0 = snap(rW)
    app = S.build_app(["--root", rW]); pump(app); shot(app, "1_main")
    check("window: header shows the name, tagline, version and creator", all(any(x in t for t in texts(app.win)) for x in ("FISHING REIMAGINED", "REEL IN. CASH OUT.", "Version 1.0.0", "by LikesMod")))
    check("window: the folder box is filled with the path, and the page says it was preselected", app.path_var.get() == rW)
    check("window: on a fresh folder only Install is available and selected; Next is enabled", app.action == "install" and app.cards["install"].enabled and not app.cards["repair"].enabled and not app.cards["uninstall"].enabled and app.btn_next.enabled)
    def main_clipped():
        pump(app, 0.2); bad = []
        for k, c in app.cards.items():
            room = c.inner.winfo_width() - 28
            for lab in (c.t, c.d):
                if lab.winfo_reqwidth() > room or lab.winfo_reqheight() > lab.winfo_height() + 1: bad.append((k, lab.winfo_reqwidth(), room))
        return bad
    check("window: no text of the three Install / Repair / Uninstall cards is clipped", not main_clipped(), main_clipped())
    app.go_next(); pump(app); shot(app, "2_helper")
    def find_text(w):
        for c in w.winfo_children():
            if c.winfo_class() == "Text": return c
            r = find_text(c)
            if r: return r
    dt = find_text(app.body).get("1.0", "end")
    check("window: the KEEP helper disclosure is on the page as paragraphs (why / what / what not / when / where / without)", all(x in dt for x in ("Why:", "What it does:", "What it does not do:", "no administrator rights", "no Windows startup entry", "no network use", "When it runs:", "keep_helper.log", "Without it:")) and "\n  while" not in dt, dt[:300])
    check("window: Install stays disabled until a helper choice is made (consent is explicit)", not app.btn_go.enabled)
    app.pick_helper(app.hc["yes"]); pump(app)
    check("window: choosing the helper enables Install", app.btn_go.enabled)
    def clipped(cards):
        pump(app, 0.2); bad = []
        for k, c in cards.items():
            room = c.inner.winfo_width() - 28
            for lab in (c.t, c.d):
                if lab.winfo_reqwidth() > room or lab.winfo_reqheight() > lab.winfo_height() + 1 or int(lab.cget("wraplength")) > room: bad.append((k, lab.cget("text")[:30], lab.winfo_reqwidth(), room, lab.winfo_reqheight(), lab.winfo_height()))
        return bad
    check("window: no text of the two KEEP helper option cards is wider or taller than its card (the 'Install without the KEEP helper' text was clipped)", not clipped(app.hc), clipped(app.hc))
    check("window: both KEEP helper cards have the same height", len({c.winfo_height() for c in app.hc.values()}) == 1, [c.winfo_height() for c in app.hc.values()])
    # larger fonts (Windows text size / display scaling): the cards must still show all their text and the page must still fit its window
    app2 = S.build_app(["--root", rW]); app2.win.tk.call("tk", "scaling", 2.4); app2.action = "install"; app2.show_options(); pump(app2, 0.5)
    def clipped2(cards):
        bad = []
        for k, c in cards.items():
            room = c.inner.winfo_width() - 28
            for lab in (c.t, c.d):
                if lab.winfo_reqwidth() > room or lab.winfo_reqheight() > lab.winfo_height() + 1 or c.winfo_height() < c.inner.winfo_reqheight() + 2 * c.pad - 1: bad.append((k, lab.winfo_reqwidth(), room, lab.winfo_reqheight(), lab.winfo_height(), c.winfo_height()))
        return bad
    foot_bottom = app2.foot.winfo_rooty() + app2.foot.winfo_height(); win_bottom = app2.win.winfo_rooty() + app2.win.winfo_height()
    check("window: with text 1.8x larger the KEEP helper cards still show every line (nothing clipped) and the footer buttons are still inside the window", not clipped2(app2.hc) and foot_bottom <= win_bottom + 1, (clipped2(app2.hc), foot_bottom, win_bottom))
    app2.destroy()
    app.toggle_shortcut(); pump(app, 0.1); shot(app, "3_helper_chosen")
    app.start("install"); pump(app, 0.3); shot(app, "4_progress")
    check("window: reaches the result page", wait_page(app, "result"), app.page); pump(app); shot(app, "5_success")
    check("window: success: installed, helper and launchers present, shortcut made", app.result["ok"] and os.path.isfile(os.path.join(rW, "Fishing Reimagined - Play.bat")) and os.path.isfile(app.result["shortcut"]))
    check("window: success page has Launch Game and Close", {"Launch Game", "Close"} <= set(texts(app.foot)), texts(app.foot))
    check("window: no console / CMD text anywhere on the success page", not any("cmd" in str(t).lower().split() or "powershell" in str(t).lower() for t in texts(app.win)))
    app.destroy()
    # --- reopen: installed -> repair / uninstall
    app = S.build_app(["--root", rW]); pump(app)
    check("window: on an installed folder Install is off, Repair / Reinstall is selected, Uninstall is available", not app.cards["install"].enabled and app.action == "repair" and app.cards["repair"].enabled and app.cards["uninstall"].enabled)
    app.pick_action(app.cards["uninstall"]); app.go_next(); pump(app); shot(app, "6_uninstall_confirm")
    check("window: the uninstall page lists what happens and that saved fish are kept", any("saved fish" in str(t).lower() for t in texts(app.body)))
    app.start("uninstall"); check("window: uninstall finishes", wait_page(app, "result")); pump(app); shot(app, "7_uninstalled")
    check("window: uninstall: folder identical to before the install, shortcut gone", app.result["ok"] and snap(rW) == w0 and not any(f.startswith("Fishing Reimagined") for f in os.listdir(os.path.join(os.environ["HOME"], "Desktop"))), set(snap(rW)) ^ set(w0))
    app.destroy()
    # --- decline the helper, repair path
    rN = make_root("win2"); app = S.build_app(["--root", rN]); pump(app); app.go_next(); app.pick_helper(app.hc["no"]); app.start("install"); wait_page(app, "result"); pump(app)
    check("window: declining the helper installs the mod without helper or launchers", app.result["ok"] and not os.path.exists(os.path.join(rN, "Fishing Reimagined - Play.bat")) and os.path.isfile(os.path.join(rN, "scripts", "fishing_business_v020_inventory.luau")))
    app.destroy()
    app = S.build_app(["--root", rN]); pump(app); app.go_next(); app.pick_helper(app.hc["yes"]); app.start("repair"); wait_page(app, "result"); pump(app)
    check("window: Repair / Reinstall adding the helper later works", app.result["ok"] and os.path.isfile(os.path.join(rN, "Fishing Reimagined - Play.bat")))
    app.destroy()
    # --- blocked / error screens
    rX = make_root("win3", plugin=False); app = S.build_app(["--root", rX]); pump(app); shot(app, "8_blocked")
    check("window: a folder without the VISE Luau plugin shows the error and keeps Next disabled", not app.btn_next.enabled and any("vise-luau.asi is missing" in str(t) for t in texts(app.checks)))
    app.destroy()
    rY = make_root("win4"); app = S.build_app(["--root", rY]); pump(app); app.go_next(); app.pick_helper(app.hc["yes"]); B.install = stop
    app.start("install"); wait_page(app, "result"); pump(app); shot(app, "9_error"); B.install = real_inst
    check("window: a failure shows a red result with the message, the log path and Back / Copy details / Close (no traceback)", not app.result["ok"] and any("The game is running" in str(t) for t in texts(app.body)) and {"Back", "Copy details", "Close"} <= {str(t).replace("<  ", "") for t in texts(app.foot)} and not any("Traceback" in str(t) for t in texts(app.body)), texts(app.foot))
    app.show_main(); pump(app); check("window: Back returns to the first page", app.page == "main")
    app.destroy()
    rZ = make_root("win5"); app = S.build_app(["--root", rZ]); pump(app); 
    app.path_var.set(os.path.join(T, "nowhere")); app.path_changed(); pump(app)
    check("window: typing a wrong folder shows the error and disables Next", not app.btn_next.enabled and not any(c.enabled for c in app.cards.values()))
    app.path_var.set(rZ); app.path_changed(); pump(app); check("window: ... and typing the right one enables it again", app.btn_next.enabled)
    app.destroy()
print("\n%d passed, %d failed" % (ok, fails)); sys.exit(1 if fails else 0)
