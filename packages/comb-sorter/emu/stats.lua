-- Tap STATS: totals for all combs. Combs in = combs the centrifuge finished,
-- loot per comb = how many of each item per comb centrifuged.
local scenario = EMU.load("default")
scenario.duration = 8
scenario.events = {
  { at = 7, "monitor_touch", "monitor_1", 4, 22 },
}
return scenario
