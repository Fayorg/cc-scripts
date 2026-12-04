-- A bigger 3x2 monitor: one row per comb type.
local scenario = EMU.load("default")
scenario.peripherals.monitor_1.blocks = { 3, 2 }
return scenario
