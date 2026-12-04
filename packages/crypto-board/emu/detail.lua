-- The BTC page: offline data, someone taps the first coin row after 1 second.
local scenario = EMU.load("offline")
scenario.duration = 8 -- let a few polled trades arrive for the live chart
scenario.events = {
  { at = 1, "monitor_touch", "top", 5, 3 },
}
return scenario
