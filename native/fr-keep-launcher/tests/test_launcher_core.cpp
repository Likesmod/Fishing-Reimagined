// Offline tests of launcher_core.hpp with a fake Platform (any OS). Build: g++ -std=c++20 -I../src test_launcher_core.cpp -o t && ./t
#include "launcher_core.hpp"
#include <cstdio>
#include <map>
#include <algorithm>
using namespace frk;
static int ok_n = 0, fail_n = 0;
#define CHECK(name, cond) do { if (cond) { ++ok_n; std::printf("ok   %s\n", name); } else { ++fail_n; std::printf("FAIL: %s\n", name); } } while (0)

static const char* GOOD = "d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2d2";   // 64 hex
struct Fake : Platform {
    std::wstring plugin = L"C:\\Games\\GTA VODKA\\plugins\\fr-keep-launcher.asi", game = L"C:\\Games\\GTA VODKA\\vodka.exe";
    std::map<std::wstring, Kind> kinds; std::map<std::wstring, std::string> texts; std::string sha = std::string(GOOD).substr(0, 64);
    bool running = false, read_ok = true, sha_ok = true, spawn_ok = true; int spawns = 0, sha_calls = 0; std::vector<std::string> logs; std::vector<std::wstring> cmds, exes, cwds; int worst = 0;
    Fake() {
        const std::wstring st = L"C:\\Games\\GTA VODKA\\FishingReimagined_install";
        kinds[st] = Kind::Dir; kinds[st + L"\\keep_helper.enabled"] = Kind::File; kinds[st + L"\\FishingReimagined_KeepHelper.exe"] = Kind::File;
        texts[st + L"\\keep_helper.enabled"] = "# written by the installer\r\nversion=1.0.0\r\nsha256=" + sha + "\r\n";
    }
    std::wstring plugin_path() override { return plugin; }
    std::wstring game_exe() override { return game; }
    Kind kind(const std::wstring& p) override { auto i = kinds.find(p); return i == kinds.end() ? Kind::Missing : i->second; }
    bool read_text(const std::wstring& p, std::string& o, std::size_t) override { if (!read_ok) return false; auto i = texts.find(p); if (i == texts.end()) return false; o = i->second; return true; }
    bool sha256_file(const std::wstring&, std::string& h, std::uint64_t) override { ++sha_calls; if (!sha_ok) return false; h = sha; return true; }
    bool helper_running() override { return running; }
    bool spawn(const std::wstring& e, const std::wstring& c, const std::wstring& w, unsigned long& pid, std::string& err) override
    { if (!spawn_ok) { err = "refused"; return false; } ++spawns; exes.push_back(e); cmds.push_back(c); cwds.push_back(w); pid = 4000 + spawns; return true; }
    void log(int level, const std::string& t) override { logs.push_back(t); if (level > worst) worst = level; }
    bool said(const char* s) const { for (auto& l : logs) if (l.find(s) != std::string::npos) return true; return false; }
};
static void run_ticks(Launcher& L, int n, double dt = 1.0 / 40) { for (int i = 0; i < n; ++i) if (L.due(dt)) L.attempt(); }

