// Offline logic test for catch_tap.hpp (ring, detour recording, JSON). Not a game test.
#include "../src/catch_tap.hpp"
#include "../src/prologue_dump.hpp"
#include <cstdio>
#include <iostream>
#include <thread>
#include <vector>
using namespace weight_tap;
static int g_fail = 0, g_n = 0;
#define CHECK(c) do { ++g_n; if (!(c)) { ++g_fail; std::cout << "FAIL line " << __LINE__ << ": " #c "\n"; } } while (0)

static bool rd_ok(const void* s, void* d, std::size_t n) { std::memcpy(d, s, n); return true; }
static bool rd_fail(const void*, void*, std::size_t) { return false; }
static int g_orig_calls = 0;
static std::uint64_t fake_original(NativeCallCtx*) { ++g_orig_calls; return 0x6A9400000001ull; }
// Same shape as the real detour in plugin.cpp
static std::uint64_t detour(NativeCallCtx* ctx, TapState* st, GuardedRead rd)
{
    record_call(*st, ctx, rd);
    using Orig = std::uint64_t (*)(NativeCallCtx*);
    auto o = reinterpret_cast<Orig>(st->original.load());
    return o ? o(ctx) : 0;
}
static std::uint64_t fbits(float f) { std::uint32_t b; std::memcpy(&b, &f, 4); return b; }

int main()
{
    // real values from your v0.30.3 log, call #2: cells 0xD946E7E5A28FB38 0x203506B1EFCC6 0x27ADE4A3F 0x240CE97CB
    std::uint64_t args[4] = {0xD946E7E5A28FB38ull, 0x203506B1EFCC6ull, 0x27ADE4A3Full, 0x240CE97CBull};
    NativeCallCtx ctx{args, nullptr, 4, 0};
    TapState st; st.original.store(reinterpret_cast<void*>(&fake_original));
    auto rv = detour(&ctx, &st, &rd_ok);
    CHECK(rv == 0x6A9400000001ull && g_orig_calls == 1);                    // original ran once, its rax is returned
    std::vector<CatchRecord> got;
    st.ring.drain([&](const CatchRecord& r) { got.push_back(r); });
    CHECK(got.size() == 1 && got[0].seq == 1 && got[0].cells[3] == 0x240CE97CBull && got[0].cells[2] == 0x27ADE4A3Full);
    float f; std::uint32_t lo = static_cast<std::uint32_t>(got[0].cells[3] & 0xFFFFFFFF); std::memcpy(&f, &lo, 4);
    CHECK(f > 6.4560f && f < 6.4561f);                                       // 6.456029415 lb, matches your 6 LB 7 OZ screenshot
    std::string j = caught_json(got[0]);
    auto pair = [](std::uint64_t c) { return "[" + std::to_string((std::uint32_t)(c & 0xFFFFFFFFull)) + "," + std::to_string((std::uint32_t)(c >> 32)) + "]"; };
    CHECK(j == "{\"seq\":1,\"argc\":4,\"a\":[" + pair(args[0]) + "," + pair(args[1]) + "," + pair(args[2]) + "," + pair(args[3]) + "]}");
    CHECK(pair(args[3]) == "[1087281099,2]" && pair(args[2]) == "[2061388351,2]");   // 0x40CE97CB, 0x7ADE4A3F: values a Luau reader will see
    st.ring.drain([&](const CatchRecord&) { got.push_back({}); });
    CHECK(got.size() == 1);                                                  // no duplicate on re-drain

    // wrong shape / unreadable / disabled: original still runs, nothing recorded
    g_orig_calls = 0; NativeCallCtx bad{args, nullptr, 3, 0};
    detour(&bad, &st, &rd_ok); CHECK(st.bad_shape.load() == 1 && g_orig_calls == 1);
    NativeCallCtx nullargs{nullptr, nullptr, 4, 0}; detour(&nullargs, &st, &rd_ok); CHECK(st.bad_shape.load() == 2);
    detour(&ctx, &st, &rd_fail); CHECK(st.read_fail.load() == 1 && g_orig_calls == 3);
    st.enabled.store(false); detour(&ctx, &st, &rd_ok); CHECK(g_orig_calls == 4 && st.ring.pushed() == 1);   // kill switch: pass-through
    st.enabled.store(true);
    TapState no_orig; CHECK(detour(&ctx, &no_orig, &rd_ok) == 0);            // defensive: missing trampoline does not crash

    // order, overflow accounting
    TapState s2; std::vector<std::uint64_t> seqs;
    for (int i = 0; i < 5; ++i) { std::uint64_t c[4] = {1, 2, 3, fbits(1.f + i)}; s2.ring.push(c); }
    s2.ring.drain([&](const CatchRecord& r) { seqs.push_back(r.seq); });
    CHECK((seqs == std::vector<std::uint64_t>{1, 2, 3, 4, 5}) && s2.ring.dropped() == 0);
    seqs.clear();
    for (int i = 0; i < 40; ++i) { std::uint64_t c[4] = {1, 2, 3, 4}; s2.ring.push(c); }
    s2.ring.drain([&](const CatchRecord& r) { seqs.push_back(r.seq); });
    CHECK(seqs.size() == 16 && seqs.front() == 30 && seqs.back() == 45 && s2.ring.dropped() == 24);   // oldest lost, loss is counted

    // concurrent producers + consumer: every delivered record is intact and in increasing order
    TapState s3; std::atomic<bool> stop{false}; std::uint64_t last = 0; bool ordered = true, intact = true; std::uint64_t delivered = 0;
    auto prod = [&](std::uint64_t tag) { for (int i = 0; i < 20000; ++i) { std::uint64_t c[4] = {tag, tag, tag, tag}; s3.ring.push(c); } };
    std::thread t1(prod, 7), t2(prod, 9);
    std::thread cons([&] { while (!stop.load()) s3.ring.drain([&](const CatchRecord& r) { if (r.seq <= last) ordered = false; last = r.seq; if (!(r.cells[0] == r.cells[1] && r.cells[1] == r.cells[2] && r.cells[2] == r.cells[3] && (r.cells[0] == 7 || r.cells[0] == 9))) intact = false; ++delivered; }); });
    t1.join(); t2.join(); std::this_thread::sleep_for(std::chrono::milliseconds(50)); stop = true; cons.join();
    s3.ring.drain([&](const CatchRecord& r) { if (r.seq <= last) ordered = false; last = r.seq; ++delivered; });
    CHECK(ordered && intact && delivered + s3.ring.dropped() == 40000);

    CHECK(parse_on("{\"on\":false}") == 0 && parse_on("{\"on\": true}") == 1 && parse_on("x") == -1);
    // prologue bytes in plugin.cpp must be the bytes from the log
    static const std::uint8_t want[16] = {0x56,0x57,0x48,0x83,0xEC,0x38,0x83,0x79,0x10,0x00,0x48,0x89,0xCE,0x78,0x3A,0x48};
    CHECK(hex_bytes(want, 16) == "56 57 48 83 EC 38 83 79 10 00 48 89 CE 78 3A 48");
    std::cout << (g_n - g_fail) << "/" << g_n << " checks passed\n";
    return g_fail != 0;
}
