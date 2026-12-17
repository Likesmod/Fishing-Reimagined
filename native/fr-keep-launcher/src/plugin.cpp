// fr-keep-launcher.asi 1.0.0 - starts Fishing Reimagined's optional KEEP helper when the game loads (only if the player agreed when installing).
// Loaded by VISE's own plugin loader (plugins\*.asi). It registers ONE tick callback and does nothing else: no hooks, no natives, no game memory, no network.
// The first look happens about 3 s of game ticks after the plugin is loaded (never inside vise_plugin_init), on a short-lived worker thread so the game's tick is never held up.
// See launcher_core.hpp for the rules (consent file, fixed helper path, SHA-256, one instance).
#include <vise.hpp>
#include "launcher_core.hpp"

#include <atomic>
#include <string>
#include <thread>

#ifndef _WIN32
#  error "fr-keep-launcher is Windows only (the helper and VODKA are Windows programs); the logic in launcher_core.hpp is tested on any machine"
#endif
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <bcrypt.h>

namespace {

const vise_host_api_v1* g_host = nullptr;
vise_handle_t g_tick{};
std::thread g_worker;
std::atomic<bool> g_busy{false};
std::atomic<bool> g_down{false};

void anchor() {}

std::wstring module_path(HMODULE m)
{
    std::wstring b(1024, L'\0');
    for (int i = 0; i < 6; ++i) {
        const DWORD n = GetModuleFileNameW(m, b.data(), static_cast<DWORD>(b.size()));
        if (n == 0) return L"";
        if (n < b.size()) { b.resize(n); return b; }
        b.resize(b.size() * 4);
    }
    return L"";
}

struct WinPlatform final : frk::Platform {
    std::wstring plugin_path() override
    {
        HMODULE h = nullptr;
        if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, reinterpret_cast<LPCWSTR>(&anchor), &h)) return L"";
        return module_path(h);
    }
    std::wstring game_exe() override { return module_path(nullptr); }
    frk::Kind kind(const std::wstring& path) override
    {
        const DWORD a = GetFileAttributesW(path.c_str());
        if (a == INVALID_FILE_ATTRIBUTES) return frk::Kind::Missing;
        if (a & FILE_ATTRIBUTE_REPARSE_POINT) return frk::Kind::Link;
        return (a & FILE_ATTRIBUTE_DIRECTORY) ? frk::Kind::Dir : frk::Kind::File;
    }
    bool read_text(const std::wstring& path, std::string& out, std::size_t max_bytes) override
    {
        HANDLE f = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
        if (f == INVALID_HANDLE_VALUE) return false;
        std::string buf(max_bytes + 1, '\0'); DWORD got = 0;
        const BOOL ok = ReadFile(f, buf.data(), static_cast<DWORD>(max_bytes + 1), &got, nullptr);
        CloseHandle(f);
        if (!ok || got > max_bytes) return false;
        buf.resize(got); out = std::move(buf); return true;
    }
    bool sha256_file(const std::wstring& path, std::string& hex, std::uint64_t max_bytes) override
    {
        HANDLE f = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
        if (f == INVALID_HANDLE_VALUE) return false;
        bool ok = false; BCRYPT_ALG_HANDLE alg = nullptr; BCRYPT_HASH_HANDLE h = nullptr;
        LARGE_INTEGER sz{};
        if (GetFileSizeEx(f, &sz) && sz.QuadPart > 0 && static_cast<std::uint64_t>(sz.QuadPart) <= max_bytes &&
            BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, nullptr, 0) >= 0) {
            if (BCryptCreateHash(alg, &h, nullptr, 0, nullptr, 0, 0) >= 0) {
                std::string chunk(1 << 20, '\0'); DWORD n = 0; ok = true; std::uint64_t total = 0;
                while (ReadFile(f, chunk.data(), static_cast<DWORD>(chunk.size()), &n, nullptr) && n > 0) {
                    total += n;
                    if (total > max_bytes || BCryptHashData(h, reinterpret_cast<PUCHAR>(chunk.data()), n, 0) < 0) { ok = false; break; }
                }
                unsigned char d[32];
                if (ok && total == static_cast<std::uint64_t>(sz.QuadPart) && BCryptFinishHash(h, d, sizeof d, 0) >= 0) {
                    static const char* hx = "0123456789abcdef"; hex.clear();
                    for (unsigned char b : d) { hex += hx[b >> 4]; hex += hx[b & 15]; }
                } else ok = false;
                BCryptDestroyHash(h);
            }
            BCryptCloseAlgorithmProvider(alg, 0);
        }
        CloseHandle(f);
        return ok;
    }
    bool helper_running() override
    {
        // The helper holds this per-user mutex for its whole life (keep_release_helper.py MUTEX_NAME). Opening it shows that one is running.
        HANDLE m = OpenMutexW(SYNCHRONIZE, FALSE, L"Local\\FishingReimagined_KeepHelper");
        if (m) { CloseHandle(m); return true; }
        return GetLastError() == ERROR_ACCESS_DENIED;      // it exists but cannot be opened: count it as running, never start a second
    }
    bool spawn(const std::wstring& exe, const std::wstring& cmdline, const std::wstring& cwd, unsigned long& pid, std::string& err) override
    {
        STARTUPINFOW si{}; si.cb = sizeof si; si.dwFlags = STARTF_USESHOWWINDOW; si.wShowWindow = SW_HIDE;
        PROCESS_INFORMATION pi{}; std::wstring cl = cmdline; cl.push_back(L'\0');
        // No shell, no elevation request, no handle inheritance, no console window. The helper has its own single-instance mutex too.
        if (!CreateProcessW(exe.c_str(), cl.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT, nullptr, cwd.c_str(), &si, &pi)) {
            err = "CreateProcess error " + std::to_string(GetLastError()); return false;
        }
        pid = pi.dwProcessId; CloseHandle(pi.hThread); CloseHandle(pi.hProcess); return true;
    }
    void log(int level, const std::string& text) override
    {
        if (g_host && !g_down.load()) vise::Host(g_host).log(static_cast<vise_log_level_t>(level), text);
    }
};

WinPlatform g_platform;
frk::Launcher g_launcher(g_platform);

void join_worker() { if (g_worker.joinable()) g_worker.join(); }

void VISE_CALL on_tick(void*, double dt)
{
    if (g_down.load() || g_launcher.stopped()) return;
    if (!g_launcher.due(dt)) return;
    if (g_busy.exchange(true)) return;                 // a look is still running: skip this one
    join_worker();
    try {
        g_worker = std::thread([] { g_launcher.attempt(); g_busy.store(false); });
    } catch (...) { g_busy.store(false); }
}

} // namespace

VISE_PLUGIN_ENTRY(const vise_host_api_v1* host, vise_plugin_info_v1* info)
{
    vise::Host api(host);
    if (auto s = api.check(); s != VISE_OK) return s;
    if (auto s = vise::fill_info(info, "fr-keep-launcher", "1.0.0", "LikesMod"); s != VISE_OK) return s;
    g_host = host; g_down.store(false);
    api.log(VISE_LOG_INFO, "fr-keep-launcher 1.0.0: loaded (starts the KEEP helper a few seconds after the game loads, only if it was installed with the helper)");
    return api.register_tick(&on_tick, nullptr, &g_tick);
}

VISE_PLUGIN_SHUTDOWN()
{
    g_down.store(true);
    if (g_host) vise::Host(g_host).unregister_tick(g_tick);
    join_worker();                                     // a look takes well under a second; the helper keeps running by itself
}