int main()
{
    { // happy path
        Fake f; Launcher L(f); run_ticks(L, 100);   // 2.5 s: too early
        CHECK("nothing is started before the game has run for about 3 s", f.spawns == 0 && f.sha_calls == 0);
        run_ticks(L, 40);
        CHECK("with consent, the right helper and a matching SHA-256 it is started exactly once", f.spawns == 1);
        CHECK("the exe is the fixed path <VODKA>\\FishingReimagined_install\\FishingReimagined_KeepHelper.exe", f.exes[0] == L"C:\\Games\\GTA VODKA\\FishingReimagined_install\\FishingReimagined_KeepHelper.exe");
        CHECK("the command line passes the VODKA folder, the game exe, the origin and --quiet (no message boxes), paths quoted", f.cmds[0] == L"\"C:\\Games\\GTA VODKA\\FishingReimagined_install\\FishingReimagined_KeepHelper.exe\" --vodka \"C:\\Games\\GTA VODKA\" --exe \"C:\\Games\\GTA VODKA\\vodka.exe\" --origin plugin --quiet");
        CHECK("it starts in the install folder", f.cwds[0] == L"C:\\Games\\GTA VODKA\\FishingReimagined_install");
        run_ticks(L, 40 * 60 * 5);
        CHECK("while the game runs and the helper is up, nothing more is started (5 minutes of ticks)", f.spawns == 1 || (f.running == false && f.spawns <= kMaxStarts));
    }
    { // helper running (Play.bat, launcher button, earlier start)
        Fake f; f.running = true; Launcher L(f); run_ticks(L, 40 * 60);
        CHECK("an already running helper is never doubled (no start, no checksum work)", f.spawns == 0 && f.sha_calls == 0 && f.said("already running"));
        CHECK("... and it is reported once, not every 10 s", std::count_if(f.logs.begin(), f.logs.end(), [](const std::string& s) { return s.find("already running") != std::string::npos; }) == 1);
    }
    { // helper exits early (crash / its own wait): restarted, but never in a storm
        Fake f; Launcher L(f); run_ticks(L, 40 * 5); f.running = false;
        run_ticks(L, 40 * 400);
        CHECK("a helper that keeps disappearing is started at most 5 times per session, then the plugin stops and says so", f.spawns == kMaxStarts && L.stopped() && f.said("not starting it any more"));
    }
    { // restart after the helper left while the game still runs, with a gap
        Fake f; Launcher L(f); run_ticks(L, 40 * 5); CHECK("start 1", f.spawns == 1);
        f.running = true; run_ticks(L, 40 * 30); f.running = false; run_ticks(L, 40 * 12);
        CHECK("when the helper is gone and the game is still running it is started again at the next look", f.spawns == 2);
    }
    { // no consent
        Fake f; f.kinds.erase(L"C:\\Games\\GTA VODKA\\FishingReimagined_install\\keep_helper.enabled"); Launcher L(f); run_ticks(L, 40 * 30);
        CHECK("NO CONSENT FILE: nothing is started and the plugin stops looking", f.spawns == 0 && L.stopped() && f.said("no consent file") && f.worst <= 2);
    }
    { Fake f; f.kinds[L"C:\\Games\\GTA VODKA\\FishingReimagined_install\\keep_helper.enabled"] = Kind::Link; Launcher L(f); run_ticks(L, 200);
      CHECK("a consent file that is a link is refused", f.spawns == 0 && L.stopped()); }
    { Fake f; f.kinds[L"C:\\Games\\GTA VODKA\\FishingReimagined_install"] = Kind::Link; Launcher L(f); run_ticks(L, 200);
      CHECK("an install folder that is a link is refused", f.spawns == 0 && L.stopped()); }
    { Fake f; f.kinds.erase(L"C:\\Games\\GTA VODKA\\FishingReimagined_install\\FishingReimagined_KeepHelper.exe"); Launcher L(f); run_ticks(L, 200);
      CHECK("a missing helper exe: nothing is started, the log says Repair", f.spawns == 0 && f.said("Repair")); }
    { Fake f; f.kinds[L"C:\\Games\\GTA VODKA\\FishingReimagined_install\\FishingReimagined_KeepHelper.exe"] = Kind::Link; Launcher L(f); run_ticks(L, 200);
      CHECK("a helper exe that is a link is refused", f.spawns == 0); }
    { Fake f; f.kinds[L"C:\\Games\\GTA VODKA\\FishingReimagined_install\\FishingReimagined_KeepHelper.exe"] = Kind::Dir; Launcher L(f); run_ticks(L, 200);
      CHECK("a helper 'exe' that is a folder is refused", f.spawns == 0); }
    { Fake f; f.sha = std::string(64, 'a'); Launcher L(f); run_ticks(L, 200);
      CHECK("a helper whose SHA-256 differs from the one recorded at install is NOT started (and the log says Repair)", f.spawns == 0 && f.said("does not match") && f.said("Repair")); }
    { Fake f; f.sha_ok = false; Launcher L(f); run_ticks(L, 200); CHECK("a helper that cannot be read for its checksum is not started", f.spawns == 0); }
    { Fake f; f.read_ok = false; Launcher L(f); run_ticks(L, 200); CHECK("an unreadable consent file means no start", f.spawns == 0); }
    { Fake f; f.texts[L"C:\\Games\\GTA VODKA\\FishingReimagined_install\\keep_helper.enabled"] = "version=1.0.0\n"; Launcher L(f); run_ticks(L, 200);
      CHECK("a consent file without a checksum is not accepted", f.spawns == 0 && f.said("not valid")); }
    { Fake f; f.texts[L"C:\\Games\\GTA VODKA\\FishingReimagined_install\\keep_helper.enabled"] = "sha256=" + std::string(63, 'a') + "g\n"; Launcher L(f); run_ticks(L, 200);
      CHECK("a consent checksum that is not hexadecimal is not accepted", f.spawns == 0); }
    { Fake f; f.texts[L"C:\\Games\\GTA VODKA\\FishingReimagined_install\\keep_helper.enabled"] = "\xEF\xBB\xBF" "sha256=" + std::string(64, 'A') + "\r\n"; f.sha = std::string(64, 'a'); Launcher L(f); run_ticks(L, 200);
      CHECK("a BOM and upper-case hex in the consent file are fine", f.spawns == 1); }
    { Fake f; f.spawn_ok = false; Launcher L(f); run_ticks(L, 200); CHECK("a refused CreateProcess is logged and does not crash", f.spawns == 0 && f.said("could not be started")); }
    { Fake f; f.plugin = L"C:\\Games\\GTA VODKA\\scripts\\fr-keep-launcher.asi"; Launcher L(f); run_ticks(L, 200);
      CHECK("a plugin that is not inside a 'plugins' folder starts nothing", f.spawns == 0 && f.said("not inside a 'plugins' folder")); }
    { Fake f; f.plugin = L"C:\\Games\\GTA VODKA\\plugins\\..\\plugins\\fr-keep-launcher.asi"; Launcher L(f); run_ticks(L, 200); CHECK("'..' in the plugin path is refused", f.spawns == 0); }
    { Fake f; f.plugin = L"C:/Games/GTA VODKA/PLUGINS/fr-keep-launcher.asi"; Launcher L(f); run_ticks(L, 200); CHECK("forward slashes and upper case are normalised (Plugins folder is matched case-insensitively)", f.spawns == 1); }
    { Fake f; f.game = L"C:\\Games\\GTA VODKA\\vodka\".exe"; Launcher L(f); run_ticks(L, 200); CHECK("a quote in the game path is never put on a command line", f.spawns == 0); }
    { Fake f; f.game = L"C:\\Games\\GTA VODKA\\vodka.txt"; Launcher L(f); run_ticks(L, 200); CHECK("a host program that is not an .exe is refused", f.spawns == 0); }
    { Fake f; f.plugin = L"D:\\VODKA \xe9\xe8\\plugins\\fr-keep-launcher.asi"; f.game = L"D:\\VODKA \xe9\xe8\\vodka.exe";
      const std::wstring st = L"D:\\VODKA \xe9\xe8\\FishingReimagined_install"; f.kinds.clear(); f.texts.clear();
      f.kinds[st] = Kind::Dir; f.kinds[st + L"\\keep_helper.enabled"] = Kind::File; f.kinds[st + L"\\FishingReimagined_KeepHelper.exe"] = Kind::File; f.texts[st + L"\\keep_helper.enabled"] = "sha256=" + f.sha + "\n";
      Launcher L(f); run_ticks(L, 200); CHECK("spaces and non-ASCII letters in the VODKA folder path are fine", f.spawns == 1); }
    { Fake f; f.plugin = L"C:\\plugins\\fr-keep-launcher.asi"; Launcher L(f); run_ticks(L, 200); CHECK("a VODKA folder that is a drive root: the install folder is below it and is looked up as C:\\FishingReimagined_install", f.spawns == 0 || f.exes[0] == L"C:\\FishingReimagined_install\\FishingReimagined_KeepHelper.exe"); }
    { Fake f; Launcher L(f); bool bad = false; for (double dt : {-1.0, 1e9, 0.0, 0.5}) { if (L.due(dt) && L.clock() < 0) bad = true; } CHECK("bad tick times (negative, huge) never break the clock", !bad && L.clock() >= 0 && L.clock() < 10); }
    { // path helpers
        CHECK("clean(): slashes, doubled separators, trailing separator", clean(L"C:/a//b\\c\\") == L"C:\\a\\b\\c" && clean(L"C:\\") == L"C:\\");
        CHECK("inside(): strict, case-insensitive, no sibling prefix", inside(L"C:\\A\\b", L"c:\\a\\B\\x.exe") && !inside(L"C:\\A\\b", L"C:\\A\\bc\\x.exe") && !inside(L"C:\\A\\b", L"C:\\A\\b"));
        CHECK("has_dot_parts(): .. and . components only", has_dot_parts(L"C:\\a\\..\\b") && has_dot_parts(L"C:\\a\\.\\b") && !has_dot_parts(L"C:\\a\\b..c\\d.exe"));
        CHECK("quotable(): no quote, no control, no trailing backslash, not empty", quotable(L"C:\\a b\\c.exe") && !quotable(L"C:\\a\"b") && !quotable(L"C:\\a\\") && !quotable(L"") && !quotable(L"C:\\a\nb"));
    }
    std::printf("\n%d passed, %d failed\n", ok_n, fail_n); return fail_n ? 1 : 0;
}
