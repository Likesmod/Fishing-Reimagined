// fr-keep-launcher - the decision logic (no Windows calls here, so it is tested on any machine).
//
// WHAT THE PLUGIN DOES
//   When the game has been running for a few seconds, and ONLY if the player agreed to the KEEP helper when installing, it starts the windowless
//   helper (FishingReimagined_KeepHelper.exe) once. Nothing else: no hooks, no game memory, no network, no startup entry, no service.
//
// WHAT "THE PLAYER AGREED" MEANS
//   The installer writes <VODKA folder>\FishingReimagined_install\keep_helper.enabled only when the player chose the helper, and deletes it on uninstall or when
//   the helper is switched off. It holds "sha256=<64 hex>" of the installed helper exe. Without that file nothing is started. If the exe no longer
//   matches the recorded SHA-256 (damaged, replaced) nothing is started either and the log says "Repair".
//
// WHICH PROGRAM IS STARTED
//   Never a path taken from a file. The path is built here: <VODKA folder>\FishingReimagined_install\FishingReimagined_KeepHelper.exe, where the VODKA folder
//   is the parent of the "plugins" folder this plugin sits in. Both folders and the exe must be ordinary (not links), the exe must match the recorded SHA-256.
#pragma once
#include <cstdint>
#include <string>
#include <vector>

