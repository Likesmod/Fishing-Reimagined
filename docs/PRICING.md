# Selling fish by weight

Open the fishing inventory with **F11** or **RB/R1 + D-pad Left**. The box above the fish details shows your current mode. Press **P**, **X** on Xbox or **Square** on PlayStation to switch. The stock total updates immediately, including fish you caught earlier. You can also switch with an empty inventory.

| Mode | How the game prices one fish |
| --- | --- |
| DEFAULT | The original [base prices](PRICE_TABLE.csv) plus 5% per pound, up to a 100% bonus. A fish without a weight gets its base price. |
| US MARKET | The species rate times the weight in whole ounces shown on the card, divided by 16. There is no weight cap. |

In US MARKET, a 5 lb red lionfish at $4.93/lb pays $25. The wallet uses whole dollars, so each fish rounds to the nearest dollar with a $1 minimum. A half dollar rounds up. Adding the individual amounts gives the same payout whether you sell separately or in a batch.

A fish with no recorded weight still shows N/A. It sells for one pound at its species rate. This leaves its weight unknown in storage. An unidentified species uses $1/lb.

## Saving your choice

The optional setting `initial_price_mode` in `scripts/lib/fishing_business_settings.luau` selects the starting mode for players without a saved preference. It accepts `"DEFAULT"` (the default) and `"MARKET"`. Existing settings files work unchanged.

VISE stores the choice under `fishing_price_mode_v1` for this script, shared across characters and saves. A switch updates the preference only after the write succeeds. Close the selling screen before switching. A pending payment or an unresolved transaction also blocks changes.

## Rate sources

These are fixed **2023** US commercial dockside prices in dollars per pound. The [species table](https://commercialfishing.com/species) summarizes [NOAA commercial landings](https://www.fisheries.noaa.gov/foss/f?p=215:200). Each rate uses the published landed value divided by landed pounds, rounded to cents. The mod uses the weight on the catch card without processing adjustments. [Landing weights can differ by product form](https://myfwc.com/research/saltwater/fishstats/commercial-fisheries/landings-in-florida/). The game makes no network requests for prices.

- **Species** uses a matching entry. American eel uses the [Virginia series](https://commercialfishing.com/species/eel-american/virginia) because [juvenile eels command very different prices](https://asmfc.org/species/american-Eel/).
- **Group** uses an aggregate for that type of fish.
- **Proxy** uses a different catch as a gameplay estimate. For example, [Florida prohibits commercial sales of common snook](https://myfwc.com/fishing/saltwater/recreational/snook/), so the mod uses striped bass for that sale. The table does not model fishing regulations.

| Fish in the game | USD/lb | Basis | Reference catch |
| --- | ---: | --- | --- |
| American Eel | 1.49 | Species | American eel (Virginia) |
| Atlantic Spadefish | 1.03 | Group | Spadefish (group) |
| Atlantic Spanish Mackerel | 1.58 | Species | Spanish mackerel |
| Atlantic Tarpon | 0.97 | Proxy | Ladyfish |
| Atlantic Thread Herring | 0.29 | Species | Atlantic Thread Herring |
| Black Drum | 1.38 | Species | Black Drum |
| Black Grouper | 7.30 | Species | Black Grouper |
| Bluegill | 1.17 | Proxy | White perch |
| Bluestriped Grunt | 1.93 | Group | Haemulidae grunts (family) |
| Candy Fish | 1.93 | Proxy | Haemulidae grunts (family) |
| Channel Catfish | 0.59 | Species | Channel Catfish |
| Cobia | 3.67 | Species | Cobia |
| Common Snook | 3.56 | Proxy | Striped bass |
| Great Barracuda | 1.94 | Species | Great Barracuda |
| Greater Amberjack | 2.07 | Species | Greater Amberjack |
| Green Moray Eel | 0.88 | Proxy | Conger eel |
| Hogfish | 5.72 | Species | Hogfish |
| Lake Chubsucker | 0.27 | Proxy | Buffalofishes |
| Largemouth Bass | 3.00 | Proxy | Crappies |
| Leonida Gar | 1.20 | Proxy | Alligator gar |
| Littlehead Porgy | 2.02 | Group | Porgies |
| Mahi-Mahi | 3.51 | Species | Dolphinfish |
| Northern Red Snapper | 5.42 | Species | Red snapper |
| Permit | 2.41 | Species | Permit |
| Red Lionfish | 4.93 | Species | Red Lionfish |
| Redbreast Sunfish | 1.17 | Proxy | White perch |
| Redfin Pickerel | 2.24 | Proxy | Yellow perch |
| Rock Sea Bass | 1.50 | Species | Rock Sea Bass |
| Salt Fish | 1.63 | Proxy | Mojarras |
| Spotted Moray Eel | 0.88 | Proxy | Conger eel |
| Stoplight Parrotfish | 6.12 | Group | Parrotfishes |
| Striped Bass | 3.56 | Species | Striped Bass |
| Tiger Grouper | 6.01 | Proxy | Red grouper |
| Yellowfin Tuna | 3.78 | Species | Yellowfin Tuna |
| Yellowtail Snapper | 4.34 | Species | Yellowtail Snapper |
