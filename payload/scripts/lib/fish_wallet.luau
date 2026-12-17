-- fish_wallet.luau 1.1 | The player's cash for Fishing Reimagined (GTA VI build 1.0.2.1). Only verified VISE natives; no memory offsets.
--
-- Reads and books one of the player's money buckets through VISE::_ADD_CASH ("u32,i64->i64": bucket pathset, delta; the bucket's new balance, or -1).
-- Units are whole dollars; VISE clamps a balance to 0..999,999,999 (core/src/cash.cpp).
--
-- What VISE's source says (v0.5.2, core/src/cash.cpp and docs/luau-cookbook.md "Money"):
--   * A delta of 0 only reads. It answers -1 when the bucket has no CURRENCY_CASH item (a $0 wallet has none) or when the inventory is not there (a save is loading).
--   * A positive delta on the WALLET with no item makes the game's own credit transaction (the call that books a wage), so a $0 wallet CAN be paid in v0.5.2 and later.
--     That call returns the credited amount at once; the item can show up in the inventory a moment later, so the balance is verified by reading it back.
--   * BANK and STASH are only changed when their item exists. An empty BANK cannot be credited.
--
-- So -1 from a read is ambiguous. It means "$0" when the inventory is demonstrably there, which this module decides by reading the other buckets: if any other bucket reads
-- a number, the inventory is up and the missing item is an empty bucket. If every bucket reads -1 nothing is known and the balance is "unavailable".
--
-- INVENTORY::_INVENTORY_GET_ITEM_QUANTITY_IN_PATHSET is NOT used for any decision: in the log it answered 25,000,000 / 100,000,000 / 75,000,000 for the three buckets,
-- which follow no balance. It is only printed by diagnose().
--
-- Buckets: WALLET = PATHSET_PLAYER_CURRENCY (on-hand cash, what is spent); BANK = PATHSET_PLAYER_CURRENCY_BANK; STASH = PATHSET_PLAYER_CURRENCY_STASH.

local M = {}
M.VERSION = "1.1"
M.BUCKETS = { WALLET = 0x96F2DE61, BANK = 0x545AA73A, STASH = 0xA1768710 }
M.CASH_ITEM = 0x7C407083
M.MAX = 999999999

local function ready()
    return vise ~= nil and vise.native ~= nil and type(vise.native.call) == "function"
        and type(vise.native.available) == "function" and vise.native.available() == true
end

local function num(v)
    if type(v) == "number" then return v end
    if type(v) == "string" then return tonumber(v) end
    return nil
end

function M.supported()
    if not ready() then return false, "natives are not available" end
    if type(vise.native.resolve) == "function" and vise.native.resolve("VISE::_ADD_CASH") == nil then
        return false, "VISE::_ADD_CASH is not offered by this VISE build"
    end
    return true
end

-- Raw result of VISE::_ADD_CASH: ok (the call ran), value (number or nil), raw (what came back), err.
local function raw_add(bucket, delta)
    local pathset = M.BUCKETS[bucket]
    if not pathset then return false, nil, nil, "unknown bucket " .. tostring(bucket) end
    if not ready() then return false, nil, nil, "natives are not available" end
    local ok, r = pcall(vise.native.call, "VISE::_ADD_CASH", "u32,i64->i64", pathset, delta)
    if not ok then return false, nil, nil, tostring(r) end
    return true, num(r), r, nil
end

-- Balance of an existing cash item through VISE::_ADD_CASH with delta 0. Returns balance, or nil and why.
function M.read(bucket)
    local ok, v, raw, err = raw_add(bucket, 0)
    if not ok then return nil, "the native call failed: " .. tostring(err) end
    if v == nil then return nil, "unexpected result type " .. type(raw) end
    if v < 0 then return nil, "no cash item in the " .. tostring(bucket) .. " bucket (the native answered -1)" end
    return v
end

