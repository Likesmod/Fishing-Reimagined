// weight-tap 0.2: live bridge for STATS::_STAT_FISH_CAUGHT arguments.
//
// The game calls the native handler on its script thread. A VISE NearHook detour (see plugin.cpp) copies the four
// argument cells into this ring and then runs the original handler untouched. The plugin's tick drains the ring and
// sends one "weight_tap:caught" event per call to Luau. No log parsing, no tracer, no allocation in the detour.
#pragma once
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <string>
#include <string_view>

namespace weight_tap {

// Layout VISE itself uses for a game native call (core/src/core_dll.cpp, Gta6NativeCallCtx). Verified on this build:
// the v0.30.3 native watch printed argc=4 and sane cells for STATS::_STAT_FISH_CAUGHT through this same layout.
struct NativeCallCtx {
    std::uint64_t* args;
    std::uint64_t* result;
    std::int32_t arg_count;
    std::int32_t reserved;
};

inline constexpr std::uint32_t kExpectedArgs = 4;   // ped (2 cells), int, float  (handler code: args+0x18 is the float)

struct CatchRecord {
    std::uint64_t seq = 0;
    std::uint64_t cells[4]{};
};

// Single consumer, producers use an atomic counter. Each slot publishes its seq last, so a half-written slot is never read.
class CatchRing {
public:
    static constexpr std::size_t kSlots = 16;

    void push(const std::uint64_t (&cells)[4]) noexcept
    {
        const std::uint64_t seq = head_.fetch_add(1, std::memory_order_acq_rel) + 1;
        Slot& s = slots_[seq % kSlots];
        s.seq.store(0, std::memory_order_release);
        for (int i = 0; i < 4; ++i) s.cells[i].store(cells[i], std::memory_order_relaxed);
        s.seq.store(seq, std::memory_order_release);
    }

    // Calls fn(const CatchRecord&) for each new record in order. Counts what could not be delivered.
    template <class Fn> void drain(Fn&& fn) noexcept
    {
        const std::uint64_t head = head_.load(std::memory_order_acquire);
        if (head == last_) return;
        std::uint64_t from = last_ + 1;
        if (head - last_ > kSlots) { dropped_ += head - last_ - kSlots; from = head - kSlots + 1; }
        for (std::uint64_t q = from; q <= head; ++q) {
            const Slot& s = slots_[q % kSlots];
            CatchRecord r;
            if (s.seq.load(std::memory_order_acquire) != q) { ++dropped_; continue; }
            for (int i = 0; i < 4; ++i) r.cells[i] = s.cells[i].load(std::memory_order_relaxed);
            if (s.seq.load(std::memory_order_acquire) != q) { ++dropped_; continue; }   // overwritten while copying
            r.seq = q;
            fn(r);
        }
        last_ = head;
    }
    std::uint64_t dropped() const noexcept { return dropped_; }
    std::uint64_t pushed() const noexcept { return head_.load(std::memory_order_acquire); }

private:
    struct Slot { std::atomic<std::uint64_t> seq{0}; std::atomic<std::uint64_t> cells[4]{}; };
    Slot slots_[kSlots];
    std::atomic<std::uint64_t> head_{0};
    std::uint64_t last_ = 0, dropped_ = 0;
};

using GuardedRead = bool (*)(const void* src, void* dst, std::size_t n);

struct TapState {
    CatchRing ring;
    std::atomic<bool> enabled{true};            // kill switch: when false the detour only passes the call through
    std::atomic<std::uint64_t> calls{0}, bad_shape{0}, read_fail{0};
    std::atomic<void*> original{nullptr};       // trampoline to the unmodified handler
};

// Everything the detour does besides calling the original. Never throws, never allocates, never blocks.
inline void record_call(TapState& st, const NativeCallCtx* ctx, GuardedRead rd) noexcept
{
    st.calls.fetch_add(1, std::memory_order_relaxed);
    if (!st.enabled.load(std::memory_order_relaxed)) return;
    NativeCallCtx frame{};
    if (!rd(ctx, &frame, sizeof frame)) { st.read_fail.fetch_add(1, std::memory_order_relaxed); return; }
    if (frame.arg_count != static_cast<std::int32_t>(kExpectedArgs) || !frame.args) { st.bad_shape.fetch_add(1, std::memory_order_relaxed); return; }
    std::uint64_t cells[4]{};
    if (!rd(frame.args, cells, sizeof cells)) { st.read_fail.fetch_add(1, std::memory_order_relaxed); return; }
    st.ring.push(cells);
}

inline std::string caught_json(const CatchRecord& r)
{
    std::string j = "{\"seq\":" + std::to_string(r.seq) + ",\"argc\":4,\"a\":[";
    for (int i = 0; i < 4; ++i) {
        if (i) j += ",";
        j += "[" + std::to_string(static_cast<std::uint32_t>(r.cells[i] & 0xFFFFFFFFull)) + "," +
             std::to_string(static_cast<std::uint32_t>(r.cells[i] >> 32)) + "]";
    }
    return j + "]}";
}

// Minimal parse of {"on":true} / {"on":false}. Returns -1 when absent or malformed.
inline int parse_on(std::string_view json)
{
    const auto k = json.find("\"on\"");
    if (k == json.npos) return -1;
    auto p = json.find(':', k + 4);
    if (p == json.npos) return -1;
    ++p;
    while (p < json.size() && (json[p] == ' ' || json[p] == '\t')) ++p;
    if (json.substr(p, 4) == "true") return 1;
    if (json.substr(p, 5) == "false") return 0;
    return -1;
}

} // namespace weight_tap
