// weight-tap.asi 0.2 - live STATS::_STAT_FISH_CAUGHT bridge (see catch_tap.hpp).
// Uses VISE's own NearHook (vendored in third_party/, MIT) on ONE handler whose bytes were verified from your game.
// No dispatch tracer. The original handler always runs, exactly once, unchanged.
#include <vise.hpp>
#include "catch_tap.hpp"
#include "prologue_dump.hpp"

#ifdef _WIN32
#  define WIN32_LEAN_AND_MEAN
#  define NOMINMAX
#  include <windows.h>
#  include <vise/near_hook.hpp>
#endif

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <span>
#include <string>

namespace {

const vise_host_api_v1* g_host = nullptr;
weight_tap::TapState* g_state = nullptr;   // intentionally never freed: the detour may run until process exit
bool g_hook_installed = false;
vise_handle_t g_tick{}, g_sub_enable{}, g_sub_ping{};

void emit_event(const char* name, const std::string& payload)
{
    vise::Host(g_host).emit_event(name, payload, VISE_EVENT_EMIT_DEFERRED | VISE_EVENT_EMIT_EXCLUDE_SELF);
}

void emit_status()
{
    std::string j = "{\"ready\":true,\"hook\":";
    j += g_hook_installed ? "true" : "false";
    if (g_state) {
        j += ",\"enabled\":"; j += g_state->enabled.load() ? "true" : "false";
        j += ",\"calls\":" + std::to_string(g_state->calls.load());
        j += ",\"pushed\":" + std::to_string(g_state->ring.pushed());
        j += ",\"dropped\":" + std::to_string(g_state->ring.dropped());
        j += ",\"bad_shape\":" + std::to_string(g_state->bad_shape.load());
        j += ",\"read_fail\":" + std::to_string(g_state->read_fail.load());
    }
    j += "}";
    emit_event("weight_tap:status", j);
}

void VISE_CALL on_tick(void*, double)
{
    if (!g_state) return;
    g_state->ring.drain([](const weight_tap::CatchRecord& r) { emit_event("weight_tap:caught", weight_tap::caught_json(r)); });
}

void VISE_CALL on_enable(void*, vise_str_view_t, vise_str_view_t payload)
{
    if (!g_state) return;
    const int v = weight_tap::parse_on(std::string_view(payload.data ? payload.data : "", payload.len));
    if (v >= 0) { g_state->enabled.store(v == 1); emit_status(); }
}

void VISE_CALL on_ping(void*, vise_str_view_t, vise_str_view_t) { emit_status(); }

#ifdef _WIN32
std::uintptr_t g_game_base = 0;   // from the host's target_image (the image VISE matched), NOT the process main module

// Guarded, read-only copy. Walks regions, requires committed + readable + no guard page.
bool guarded_read(std::uintptr_t addr, std::uint8_t* out, std::size_t n)
{
    std::size_t done = 0;
    while (done < n) {
        MEMORY_BASIC_INFORMATION mbi{};
        const auto* src = reinterpret_cast<const std::uint8_t*>(addr + done);
        if (!VirtualQuery(src, &mbi, sizeof mbi) || mbi.State != MEM_COMMIT || (mbi.Protect & (PAGE_GUARD | PAGE_NOACCESS)) ||
            !(mbi.Protect & (PAGE_EXECUTE_READ | PAGE_EXECUTE_READWRITE | PAGE_EXECUTE_WRITECOPY | PAGE_READONLY | PAGE_READWRITE | PAGE_WRITECOPY)))
            return false;
        const auto region_end = reinterpret_cast<std::uintptr_t>(mbi.BaseAddress) + mbi.RegionSize;
        const std::size_t chunk = std::min<std::size_t>(n - done, region_end - (addr + done));
        if (!chunk) return false;
#if defined(_MSC_VER)
        __try { std::memcpy(out + done, src, chunk); } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
#else
        std::memcpy(out + done, src, chunk);
#endif
        done += chunk;
    }
    return true;
}

bool read_game_bytes(void*, std::uint32_t rva, std::uint8_t* out, std::size_t n)
{
    return g_game_base && rva < weight_tap::kImageSize && n <= weight_tap::kImageSize - rva && guarded_read(g_game_base + rva, out, n);
}

weight_tap::PeIdentity identity_at(std::uintptr_t base)
{
    std::uint8_t hdr[0x400]{};
    if (!base || !guarded_read(base, hdr, sizeof hdr)) return {};
    return weight_tap::parse_pe_identity(hdr, sizeof hdr);
}

// Resolve the game image the way VISE does (host target_image), log both identities, and verify the header again.
bool resolve_game_image(const vise::Host& api)
{
    char line[320];
    const auto host_exe = reinterpret_cast<std::uintptr_t>(GetModuleHandleW(nullptr));
    const auto hid = identity_at(host_exe);
    std::snprintf(line, sizeof line, "weight-tap: process main module base=0x%llX size=%u coff=0x%08X (this is the launcher/host image, not used)",
                  static_cast<unsigned long long>(host_exe), hid.size_of_image, hid.coff_timestamp);
    api.log(VISE_LOG_INFO, line);

    vise_target_image_info_v1 info{};
    info.size = sizeof info;
    const auto st = api.target_image(&info);
    if (st != VISE_OK) {
        std::snprintf(line, sizeof line, "weight-tap: host target_image unavailable (status %d); handler bytes not read", static_cast<int>(st));
        api.log(VISE_LOG_WARN, line);
        return false;
    }
    std::snprintf(line, sizeof line, "weight-tap: host target image base=0x%llX size=%llu coff=0x%08X build=%.*s",
                  static_cast<unsigned long long>(info.base_address), static_cast<unsigned long long>(info.image_size), info.coff_timestamp,
                  static_cast<int>(info.build.len), info.build.data ? info.build.data : "");
    api.log(VISE_LOG_INFO, line);
    if (info.image_size != weight_tap::kImageSize || info.coff_timestamp != weight_tap::kCoffTimestamp) {
        api.log(VISE_LOG_WARN, "weight-tap: host target image is not the expected size/timestamp; handler bytes not read");
        return false;
    }
    const auto gid = identity_at(static_cast<std::uintptr_t>(info.base_address));
    std::snprintf(line, sizeof line, "weight-tap: header at that base reads size=%u coff=0x%08X pe_ok=%d",
                  gid.size_of_image, gid.coff_timestamp, gid.ok ? 1 : 0);
    api.log(VISE_LOG_INFO, line);
    if (!weight_tap::is_expected_game(gid)) {
        api.log(VISE_LOG_WARN, "weight-tap: PE header at the host's target base does not match build 1.0.2.1; handler bytes not read");
        return false;
    }
    g_game_base = static_cast<std::uintptr_t>(info.base_address);
    return true;
}

// The one hooked handler. Bytes are the first 16 of the PROLOGUE line your v0.30.2/v0.30.3 logs printed for
// STATS::_STAT_FISH_CAUGHT; disassembled: push rsi / push rdi / sub rsp,38h = 6 bytes, whole instructions, no RIP-relative.
constexpr std::uint32_t kCaughtRva = 0x04463730u;
constexpr std::uint8_t kCaughtPrologue[16] = {0x56,0x57,0x48,0x83,0xEC,0x38,0x83,0x79,0x10,0x00,0x48,0x89,0xCE,0x78,0x3A,0x48};
constexpr std::size_t kCaughtMoveLen = 6;

bool guarded_read_fn(const void* src, void* dst, std::size_t n)
{
    return guarded_read(reinterpret_cast<std::uintptr_t>(src), static_cast<std::uint8_t*>(dst), n);
}

// Runs on the game's script thread in place of the handler: copy the arguments, then call the original once.
std::uint64_t detour(weight_tap::NativeCallCtx* ctx, weight_tap::TapState* st)
{
    weight_tap::record_call(*st, ctx, &guarded_read_fn);
    using Orig = std::uint64_t (*)(weight_tap::NativeCallCtx*);
    const auto orig = reinterpret_cast<Orig>(st->original.load(std::memory_order_acquire));
    return orig ? orig(ctx) : 0;
}

bool install_caught_hook(const vise::Host& api)
{
    HMODULE self = nullptr;   // keep this DLL mapped for good: a game thread can be inside the detour at any time
    if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN, reinterpret_cast<LPCWSTR>(&detour), &self)) {
        api.log(VISE_LOG_WARN, "weight-tap: could not pin the plugin module; hook not installed");
        return false;
    }
    g_state = new weight_tap::TapState();
    auto* hook = new vise::core::NearHook();   // leaked on purpose, see g_state
    std::string err;
    void* target = reinterpret_cast<void*>(g_game_base + kCaughtRva);
    const bool ok = hook->install(target, reinterpret_cast<void*>(&detour), g_state, std::span<const std::uint8_t>(kCaughtPrologue, sizeof kCaughtPrologue),
                                  kCaughtMoveLen, &err, &g_state->original);
    if (!ok) {
        api.log(VISE_LOG_WARN, "weight-tap: hook on _STAT_FISH_CAUGHT NOT installed: " + err);
        return false;
    }
    api.log(VISE_LOG_INFO, "weight-tap: hook on STATS::_STAT_FISH_CAUGHT installed (NearHook, 6 bytes moved, original handler always runs)");
    return true;
}
#endif

} // namespace