namespace frk {

enum class Kind { Missing, File, Dir, Link };

struct Platform {
    virtual ~Platform() = default;
    virtual std::wstring plugin_path() = 0;                                   // full path of this .asi
    virtual std::wstring game_exe() = 0;                                      // full path of the program that hosts the game (vodka.exe)
    virtual Kind kind(const std::wstring& path) = 0;                          // what the path is (links are reported as Link, never followed)
    virtual bool read_text(const std::wstring& path, std::string& out, std::size_t max_bytes) = 0;
    virtual bool sha256_file(const std::wstring& path, std::string& hex_lower, std::uint64_t max_bytes) = 0;
    virtual bool helper_running() = 0;                                        // the helper's named mutex exists (or cannot be inspected: then "yes")
    virtual bool spawn(const std::wstring& exe, const std::wstring& cmdline, const std::wstring& cwd, unsigned long& pid, std::string& err) = 0;
    virtual void log(int level, const std::string& text) = 0;                 // 2 info, 3 warn, 4 error (VISE levels)
};

inline const wchar_t* kStateDir = L"FishingReimagined_install";
inline const wchar_t* kConsentName = L"keep_helper.enabled";
inline const wchar_t* kHelperName = L"FishingReimagined_KeepHelper.exe";
inline const wchar_t* kPluginsDir = L"plugins";

constexpr double kFirstCheckAfter = 3.0;     // seconds of game ticks before the first look: the game is up, the load is over
constexpr double kRecheckEvery = 10.0;       // seconds between looks for a helper that is gone (the helper itself stays put while the game runs)
constexpr int kMaxStarts = 5;                // starts per game session, at least kMinGap apart
constexpr double kMinGap = 20.0;
constexpr std::uint64_t kMaxHelperBytes = 256ull * 1024 * 1024;

inline std::wstring lower(std::wstring s) { for (auto& c : s) if (c >= L'A' && c <= L'Z') c = wchar_t(c - L'A' + L'a'); return s; }

// Backslashes only, no doubled separators, no trailing separator (except a bare drive root).
inline std::wstring clean(std::wstring p)
{
    for (auto& c : p) if (c == L'/') c = L'\\';
    std::wstring out; bool unc = p.size() > 1 && p[0] == L'\\' && p[1] == L'\\';
    for (std::size_t i = 0; i < p.size(); ++i) { if (p[i] == L'\\' && !out.empty() && out.back() == L'\\' && !(unc && out.size() == 1)) continue; out += p[i]; }
    while (out.size() > 3 && out.back() == L'\\') out.pop_back();
    return out;
}
// True when the path has a ".." or "." component (it is never accepted: callers pass full, normalised paths).
inline bool has_dot_parts(const std::wstring& p)
{
    std::size_t i = 0;
    while (i <= p.size()) {
        std::size_t j = p.find(L'\\', i); if (j == std::wstring::npos) j = p.size();
        const std::wstring part = p.substr(i, j - i);
        if (part == L".." || part == L".") return true;
        i = j + 1;
    }
    return false;
}
inline std::wstring parent(const std::wstring& p) { const auto k = p.find_last_of(L'\\'); return k == std::wstring::npos ? L"" : p.substr(0, k); }
inline std::wstring leaf(const std::wstring& p) { const auto k = p.find_last_of(L'\\'); return k == std::wstring::npos ? p : p.substr(k + 1); }
inline bool inside(const std::wstring& dir, const std::wstring& path)         // path is strictly below dir (case-insensitive)
{
    const std::wstring d = lower(dir) + L"\\", p = lower(path);
    return p.size() > d.size() && p.compare(0, d.size(), d) == 0;
}
// A path may go on a command line inside "..." only without quotes, control characters or a trailing backslash.
inline bool quotable(const std::wstring& p)
{
    if (p.empty() || p.back() == L'\\' || p.size() > 32000) return false;
    for (wchar_t c : p) if (c == L'"' || c < 32 || c == 127) return false;
    return true;
}
inline bool ends_with_exe(const std::wstring& p) { const auto l = lower(p); return l.size() > 4 && l.compare(l.size() - 4, 4, L".exe") == 0; }
inline std::string narrow(const std::wstring& w) { std::string s; for (wchar_t c : w) s += (c >= 32 && c < 127) ? char(c) : '?'; return s; }

struct Consent { bool ok = false; std::string sha256; std::string version; std::string error; };
// keep_helper.enabled: "key=value" lines; '#' lines ignored. Needs sha256=<64 hex>.
inline Consent parse_consent(const std::string& text)
{
    Consent c; std::size_t i = 0;
    while (i <= text.size()) {
        std::size_t j = text.find('\n', i); if (j == std::string::npos) j = text.size();
        std::string line = text.substr(i, j - i); i = j + 1;
        while (!line.empty() && (line.back() == '\r' || line.back() == ' ' || line.back() == '\t')) line.pop_back();
        std::size_t s = 0; while (s < line.size() && (line[s] == ' ' || line[s] == '\t' || (unsigned char)line[s] == 0xEF || (unsigned char)line[s] == 0xBB || (unsigned char)line[s] == 0xBF)) ++s;
        line = line.substr(s);
        if (line.empty() || line[0] == '#') continue;
        const auto eq = line.find('='); if (eq == std::string::npos) continue;
        std::string k = line.substr(0, eq), v = line.substr(eq + 1);
        if (k == "sha256") c.sha256 = v; else if (k == "version") c.version = v;
    }
    if (c.sha256.size() != 64) { c.error = "no sha256 of the helper in the consent file"; return c; }
    for (auto& ch : c.sha256) {
        if (ch >= 'A' && ch <= 'F') ch = char(ch - 'A' + 'a');
        if (!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f'))) { c.error = "the sha256 in the consent file is not hexadecimal"; return c; }
    }
    c.ok = true; return c;
}

class Launcher {
public:
    explicit Launcher(Platform& p) : p_(p) {}
    // Called from the game's tick with the time since the last tick. True when a check should run now (once at about 3 s, then every 10 s).
    bool due(double dt)
    {
        if (stopped_) return false;
        if (!(dt >= 0 && dt <= 5)) dt = 0.016;          // a stall or a bad value counts as one frame
        clock_ += dt;
        if (!first_done_) { if (clock_ < kFirstCheckAfter) return false; first_done_ = true; last_ = clock_; return true; }
        if (clock_ - last_ >= kRecheckEvery) { last_ = clock_; return true; }
        return false;
    }
    // One look. Starts the helper when everything is in order. Never throws. Returns true when it started one.
    bool attempt()
    {
        if (stopped_) return false;
        try { return attempt_inner(); } catch (...) { stop("unexpected error: the helper is not started this session"); return false; }
    }
    bool stopped() const { return stopped_; }
    int starts() const { return starts_; }
    double clock() const { return clock_; }
private:
    void stop(const std::string& why) { stopped_ = true; p_.log(why.rfind("no consent", 0) == 0 ? 2 : 3, "fr-keep-launcher: " + why); }
    bool attempt_inner()
    {
        const std::wstring plugin = clean(p_.plugin_path());
        if (plugin.empty() || has_dot_parts(plugin)) { stop("cannot tell where this plugin is: the helper is not started"); return false; }
        const std::wstring plugins = parent(plugin), root = parent(plugins);
        if (lower(leaf(plugins)) != kPluginsDir || root.empty()) { stop("this plugin is not inside a 'plugins' folder: the helper is not started"); return false; }
        const std::wstring state = root + L"\\" + kStateDir, consent_path = state + L"\\" + kConsentName, helper = state + L"\\" + kHelperName;
        // consent: a plain file, written by the installer
        const Kind ck = p_.kind(consent_path);
        if (ck == Kind::Missing) { stop("no consent file (keep_helper.enabled): the KEEP helper was not installed, or it is switched off. Nothing is started."); return false; }
        if (ck != Kind::File || p_.kind(state) != Kind::Dir) { stop("the consent file or the install folder is not an ordinary file / folder: the helper is not started"); return false; }
        std::string text;
        if (!p_.read_text(consent_path, text, 4096)) { stop("the consent file cannot be read: the helper is not started"); return false; }
        const Consent c = parse_consent(text);
        if (!c.ok) { stop("the consent file is not valid (" + c.error + "): run Repair in the Fishing Reimagined launcher"); return false; }
        // the helper: built here, never read from the file; ordinary file below the install folder
        if (!inside(state, helper) || has_dot_parts(helper)) { stop("the helper path is not inside the install folder: the helper is not started"); return false; }
        const Kind hk = p_.kind(helper);
        if (hk == Kind::Missing) { stop("FishingReimagined_KeepHelper.exe is missing from FishingReimagined_install: run Repair in the Fishing Reimagined launcher"); return false; }
        if (hk != Kind::File) { stop("the helper is not an ordinary file: it is not started"); return false; }
        const std::wstring game = clean(p_.game_exe());
        if (!ends_with_exe(game) || has_dot_parts(game) || !quotable(game) || !quotable(root) || !quotable(helper)) { stop("a path cannot be passed safely to the helper: it is not started"); return false; }
        // already running (started by the launcher, by Play.bat or by an earlier check): never a second one
        if (p_.helper_running()) {
            if (!reported_running_) { reported_running_ = true; p_.log(2, "fr-keep-launcher: the KEEP helper is already running; not starting another"); }
            return false;
        }
        if (starts_ >= kMaxStarts) { stop("the helper was started " + std::to_string(starts_) + " times this session and is gone again: not starting it any more (see keep_helper.log)"); return false; }
        if (starts_ > 0 && clock_ - last_start_ < kMinGap) return false;
        std::string have;
        if (!p_.sha256_file(helper, have, kMaxHelperBytes)) { stop("the helper cannot be read for its checksum: it is not started"); return false; }
        if (have != c.sha256) { stop("FishingReimagined_KeepHelper.exe does not match the checksum recorded at install (the file was replaced or damaged): it is NOT started. Run Repair in the Fishing Reimagined launcher"); return false; }
        const std::wstring cmd = L"\"" + helper + L"\" --vodka \"" + root + L"\" --exe \"" + game + L"\" --origin plugin --quiet";
        unsigned long pid = 0; std::string err;
        ++starts_; last_start_ = clock_; reported_running_ = false;
        if (!p_.spawn(helper, cmd, state, pid, err)) { p_.log(3, "fr-keep-launcher: the helper could not be started: " + err); return false; }
        p_.log(2, "fr-keep-launcher: started the windowless KEEP helper (pid " + std::to_string(pid) + ", start " + std::to_string(starts_) + "); it closes by itself when the game closes. Its log: FishingReimagined_install\\keep_helper.log");
        return true;
    }
    Platform& p_;
    double clock_ = 0, last_ = 0, last_start_ = 0;
    bool first_done_ = false, stopped_ = false, reported_running_ = false;
    int starts_ = 0;
};

} // namespace frk
