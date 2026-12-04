-- First run: no barrels chosen yet, so it asks on the computer. Someone types 1 + Enter.
local scenario = EMU.load("default")
scenario.settings["comb-sorter.input"] = ""
scenario.settings["comb-sorter.output"] = ""
scenario.duration = 5
scenario.events = {
  { at = 1, "char", "1" },
  { at = 1.2, "key", keys.enter, false },
}
return scenario
