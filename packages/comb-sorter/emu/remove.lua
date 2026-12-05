-- Open CONFIG, tap Diamond's x, confirm with "Remove?", then DONE. No more Diamond
-- combs arrive after 2.5s, so it stays off the list (a new one would bring it back).
local scenario = EMU.load("default")
scenario.duration = 7
scenario.events = {
  { at = 4.5, "monitor_touch", "monitor_1", 11, 22 },
  { at = 5, "monitor_touch", "monitor_1", 14, 6 },
  { at = 5.5, "monitor_touch", "monitor_1", 8, 7 },
  { at = 6, "monitor_touch", "monitor_1", 8, 22 },
}
return scenario
