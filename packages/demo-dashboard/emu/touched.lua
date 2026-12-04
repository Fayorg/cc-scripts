-- Same setup as default, but someone touches the monitor after 1 second.
local scenario = EMU.load("default")
scenario.events = {
  { at = 1, "monitor_touch", "top", 10, 5 },
}
return scenario
