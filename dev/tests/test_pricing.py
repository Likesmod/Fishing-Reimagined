"""Run with python dev/tests/test_pricing.py and a Luau CLI on PATH (or set LUAU)."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[2] / "payload" / "scripts"

# Load the actual scripts into a temporary Luau chunk. No game, files or wallet are touched.
HOST = """
local function noop() end
local shown, saved, key, tick = {}, {}, nil, nil
local draw = {
    begin_frame=noop, end_frame=noop, font_source=noop, rect=noop, round_rect=noop, shape=noop, line=noop,
    text=function(s) shown[s]=true end, width=function() return 1920 end,
    cap_size=function(n) return n end, backend=function() return "game" end,
}
local function require(name)
    if name=="game_ui" then return {notice=noop,hint=noop} end
    if name=="ui_kit_draw" then return draw end
    if name=="fishing_business_settings" then return {} end
    error(name)
end
local vise = {
    input={just_pressed=function(k) return key==k end},
    native={available=function() return false end,call=noop},
    events={on=noop,emit=noop}, log=noop, on_tick=function(f) tick=f end,
    storage={get=function(k) return saved[k] end,
             set=function(k,v) saved[k]=v return true end},
}
"""

CHECKS = """
;(function()
    assert(pricing.mode=="DEFAULT" and inventory_open==false)
    local n=0
    for _,info in pairs(economy) do
        assert(info.cents_per_lb>0)
        for _,oz in ipairs({1,16,79,320,640}) do
            local expected=math.floor(info.price*(1600+math.min(oz*5,1600))/1600+0.5)
            assert(price_for(info,oz/16)==expected)
        end
        assert(price_for(info,nil)==info.price)
        n+=1
    end
    assert(n==35)
    stock={["7F81E808"]=1,["5A4CAEE5"]=1}
    weights={["7F81E808"]={4.5},["5A4CAEE5"]={5.0}}
    fish=2
    local old=stock_rows()
    local original=saved[STOCK_KEY]
    assert(stock_total()==4838)
    local function press(k) key=k tick(1/60) key=nil end
    press("P")
    assert(pricing.mode=="DEFAULT")
    press("F11")
    assert(inventory_open)
    press("P")
    assert(pricing.mode=="MARKET" and saved[pricing.key].mode=="MARKET")
    assert(old~=stock_rows() and stock_total()==41)
    assert(saved[STOCK_KEY]==original)
    assert(price_for(economy["Common Snook"],4.5)==16)
    assert(price_for(economy["Red Lionfish"],5.0)==25)
    assert(price_for(economy["Yellowfin Tuna"],100)==378)
    assert(price_for(economy["Black Drum"],nil)==1)
    assert(price_for(economy["Black Grouper"],nil)==7)
    assert(price_for(unknown_economy,0.01)==1)
    draw_inventory_panel()
    assert(shown["US MARKET"] and shown["$3.56"] and shown["$41"])
    pricing.mode="DEFAULT"
    pricing.load()
    assert(pricing.mode=="MARKET")
    locked=true
    press("P")
    locked=false
    assert(pricing.mode=="MARKET")
    local write=vise.storage.set
    vise.storage.set=function() return false end
    press("P")
    vise.storage.set=write
    assert(pricing.mode=="MARKET")
    pad_edge.X=true
    tick(1/60)
    pad_edge.X=false
    assert(pricing.mode=="DEFAULT" and stock_total()==4838)
    press("P")
    assert(pricing.mode=="MARKET")
    stock={["7F81E808"]=2,["5A4CAEE5"]=1}
    fish=3
    assert(stock_total()==45 and saved[STOCK_KEY]==original)
end)()
"""

SALE_CHECKS = """
;(function()
    api={rows=stock_rows,money=money,format_weight=format_weight,
        plan=function() return {} end,save_now=function() return true end,
        apply=function() return true end}
    local balance=100
    Wallet={MAX=999999999,ready=function() return true,balance end,
        add=function(_,amount) balance+=amount return balance end,
        balance=function() return balance end}
    Selling=M
    state="confirm"
    pricing.toggle()
    state="idle"
    journal={}
    pricing.toggle()
    journal=nil
    assert(pricing.mode=="MARKET")
    local view=rows_now()
    local all=view[#view]
    assert(all.is_all and all.sell.total==45 and all.sell.unweighed==1)
    local row=view[1]
    local savedView=M.view
    M.view=function() return {rows=view,sel=#view,footer={}} end
    shown={}
    draw_inventory_panel()
    assert(shown["MIXED"] and shown["$45"] and shown["1 LB PER N/A"])
    M.view=savedView
    local pick=sel_of(row)
    pick.mode="pick"
    pick.marks[1]=true
    refresh_sell(row)
    assert(row.sell.total==16)
    local sale={entries=all.fish,amount=45,rows_ref=stock_rows(),desc="all"}
    assert(perform(sale) and balance==145)
    pricing.toggle()
    assert(not perform(sale) and balance==145)
    print("PRICING PASS")
end)()
"""


class TestPricing(unittest.TestCase):
    def test_modes_and_sale(self):
        main = (SCRIPTS / "fishing_business_v020_inventory.luau").read_text(encoding="utf-8")
        sell = (SCRIPTS / "lib/fish_selling.luau").read_text(encoding="utf-8")
        # Give each script its normal local scope while exercising the same rows and prices.
        chunk = HOST + "\n;(function()\n" + main + CHECKS
        chunk += "\n;(function()\n" + sell.rsplit("return M", 1)[0] + SALE_CHECKS + "\nend)()\nend)()\n"
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "pricing.luau"
            path.write_text(chunk, encoding="utf-8")
            result = subprocess.run([os.environ.get("LUAU", "luau"), str(path)],
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("PRICING PASS", result.stdout)


if __name__ == "__main__":
    unittest.main()
