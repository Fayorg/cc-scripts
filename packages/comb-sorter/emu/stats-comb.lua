-- Tap a comb on the main screen (Iron, the first one) for its own totals.
local scenario = EMU.load("default")
scenario.duration = 8
scenario.events = {
  { at = 7, "monitor_touch", "monitor_1", 5, 3 },
}
return scenario
