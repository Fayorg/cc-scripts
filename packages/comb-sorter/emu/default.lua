-- Like computer 3 in-game: two barrels, a powered centrifuge and a 1x2 advanced
-- monitor on a wired network. Combs land in the input barrel over time, the
-- centrifuge turns one comb into wax + a material every half second.
--   ./emu run comb-sorter        tap CONFIG on the monitor
--   ./emu snap comb-sorter
-- Other scenarios load this one and change `incoming`, `settings` or `events`.

local INPUT, OUTPUT = "minecraft:barrel_1", "minecraft:barrel_2"
local CENTRIFUGE = "productivebees:powered_centrifuge_0"

-- Most Productive Bees combs are one item told apart by NBT; `nbt` is the hash CC shows.
-- Each comb gives one wax, and its material `chance` of the time (1 = every comb).
local function comb(kind, hash, chance)
  return {
    name = "productivebees:configurable_honeycomb", nbt = hash, displayName = kind .. " Honeycomb",
    material = { name = "minecraft:" .. kind:lower(), displayName = kind }, chance = chance,
  }
end
local COMBS = {
  diamond  = comb("Diamond", "6c1f0e9b2a7d4c1e8f3a5b7c9d0e1f2a", 0.25),
  iron     = comb("Iron", "1a2b3c4d5e6f708192a3b4c5d6e7f809", 0.5),
  gold     = comb("Gold", "9f8e7d6c5b4a39281706f5e4d3c2b1a0", 0.5),
  emerald  = comb("Emerald", "0a1b2c3d4e5f60718293a4b5c6d7e8f9", 0.25),
  redstone = comb("Redstone", "f0e1d2c3b4a5968778695a4b3c2d1e0f", 1),
  lapis    = comb("Lapis", "aa11bb22cc33dd44ee55ff6677889900", 1),
  honey    = {
    name = "minecraft:honeycomb", displayName = "Honeycomb",
    material = { name = "minecraft:honey_bottle", displayName = "Honey Bottle" }, chance = 1,
  },
}
local WAX = { name = "productivebees:wax", displayName = "Wax" }

local scenario = {
  computer = "advanced",
  duration = 6,
  settings = {
    ["comb-sorter.input"] = INPUT,
    ["comb-sorter.output"] = OUTPUT,
    -- Emerald combs were already set to skip the centrifuge.
    ["comb-sorter.combs"] = {
      shown = {},
      types = { ["productivebees:configurable_honeycomb#" .. COMBS.emerald.nbt] = { label = "Emerald", centrifuge = false } },
    },
  },
  combs = COMBS,
  -- Already in the input barrel at the start (not counted as arrivals).
  initial = { { "iron", 5 } },
  -- What lands in the input barrel: { seconds, comb, count }.
  incoming = {
    { 0.5, "diamond", 1 }, { 1, "iron", 2 }, { 1.5, "emerald", 1 }, { 2, "gold", 1 },
    { 2.5, "diamond", 1 }, { 3, "iron", 1 }, { 3.5, "honey", 3 }, { 4, "emerald", 1 },
  },
}

---------------------------------------------------------------------------
-- A tiny world of inventories shared by the mocks
---------------------------------------------------------------------------

local world = {}

local function same(a, b) return a.name == b.name and a.nbt == b.nbt end

-- Put up to `count` of `item` in slots first..last; returns how many fit.
local function insert(inv, item, count, first, last)
  local moved = 0
  for pass = 1, 2 do -- existing stacks first, then empty slots
    for slot = first or 1, last or inv.size do
      local stack, left = inv.slots[slot], count - moved
      if left <= 0 then return moved end
      if pass == 1 and stack and same(stack, item) then
        local n = math.min(64 - stack.count, left)
        stack.count, moved = stack.count + n, moved + n
      elseif pass == 2 and not stack then
        local n = math.min(64, left)
        inv.slots[slot] = { name = item.name, nbt = item.nbt, displayName = item.displayName, count = n }
        moved = moved + n
      end
    end
  end
  return moved
end

local start, nextArrival, lastProcessed, done