-- Balance with the empty-bucket rule. Returns balance, kind ("item" | "empty"), or nil, nil, why.
function M.balance(bucket)
    local a, why = M.read(bucket)
    if a then return a, "item" end
    if not M.BUCKETS[bucket] then return nil, nil, why end
    -- The bucket has no item. It is empty only if the inventory is demonstrably there: another bucket must read a number.
    local ran_any = false
    for _, other in ipairs({ "WALLET", "BANK", "STASH" }) do
        if other ~= bucket then
            local ok, v = raw_add(other, 0)
            if ok and v ~= nil then ran_any = true; if v >= 0 then return 0, "empty" end end
        end
    end
    if not ran_any then return nil, nil, why end
    return nil, nil, "the inventory does not answer (every bucket read -1): a save may be loading"
end

-- Books a delta (positive pays, negative takes). Returns the balance the native reports, or nil and why. Verify with M.balance afterwards.
function M.add(bucket, delta)
    local ok, v, raw, err = raw_add(bucket, delta)
    if not ok then return nil, "the native call failed: " .. tostring(err) end
    if v == nil then return nil, "unexpected result type " .. type(raw) end
    if v < 0 then return nil, "the native answered -1" end
    return v
end

-- Independent read-only path through the inventory natives. NOT a balance (see the header); diagnose() prints it, nothing relies on it.
function M.read_independent(bucket)
    local pathset = M.BUCKETS[bucket]
    if not pathset then return nil, "unknown bucket" end
    if not ready() then return nil, "natives are not available" end
    local okp, ped = pcall(vise.native.call, "PLAYER::PLAYER_PED_ID", "->h")
    if not okp or type(ped) ~= "string" then return nil, "no player ped" end
    if type(vise.native.handle_valid) == "function" and not vise.native.handle_valid(ped) then return nil, "player ped handle invalid" end
    local oki, inv = pcall(vise.native.call, "INVENTORY::_INVENTORY_GET_INVENTORY_ID_FROM_PED", "h->i32", ped)
    inv = oki and num(inv) or nil
    if not inv or inv == 0 or inv == -1 then return nil, "no inventory id for the player ped" end
    local okq, q = pcall(vise.native.call, "INVENTORY::_INVENTORY_GET_ITEM_QUANTITY_IN_PATHSET", "i32,u32,u32->i64", inv, M.CASH_ITEM, pathset)
    q = okq and num(q) or nil
    if not q then return nil, "the quantity query failed" end
    return q
end

-- Is this bucket safe to pay into? Returns true, balance, nil, kind | false, nil, reason.
function M.ready(bucket)
    local ok, why = M.supported()
    if not ok then return false, nil, why end
    local b, kind, why_b = M.balance(bucket)
    if not b then return false, nil, "CANNOT READ " .. tostring(bucket) .. " CASH (" .. tostring(why_b) .. ")" end
    if kind == "empty" and bucket ~= "WALLET" then
        return false, nil, "NO CASH ITEM IN YOUR " .. tostring(bucket) .. ": VISE can only credit an empty WALLET"
    end
    return true, b, nil, kind
end

-- Read-only report for the log: every bucket with the empty-bucket rule applied, plus the raw answers.
function M.diagnose(say)
    local ok, why = M.supported()
    say("WALLET DIAG | module " .. M.VERSION .. " | _ADD_CASH usable=" .. tostring(ok) .. (why and (" (" .. why .. ")") or ""))
    if not ok then return end
    for _, name in ipairs({ "WALLET", "BANK", "STASH" }) do
        local callok, v, raw, err = raw_add(name, 0)
        local ind, why_i = M.read_independent(name)
        local b, kind = M.balance(name)
        say(string.format("WALLET DIAG | %s | _ADD_CASH(0): ran=%s value=%s type=%s%s | balance=%s (%s) | inventory path (not a balance, not used): %s%s",
            name, tostring(callok), tostring(v), type(raw), err and (" err=" .. err) or "",
            tostring(b), tostring(kind), tostring(ind), why_i and (" (" .. why_i .. ")") or ""))
    end
end

return M
