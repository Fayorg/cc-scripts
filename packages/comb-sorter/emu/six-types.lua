-- Six comb types arrive. Only five fit: Lapis (last, at 7s) takes the place of Iron,
-- the one seen longest ago (Diamond came back at 5s).
local scenario = EMU.load("default")
scenario.duration = 9
scenario.initial = {}
scenario.incoming = {
  { 0.5, "diamond", 1 }, { 1, "iron", 1 },
  { 2.5, "gold", 1 }, { 3, "emerald", 1 },
  { 4.5, "redstone", 1 }, { 5, "diamond", 1 },
  { 7, "lapis", 2 },
}
return scenario