-- Moves the clock forward: arrivals in the input, combs processed in the centrifuge.
local function tick()
  local t = os.clock() - (start or os.clock())
  local incoming = scenario.incoming
  while incoming[nextArrival] and incoming[nextArrival][1] <= t do
    local _, kind, count = table.unpack(incoming[nextArrival])
    insert(world[INPUT], scenario.combs[kind], count)
    nextArrival = nextArrival + 1
  end
  local centrifuge = world[CENTRIFUGE]
  lastProcessed = lastProcessed or t
  while centrifuge.slots[1] and t - lastProcessed >= 0.5 do
    local stack = centrifuge.slots[1]
    local kind
    for _, c in pairs(scenario.combs) do
      if same(c, stack) then kind = c end
    end
    insert(centrifuge, WAX, 1, 2)
    done[kind] = (done[kind] or 0) + 1 -- the material drops on a fixed pattern, not at random
    if math.floor(done[kind] * kind.chance) > math.floor((done[kind] - 1) * kind.chance) then
      insert(centrifuge, kind.material, 1, 2)
    end
    centrifuge.honey = math.min(centrifuge.honey + 100, 8000)
    stack.count = stack.count - 1
    if stack.count == 0 then centrifuge.slots[1] = nil end
    lastProcessed = lastProcessed + 0.5
  end
  if not centrifuge.slots[1] then lastProcessed = t end
end

local function inventoryMethods(name)
  local function inv()
    tick()
    return world[name]
  end
  local function move(from, fromSlot, to, limit, toSlot)
    local stack = from.slots[fromSlot]
    if not stack then return 0 end
    local count = math.min(stack.count, limit or 64)
    if to.accepts and not to.accepts(stack) then return 0 end
    local moved = insert(to, stack, count, toSlot or to.firstInput, toSlot or to.lastInput)
    stack.count = stack.count - moved
    if stack.count <= 0 then from.slots[fromSlot] = nil end
    return moved
  end
  local function other(target)
    if not world[target] then error("Target '" .. tostring(target) .. "' does not exist", 0) end
    return world[target]
  end
  return {
    size = function() return inv().size end,
    getItemLimit = function() return 64 end,
    list = function()
      local out = {}
      for slot, stack in pairs(inv().slots) do out[slot] = { name = stack.name, count = stack.count, nbt = stack.nbt } end
      return out
    end,
    getItemDetail = function(slot)
      local stack = inv().slots[slot]
      if not stack then return nil end
      return { name = stack.name, count = stack.count, nbt = stack.nbt, displayName = stack.displayName, maxCount = 64 }
    end,
    pushItems = function(to, fromSlot, limit, toSlot) return move(inv(), fromSlot, other(to), limit, toSlot) end,
    pullItems = function(from, fromSlot, limit, toSlot) return move(other(from), fromSlot, inv(), limit, toSlot) end,
  }
end

local function isComb(item)
  for _, c in pairs(scenario.combs) do
    if same(c, item) then return true end
  end
  return false
end

function scenario.setup()
  start, nextArrival, lastProcessed, done = os.clock(), 1, nil, {}
  world[INPUT] = { size = 27, slots = {} }
  world[OUTPUT] = { size = 27, slots = {} }
  -- Slot 1 is the comb input, 2-10 the outputs.
  world[CENTRIFUGE] = { size = 10, slots = {}, honey = 2400, accepts = isComb, firstInput = 1, lastInput = 1 }
  for _, entry in ipairs(scenario.initial or {}) do
    insert(world[INPUT], scenario.combs[entry[1]], entry[2])
  end
  if scenario.outputFull then
    insert(world[OUTPUT], { name = "minecraft:cobblestone", displayName = "Cobblestone" }, 27 * 64)
  end
end

local centrifugeMethods = inventoryMethods(CENTRIFUGE)
centrifugeMethods.getEnergy = function() return 82000 end
centrifugeMethods.getEnergyCapacity = function() return 100000 end
centrifugeMethods.tanks = function()
  tick()
  return { { name = "productivebees:honey", amount = world[CENTRIFUGE].honey } }
end
centrifugeMethods.pushFluid = function() return 0 end
centrifugeMethods.pullFluid = function() return 0 end

scenario.peripherals = {
  monitor_1 = { type = "monitor", blocks = { 1, 2 } },
  [INPUT] = { type = { "minecraft:barrel", "inventory" }, methods = inventoryMethods(INPUT) },
  [OUTPUT] = { type = { "minecraft:barrel", "inventory" }, methods = inventoryMethods(OUTPUT) },
  [CENTRIFUGE] = {
    type = { "productivebees:powered_centrifuge", "inventory", "energy_storage", "fluid_storage" },
    methods = centrifugeMethods,
  },
}

return scenario
