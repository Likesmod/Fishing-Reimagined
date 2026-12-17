// Read-only: logs the first bytes of two native handlers so a VISE profile
// `hooks.native_watch` entry (which needs exact prologue bytes) can be written
// from what the game really contains. Nothing is hooked, patched or called.
#pragma once
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

namespace weight_tap {

struct HandlerRef { const char* name; std::uint32_t rva; };

// RVAs come from VISE profiles/natives.1.0.2.1.json (build 1.0.2.1). Your vise.log shows VISE
// verified every handler but one against the game ("verified=6828, skipped=1"), and the skipped
// one was TASK_FOLLOW_AND_CONVERSE_WITH_PED, so both stat handlers passed that check.
inline constexpr HandlerRef kHandlers[] = {
    {"STATS::_STAT_FISH_WEIGHED", 0x04463790u},
    {"STATS::_STAT_FISH_CAUGHT",  0x04463730u},
};
// Identity of the game build (profiles/1.0.2.1.json, matched in your log).
inline constexpr std::uint32_t kImageSize = 184995840u;
inline constexpr std::uint32_t kCoffTimestamp = 0x6AF783D4u;
inline constexpr std::size_t kDumpBytes = 64;

using ReadFn = bool (*)(void* user, std::uint32_t rva, std::uint8_t* out, std::size_t n);

inline std::string hex_bytes(const std::uint8_t* b, std::size_t n)
{
    std::string s; char t[4];
    for (std::size_t i = 0; i < n; ++i) { std::snprintf(t, sizeof t, "%02X", b[i]); if (i) s += ' '; s += t; }
    return s;
}

// Same marker VISE uses to recognise a native handler: cmp dword [rcx+10h],0 within the first 64 bytes.
inline int find_arg_count_check(const std::uint8_t* b, std::size_t n)
{
    for (std::size_t i = 0; i + 4 <= n; ++i)
        if (b[i] == 0x83 && b[i + 1] == 0x79 && b[i + 2] == 0x10 && b[i + 3] == 0x00) return static_cast<int>(i);
    return -1;
}

struct PeIdentity { bool ok = false; std::uint32_t size_of_image = 0, coff_timestamp = 0; };

// Parses a PE header already copied out of memory. Checks MZ, e_lfanew bounds, PE signature and PE32+ magic.
inline PeIdentity parse_pe_identity(const std::uint8_t* b, std::size_t n)
{
    PeIdentity r;
    auto u16 = [&](std::size_t o) { return static_cast<std::uint32_t>(b[o] | (b[o + 1] << 8)); };
    auto u32 = [&](std::size_t o) { return u16(o) | (u16(o + 2) << 16); };
    if (n < 0x40 || b[0] != 'M' || b[1] != 'Z') return r;
    const std::uint32_t nt = u32(0x3C);
    if (nt < 0x40 || nt > n || n - nt < 0x18 + 0x40) return r;      // need through OptionalHeader.SizeOfImage
    if (u32(nt) != 0x00004550u) return r;                            // "PE\0\0"
    if (u16(nt + 0x18) != 0x20Bu) return r;                          // PE32+
    r.coff_timestamp = u32(nt + 8);
    r.size_of_image = u32(nt + 0x18 + 56);                           // OptionalHeader.SizeOfImage
    r.ok = true;
    return r;
}

inline bool is_expected_game(const PeIdentity& p) { return p.ok && p.size_of_image == kImageSize && p.coff_timestamp == kCoffTimestamp; }

inline std::vector<std::string> describe_handlers(ReadFn read, void* user)
{
    std::vector<std::string> out;
    for (const auto& h : kHandlers) {
        std::uint8_t b[kDumpBytes]{};
        char head[96];
        std::snprintf(head, sizeof head, "weight-tap: PROLOGUE %s rva=0x%08X ", h.name, h.rva);
        if (!read(user, h.rva, b, sizeof b)) { out.push_back(std::string(head) + "unreadable"); continue; }
        const int m = find_arg_count_check(b, sizeof b);
        char mk[48];
        if (m >= 0) std::snprintf(mk, sizeof mk, "cmp[rcx+10h],0 at +%d ", m); else std::snprintf(mk, sizeof mk, "NO cmp[rcx+10h],0 in first 64 bytes ");
        out.push_back(std::string(head) + mk + "bytes=" + hex_bytes(b, sizeof b));
    }
    return out;
}

} // namespace weight_tap
