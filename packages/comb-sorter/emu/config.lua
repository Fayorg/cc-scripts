-- Tap CONFIG after 3 seconds, then switch the second comb type (Diamond) to "direct".
local scenario = EMU.load("default")
scenario.events = {
  { at = 3, "monitor_touch", "monitor_1", 11, 22 },
  { at = 4, "monitor_touch", "monitor_1", 8, 7 },
}
return scenario