VISE_PLUGIN_ENTRY(const vise_host_api_v1* host, vise_plugin_info_v1* info)
{
    vise::Host api(host);
    if (auto s = api.check(); s != VISE_OK) return s;
    if (auto s = vise::fill_info(info, "weight-tap", "0.2.0", "Saif (diagnostic)"); s != VISE_OK) return s;
    if (!api.has_events()) { api.log(VISE_LOG_WARN, "weight-tap: host has no event bus; not loading"); return VISE_ERR_NOT_SUPPORTED; }
    g_host = host;

#ifdef _WIN32
    if (resolve_game_image(api)) {
        for (const auto& line : weight_tap::describe_handlers(&read_game_bytes, nullptr)) api.log(VISE_LOG_INFO, line);   // bytes BEFORE hooking
        g_hook_installed = install_caught_hook(api);
    }
#endif
    api.subscribe_event("weight_tap:enable", &on_enable, nullptr, &g_sub_enable);
    api.subscribe_event("weight_tap:ping", &on_ping, nullptr, &g_sub_ping);
    return api.register_tick(&on_tick, nullptr, &g_tick);
}

VISE_PLUGIN_SHUTDOWN()
{
    if (g_state) g_state->enabled.store(false);   // detour keeps passing calls through; nothing is freed
}
