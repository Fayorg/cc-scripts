-- The output barrel is full: combs set to "direct" and the centrifuge's products pile up.
local scenario = EMU.load("default")
scenario.outputFull = true
return scenario
