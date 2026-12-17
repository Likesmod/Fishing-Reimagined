"""Runs the C++ tests of the KEEP helper startup plugin's decision logic (native/fr-keep-launcher/tests/test_launcher_core.cpp) and, when a
Windows-capable cross compiler is available (pip ziglang), checks that the Windows layer (plugin.cpp) compiles to a DLL that exports the VISE entry points.
Offline: this says nothing about the real plugin running inside VODKA/GTA."""
import os, shutil, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__))
cands = [os.path.join(os.environ["FR_KIT"], "native", "fr-keep-launcher")] if os.environ.get("FR_KIT") else []
cands += [os.path.join(os.path.dirname(HERE), "native", "fr-keep-launcher"), os.path.join(os.path.dirname(os.path.dirname(HERE)), "native", "fr-keep-launcher")]
N = next((c for c in cands if os.path.isfile(os.path.join(c, "src", "plugin.cpp"))), None)
ok = fails = 0
def check(name, cond, info=""):
    global ok, fails
    if cond: ok += 1; print("ok   " + name)
    else: fails += 1; print("FAIL: " + name, info)
if not N: print("native sources not found"); sys.exit(1)
src = open(os.path.join(N, "src", "plugin.cpp"), encoding="utf-8").read(); core = open(os.path.join(N, "src", "launcher_core.hpp"), encoding="utf-8").read()
# source-level rules that must never regress (they are the safety claims made to the player)
check("the plugin registers ticks and does its work on a worker thread, not inside vise_plugin_init", "register_tick" in src and "std::thread" in src and "g_launcher.attempt()" in src and src.index("VISE_PLUGIN_ENTRY(") > src.index("g_launcher.attempt()"))
check("shutdown unregisters the tick and joins the worker", "unregister_tick" in src and "join_worker()" in src.split("VISE_PLUGIN_SHUTDOWN()")[1])
check("CreateProcessW only: no ShellExecute, no system(), no cmd /c, no WinExec", "CreateProcessW" in src and not any(x in src + core for x in ("ShellExecute", "system(", "WinExec", "cmd.exe", "cmd /c")))
check("the child is windowless, not inheriting handles and not elevated", "CREATE_NO_WINDOW" in src and "SW_HIDE" in src and "FALSE, CREATE_NO_WINDOW" in src and "runas" not in src.lower() and "requireAdministrator" not in src)
check("no registry, startup folder, scheduled task or service API is used", not any(x in src + core for x in ("RegSetValue", "RegCreateKey", "CreateService", "schtasks", "Startup", "ITaskService", "RunOnce")))
check("no network, no memory-injection / hooking APIs", not any(x in src + core for x in ("WinHttp", "InternetOpen", "socket(", "WriteProcessMemory", "VirtualAllocEx", "CreateRemoteThread", "SetWindowsHookEx", "LoadLibrary", "MH_CreateHook")))
check("the helper path comes from the fixed constants, never from the consent file", 'kHelperName' in core and "c.sha256" in core and "parse_consent" in core and "path=" not in core.split("inline Consent parse_consent")[1].split("class Launcher")[0])
check("duplicate guard uses the helper's own named mutex", 'Local\\\\FishingReimagined_KeepHelper' in src)
hlp = open(os.path.join(os.path.dirname(N) if False else N, "..", "..", "..", "pkg", "tools", "keep_release_helper.py"), encoding="utf-8").read() if os.path.isfile(os.path.join(N, "..", "..", "..", "pkg", "tools", "keep_release_helper.py")) else None
if hlp is None:
    for c in (os.path.join(HERE, "..", "tools", "keep_release_helper.py"), os.path.join(HERE, "..", "..", "payload", "tools", "keep_release_helper.py")):
        if os.path.isfile(c): hlp = open(c, encoding="utf-8").read(); break
if hlp: 
    import re
    m = re.search(r'MUTEX_NAME\s*=\s*"([^"]+)"', hlp); check("the mutex the plugin looks for is the one the helper creates", bool(m) and ("Local\\FishingReimagined_KeepHelper" == m.group(1).replace("\\\\", "\\")), m.group(1) if m else "")
    check("the helper accepts --origin and --quiet", "--origin" in hlp and "--quiet" in hlp)
cxx = shutil.which("g++") or shutil.which("clang++") or shutil.which("c++")
if cxx:
    d = tempfile.mkdtemp(); exe = os.path.join(d, "t")
    r = subprocess.run([cxx, "-std=c++20", "-Wall", "-Wextra", "-Werror", "-I", os.path.join(N, "src"), os.path.join(N, "tests", "test_launcher_core.cpp"), "-o", exe], capture_output=True, text=True)
    check("test_launcher_core.cpp compiles with -Wall -Wextra -Werror", r.returncode == 0, r.stderr[-800:])
    if r.returncode == 0:
        r = subprocess.run([exe], capture_output=True, text=True); last = r.stdout.strip().splitlines()[-1]
        check("the decision-logic tests all pass (%s)" % last, r.returncode == 0 and " 0 failed" in last and r.stdout.count("\nok") + 1 >= 30, r.stdout[-600:])
        for l in r.stdout.splitlines():
            if l.startswith("FAIL"): print(l)
    shutil.rmtree(d, ignore_errors=True)
else: print("skipped: no C++ compiler on this machine")
zig = None
try:
    import ziglang; zig = [sys.executable, "-m", "ziglang"]
except Exception: pass
if zig:
    d = tempfile.mkdtemp(); out = os.path.join(d, "fr-keep-launcher.asi")
    r = subprocess.run(zig + ["c++", "-target", "x86_64-windows-gnu", "-std=c++20", "-Wall", "-Wextra", "-shared", "-O2", "-I", os.path.join(N, "third_party", "include"), "-I", os.path.join(N, "src"), os.path.join(N, "src", "plugin.cpp"), "-o", out, "-lbcrypt"], capture_output=True, text=True)
    check("plugin.cpp cross-compiles for Windows x64 with no warnings", r.returncode == 0 and not r.stderr.strip(), r.stderr[-800:])
    if os.path.isfile(out):
        b = open(out, "rb").read(); check("the cross-compiled DLL is a PE file exporting vise_plugin_init and vise_plugin_shutdown", b[:2] == b"MZ" and b"vise_plugin_init" in b and b"vise_plugin_shutdown" in b)
    shutil.rmtree(d, ignore_errors=True)
else: print("skipped: no Windows cross compiler (pip install ziglang)")
print("\n%d passed, %d failed" % (ok, fails)); sys.exit(1 if fails else 0)
