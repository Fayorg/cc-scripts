--[[
  Comb sorter for Productive Bees (CC: Tweaked)
  ---------------------------------------------
  Combs arrive in an input inventory (a barrel). Each comb type either goes
  into the centrifuge or straight to the output inventory. Whatever comes out
  of the centrifuge goes to the output too.

  The monitor shows how many combs of each type arrive per hour, for the 5
  types that arrived most recently. Tap CONFIG on it to choose, per type,
  whether it gets centrifuged, or tap x to take a type off the list (it comes
  back if that comb arrives again). New types are centrifuged until you change them.
  Tap STATS (or a comb) for totals: combs centrifuged, items out, combs sent
  direct, and the loot per comb. RESET there starts the totals again.

  Needs:  an input and an output inventory, a Productive Bees centrifuge and an
          Advanced Monitor (1x2 blocks or bigger), all next to the computer or on
          its wired modem network.

  Install:        ccpkg install comb-sorter
  Start on boot:  ccpkg role comb-sorter
  The first run asks which inventory is the input and which is the output.
  To pick again:  comb-sorter setup
  Settings:       run "set" to list them, e.g. set comb-sorter.textScale 1

  Hold Ctrl+T to stop.
]]

local ui = require("ui")

-- Per-computer settings; their defaults and descriptions show up in the `set` program.
local function option(name, default, description)
  local key = "comb-sorter." .. name
  settings.define(key, { default = default, description = description, type = type(default) })
  return settings.get(key)
end

local CONFIG = {
  input      = option("input", "", "Inventory where the combs arrive, e.g. minecraft:barrel_1. `comb-sorter setup` picks it."),
  output     = option("output", "", "Inventory everything ends up in. `comb-sorter setup` picks it."),
  centrifuge = option("centrifuge", "", "Name of the centrifuge. Empty = the first one found."),
  monitor    = option("monitor", "", "Side or name of the monitor. Empty = the first one found."),
  textScale  = option("textScale", 0, "Monitor text scale from 0.5 to 5, or 0 to pick automatically."),
}

-- Every comb type seen, and which ones are on the monitor. Changed from the CONFIG menu.
local COMBS_SETTING = "comb-sorter.combs"
settings.define(COMBS_SETTING, {
  default = {}, type = "table",
  description = "Comb types seen and whether each is centrifuged. Change it from the monitor's CONFIG menu.",
})

-- Totals since the last reset, shown on the STATS page.
local STATS_SETTING = "comb-sorter.stats"
settings.define(STATS_SETTING, {
  default = {}, type = "table",
  description = "Totals for the monitor's STATS page. RESET there clears them.",
})

local MAX_SHOWN = 5     -- comb types on the monitor
local RATE_WINDOW = 3600 -- rates count the combs that arrived in the last hour...
local MIN_SPAN = 60      -- ...or since the start, but at least a minute
local INTERVAL = 2       -- seconds between checks
local MENU_TIMEOUT = 60  -- seconds without a tap before the CONFIG menu closes
local SAVE_EVERY = 300   -- seconds between saves when only "last seen" times changed

local COLOURS = {
  bg = colours.black, text = colours.white, dim = colours.lightGrey, faint = colours.grey,
  titleBg = colours.yellow, titleText = colours.black, rate = colours.yellow,
  centrifuge = colours.orange, direct = colours.lightBlue, problem = colours.red,
  buttonBg = colours.grey, buttonText = colours.white, doneBg = colours.lime, doneText = colours.black,
}

local function now() return os.epoch("utc") / 1000 end

-------------------------------------------------------------------------------
-- State
-------------------------------------------------------------------------------

local saved = settings.get(COMBS_SETTING)
local types = type(saved.types) == "table" and saved.types or {} -- key -> { label, centrifuge, seen }
local shown = {}                                                   -- keys on the monitor, oldest first
for _, key in ipairs(type(saved.shown) == "table" and saved.shown or {}) do
  if types[key] and #shown < MAX_SHOWN then shown[#shown + 1] = key end
end

local savedStats = settings.get(STATS_SETTING)
local function tableOr(value) return type(value) == "table" and value or {} end
local stats = {
  since = tonumber(savedStats.since) or now(),
  combs = tableOr(savedStats.combs),   -- comb key -> { centrifuged, direct, loot = { item key -> count } }
  loot = tableOr(savedStats.loot),     -- item key -> count out of the centrifuge, all comb types
  labels = tableOr(savedStats.labels), -- item key -> name to show
}

local startTime = now()
local arrivals = {}     -- key -> list of { t, count } from the last RATE_WINDOW
local previous = nil    -- key -> how many should be left in the input after the last moves
local waitingSince = {} -- key -> since when it waits for the centrifuge (fair turns)
local lastTurn = {}     -- key -> when it last went into the centrifuge
local refused = {}      -- key -> true when the centrifuge would not take it
local lastInside = nil  -- key -> combs in the centrifuge after the last moves
local feeding = nil     -- comb type the centrifuge works on: what comes out counts for it
local status = { problems = {}, waiting = 0 }
local view, lastTouch = "main", 0
local confirmRemove = nil -- comb type whose x was just tapped in the CONFIG menu
local confirmReset = false -- RESET was just tapped on the STATS page
local statsKey = nil      -- comb type on the STATS page, nil for all of them
local lastSave, unsaved = now(), false

local function save(force)
  if not force and not (unsaved and now() - lastSave >= SAVE_EVERY) then return end
  settings.set(COMBS_SETTING, { shown = shown, types = types })
  settings.set(STATS_SETTING, stats)
  settings.save()
  lastSave, unsaved = now(), false
end

local function log(text)
  term.setTextColour(colours.lightGrey)
  write(os.date("%H:%M:%S") .. " ")
  term.setTextColour(colours.white)
  print(text)
end

-------------------------------------------------------------------------------
-- Comb types and rates
-------------------------------------------------------------------------------

-- Most Productive Bees combs are the same item with different NBT, so the NBT
-- hash is part of what makes a type.
local function keyOf(item)
  return item.nbt and (item.name .. "#" .. item.nbt) or item.name
end

local function shortLabel(displayName, name)
  local label = displayName or name:match(":(.+)$") or name
  return (label:gsub(" Honeycomb$", ""):gsub(" Comb$", ""))
end

local function learn(key, item, slot)
  if types[key] then return end
  local ok, detail = pcall(peripheral.call, CONFIG.input, "getItemDetail", slot)
  types[key] = { label = shortLabel(ok and detail and detail.displayName, item.name), centrifuge = true }
  log("New comb type: " .. types[key].label)
  save(true)
end

local function seenAt(key) return types[key] and types[key].seen or 0 end

-- Mark a type as just seen; it takes the place of the least recent one on the monitor.
local function promote(key, t)
  local kind = types[key]
  if not kind then return end
  kind.seen, unsaved = t, true
  for _, k in ipairs(shown) do
    if k == key then return end
  end
  if #shown < MAX_SHOWN then
    shown[#shown + 1] = key
  else
    local oldest = 1
    for i = 2, #shown do
      if seenAt(shown[i]) < seenAt(shown[oldest]) then oldest = i end
    end
    shown[oldest] = key
  end
  save(true)
end

local function record(key, count, t)
  local list = arrivals[key] or {}
  arrivals[key] = list
  list[#list + 1] = { t = t, count = count }
end

local function pruneArrivals(t)
  for key, list in pairs(arrivals) do
    local keep = {}
    for _, a in ipairs(list) do
      if t - a.t <= RATE_WINDOW then keep[#keep + 1] = a end
    end
    arrivals[key] = #keep > 0 and keep or nil
  end
end

local function ratePerHour(key, t)
  local total = 0
  for _, a in ipairs(arrivals[key] or {}) do
    if t - a.t <= RATE_WINDOW then total = total + a.count end
  end
  local span = math.min(RATE_WINDOW, math.max(MIN_SPAN, t - startTime))
  return total * 3600 / span
end

local function formatRate(r)
  if r >= 1000 then return ui.short(math.floor(r + 0.5)) .. "/h" end
  if r >= 10 then return ("%d/h"):format(math.floor(r + 0.5)) end
  if r > 0 then return ("%.1f/h"):format(r) end
  return "0/h"
end

-------------------------------------------------------------------------------
-- Totals
-------------------------------------------------------------------------------

local function combStats(key)
  local c = stats.combs[key]
  if not c then
    c = { centrifuged = 0, direct = 0, loot = {} }
    stats.combs[key] = c
  end
  return c
end

local function tally(key, field, n)
  local c = combStats(key)
  c[field] = (c[field] or 0) + n
  unsaved = true
end

-- Only one comb type is in the centrifuge at a time, so what comes out is its loot.
local function countLoot(item, n)
  stats.loot[item] = (stats.loot[item] or 0) + n
  if feeding then
    local loot = combStats(feeding).loot
    loot[item] = (loot[item] or 0) + n
  end
  unsaved = true
end

local function resetStats()
  stats = { since = now(), combs = {}, loot = {}, labels = stats.labels }
  log("Totals reset")
  save(true)
end

-- Totals for one comb type, or for all of them when key is nil. Loot is sorted, most first.
local function totalsFor(key)
  local result = { centrifuged = 0, direct = 0, out = 0, loot = {} }
  for k, c in pairs(stats.combs) do
    if not key or k == key then
      result.centrifuged = result.centrifuged + (c.centrifuged or 0)
      result.direct = result.direct + (c.direct or 0)
    end
  end
  local loot = stats.loot
  if key then loot = stats.combs[key] and stats.combs[key].loot or {} end
  for item, n in pairs(loot) do
    result.loot[#result.loot + 1] = { item = item, count = n }
    result.out = result.out + n
  end
  table.sort(result.loot, function(a, b)
    if a.count ~= b.count then return a.count > b.count end
    return a.item < b.item
  end)
  return result
end

-- At most 4 characters, to fit next to the labels on a narrow monitor.
local function formatCount(n)
  if n < 10000 then return tostring(n) end
  if n < 1e6 then return math.floor(n / 1000) .. "k" end
  return ui.short(n)
end

local function formatPercent(p)
  if p < 10 then return ("%.1f%%"):format(p) end
  return ("%d%%"):format(math.floor(p + 0.5))
end

local function formatDuration(seconds)
  local m = math.floor(seconds / 60)
  if m < 60 then return m .. "m" end
  local h = math.floor(m / 60)
  if h < 24 then return ("%dh %dm"):format(h, m % 60) end
  return ("%dd %dh"):format(math.floor(h / 24), h % 24)
end

-------------------------------------------------------------------------------
-- Peripherals
-------------------------------------------------------------------------------

local function isCentrifuge(name)
  for _, kind in ipairs({ peripheral.getType(name) }) do
    if kind:find("centrifuge") then return true end
  end
  return false
end

local function findCentrifuge()
  if CONFIG.centrifuge ~= "" then
    return peripheral.isPresent(CONFIG.centrifuge) and CONFIG.centrifuge or nil
  end
  for _, name in ipairs(peripheral.getNames()) do
    if isCentrifuge(name) and peripheral.hasType(name, "inventory") then return name end
  end
end

local function readCentrifuge(name)
  status.energy, status.capacity, status.honey = nil, nil, nil
  if peripheral.hasType(name, "energy_storage") then
    status.energy = peripheral.call(name, "getEnergy")
    status.capacity = peripheral.call(name, "getEnergyCapacity")
  end
  if peripheral.hasType(name, "fluid_storage") then
    local honey = 0
    for _, tank in pairs(peripheral.call(name, "tanks")) do honey = honey + (tank.amount or 0) end
    status.honey = honey
  end
end

-------------------------------------------------------------------------------
-- One round: empty the centrifuge, count what arrived, move it on
-------------------------------------------------------------------------------

local function cycle()
  local t = now()
  local input, output = CONFIG.input, CONFIG.output
  if not peripheral.isPresent(input) then
    status.problems, previous, lastInside = { "Input missing" }, nil, nil
    return
  end
  if not peripheral.isPresent(output) then
    status.problems, previous, lastInside = { "Output missing" }, nil, nil
    return
  end
  local centrifuge = findCentrifuge()
  local problems, moves, full = {}, {}, false

  -- What the centrifuge made goes to the output. Comb types set to "centrifuge"
  -- are its input, so those stay.
  local inside, insideCount = {}, 0
  local combsIn, stuck = {}, false -- combsIn: comb key -> count in the centrifuge, any route
  if centrifuge then
    local list = peripheral.call(centrifuge, "list")
    for _, item in pairs(list) do
      local key = keyOf(item)
      if types[key] then combsIn[key] = (combsIn[key] or 0) + item.count end
      if types[key] and types[key].centrifuge then
        if not inside[key] then insideCount = insideCount + 1 end
        inside[key] = true
      end
    end
    -- Combs that left the centrifuge's input since last time were centrifuged.
    -- At the first look nothing is counted, not even what it made before.
    local counting = lastInside ~= nil
    for key, before in pairs(lastInside or {}) do
      local done = before - (combsIn[key] or 0)
      if done > 0 then tally(key, "centrifuged", done) end
    end
    if insideCount == 1 then feeding = next(inside) end

    local made = 0
    for slot, item in pairs(list) do
      local key = keyOf(item)
      if not inside[key] then
        if not types[key] and not stats.labels[key] then
          local ok, detail = pcall(peripheral.call, centrifuge, "getItemDetail", slot)
          stats.labels[key] = ok and detail and detail.displayName or item.name:match(":(.+)$") or item.name
        end
        local moved = peripheral.call(centrifuge, "pushItems", output, slot)
        made = made + moved
        if moved > 0 and types[key] then
          -- A comb switched to "direct" while it was in the centrifuge.
          combsIn[key] = combsIn[key] - moved
          tally(key, "direct", moved)
        elseif moved > 0 and counting then
          countLoot(key, moved)
        end
        if moved < item.count then full, stuck = true, true end
      end
    end
    if made > 0 then moves[#moves + 1] = made .. " from centrifuge" end
    readCentrifuge(centrifuge)
  else
    status.energy, status.capacity, status.honey = nil, nil, nil
  end

  -- What arrived: what is in the input now, minus what was left there last time.
  local items = peripheral.call(input, "list")
  local totals = {}
  for slot, item in pairs(items) do
    local key = keyOf(item)
    totals[key] = (totals[key] or 0) + item.count
    learn(key, item, slot)
  end
  -- Alphabetical, so types that arrive together always line up the same way.
  local keys, listed = {}, {}
  for _, list in ipairs({ totals, previous or {} }) do
    for key in pairs(list) do
      if not listed[key] and types[key] then keys[#keys + 1], listed[key] = key, true end
    end
  end
  table.sort(keys, function(a, b) return types[a].label < types[b].label end)
  for _, key in ipairs(keys) do
    if not previous then
      promote(key, t) -- first look: count nothing yet
    else
      local arrived = (totals[key] or 0) - (previous[key] or 0)
      if arrived > 0 then
        record(key, arrived, t)
        promote(key, t)
      end
    end
  end

  -- The centrifuge takes one type at a time. The type that has waited longest
  -- goes next (on a tie, the one whose last turn is oldest), and the type
  -- inside is only topped up when no other type is waiting.
  local waiting = {}
  for key in pairs(waitingSince) do
    if not totals[key] or not types[key].centrifuge then waitingSince[key] = nil end
  end
  for key in pairs(totals) do
    if types[key].centrifuge then
      waitingSince[key] = waitingSince[key] or t
      waiting[#waiting + 1] = key
    end
  end
  table.sort(waiting, function(a, b)
    if waitingSince[a] ~= waitingSince[b] then return waitingSince[a] < waitingSince[b] end
    local ta, tb = lastTurn[a] or 0, lastTurn[b] or 0
    if ta ~= tb then return ta < tb end
    return a < b
  end)
  -- A new type only goes in once the last one's loot is out, so the loot is
  -- counted for the right type.
  local turn
  if centrifuge and insideCount == 0 and not stuck then
    turn = waiting[1]
  elseif centrifuge and insideCount == 1 then
    turn = next(inside)
    for _, key in ipairs(waiting) do
      if key ~= turn then turn = nil break end
    end
  end

  local remaining, sent = {}, {}
  for key, count in pairs(totals) do remaining[key] = count end
  for slot, item in pairs(items) do
    local key = keyOf(item)
    local target
    if not types[key].centrifuge then
      target = output
    elseif key == turn then
      target = centrifuge
    end
    if target then
      local moved = peripheral.call(input, "pushItems", target, slot)
      remaining[key] = remaining[key] - moved
      sent[key] = (sent[key] or 0) + moved
      if target == output then
        if moved > 0 then tally(key, "direct", moved) end
        if moved < item.count then full = true end
      end
    end
  end
  if turn and (sent[turn] or 0) > 0 then
    feeding = turn
    combsIn[turn] = (combsIn[turn] or 0) + sent[turn]
  end
  lastInside = centrifuge and combsIn or nil
  for key, count in pairs(sent) do
    if count > 0 then
      table.insert(moves, 1, ("%d %s > %s"):format(count, types[key].label, types[key].centrifuge and "centrifuge" or "output"))
    end
  end

  if turn and totals[turn] then
    -- Back of the queue: whatever did not fit waits from now.
    lastTurn[turn] = t
    waitingSince[turn] = remaining[turn] > 0 and t or nil
    if (sent[turn] or 0) == 0 and insideCount == 0 then
      if not refused[turn] then log("The centrifuge does not take " .. types[turn].label) end
      refused[turn] = true
    else
      refused[turn] = nil
    end
  end
  for key in pairs(refused) do
    if totals[key] and types[key].centrifuge then
      problems[#problems + 1] = types[key].label .. " refused"
    else
      refused[key] = nil
    end
  end

  previous = remaining
  local left, needsCentrifuge = 0, false
  for key, count in pairs(remaining) do
    if count > 0 then
      left = left + count
      if types[key].centrifuge then needsCentrifuge = true end
    end
  end
  status.waiting = left
  if full then table.insert(problems, 1, "Output full") end
  if not centrifuge and needsCentrifuge then table.insert(problems, 1, "No centrifuge") end
  status.problems = problems

  pruneArrivals(t)
  save(false)
  if #moves > 0 then log(table.concat(moves, ", ")) end
end

-------------------------------------------------------------------------------
-- Monitor
-------------------------------------------------------------------------------

local mon, monName, buffer, monW, monH
local hits = {} -- tappable areas from the last draw

local function pickScale()
  if CONFIG.textScale > 0 then
    mon.setTextScale(CONFIG.textScale)
    return
  end
  -- Largest text that fits: tall and narrow (2 rows per comb) or wide (1 row).
  for scale = 5, 0.5, -0.5 do
    mon.setTextScale(scale)
    local w, h = mon.getSize()
    if (w >= 15 and h >= 24) or (w >= 26 and h >= 18) then return end
  end
  mon.setTextScale(0.5)
end

local function attachMonitor()
  mon, monName, buffer = nil, nil, nil
  if CONFIG.monitor ~= "" then
    if peripheral.hasType(CONFIG.monitor, "monitor") then
      mon, monName = peripheral.wrap(CONFIG.monitor), CONFIG.monitor
    end
  else
    mon = peripheral.find("monitor")
    monName = mon and peripheral.getName(mon)
  end
  if not mon then return end
  pickScale()
  monW, monH = mon.getSize()
  buffer = window.create(mon, 1, 1, monW, monH, false)
end

local function button(x1, y1, x2, y2, label, fg, bg, action)
  ui.fill(buffer, x1, y1, x2 - x1 + 1, y2 - y1 + 1, bg)
  local text = ui.fit(label, x2 - x1 + 1)
  ui.text(buffer, x1 + math.floor((x2 - x1 + 1 - #text) / 2), math.floor((y1 + y2) / 2), text, fg, bg)
  hits[#hits + 1] = { x1 = x1, y1 = y1, x2 = x2, y2 = y2, action = action }
end

-- Two 3-row buttons side by side; each is { label, fg, bg, action }.
local function buttonPair(top, left, right)
  local bw = math.min(math.floor((monW - 3) / 2), 12)
  local x = math.floor((monW - 2 * bw - 1) / 2) + 1
  button(x, top, x + bw - 1, top + 2, table.unpack(left))
  button(x + bw + 1, top, x + 2 * bw, top + 2, table.unpack(right))
end

local function title(text)
  ui.fill(buffer, 1, 1, monW, 1, COLOURS.titleBg)
  ui.center(buffer, 1, ui.fit(text, monW), COLOURS.titleText, COLOURS.titleBg)
end

-- A label on the left and a value on the right of one row.
local function row(y, label, value, valueColour)
  ui.text(buffer, 2, y, label, COLOURS.dim, COLOURS.bg)
  ui.text(buffer, monW - #value, y, value, valueColour or COLOURS.text, COLOURS.bg)
end

local function routeColour(key)
  return types[key].centrifuge and COLOURS.centrifuge or COLOURS.direct
end

local function drawMain()
  local w, h, t = monW, monH, now()
  local narrow = w < 26
  title("Combs per hour")

  -- Top: one entry per comb type, with a colour chip for where it goes.
  local y = narrow and 2 or 3
  if #shown == 0 then
    ui.text(buffer, 2, y + 1, ui.fit("No combs yet", w - 2), COLOURS.dim, COLOURS.bg)
  end
  for _, key in ipairs(shown) do
    local rate = formatRate(ratePerHour(key, t))
    local rows = narrow and 2 or 1
    if narrow then
      ui.fill(buffer, 1, y, 1, 2, routeColour(key))
      ui.text(buffer, 3, y, ui.fit(types[key].label, w - 2), COLOURS.text, COLOURS.bg)
      ui.text(buffer, w - #rate + 1, y + 1, rate, COLOURS.rate, COLOURS.bg)
    else
      ui.fill(buffer, 1, y, 2, 1, routeColour(key))
      ui.text(buffer, 4, y, ui.fit(types[key].label, w - #rate - 5), COLOURS.text, COLOURS.bg)
      ui.text(buffer, w - #rate, y, rate, COLOURS.rate, COLOURS.bg)
    end
    -- Tapping a comb opens its totals.
    hits[#hits + 1] = { x1 = 1, y1 = y, x2 = w, y2 = y + rows - 1, action = function()
      view, statsKey = "stats", key
    end }
    y = y + rows
  end

  -- Bottom: legend, centrifuge status, problems and the CONFIG button.
  y = math.max(narrow and 13 or 10, math.floor(h / 2) + 1)
  local chip = narrow and 1 or 2
  ui.fill(buffer, 1, y, chip, 1, COLOURS.centrifuge)
  ui.text(buffer, chip + 2, y, "centrifuge", COLOURS.dim, COLOURS.bg)
  local x = 1
  if narrow then y = y + 1 else x = chip + 14 end
  ui.fill(buffer, x, y, chip, 1, COLOURS.direct)
  ui.text(buffer, x + chip + 1, y, "direct", COLOURS.dim, COLOURS.bg)
  y = y + 2

  local buttonTop = h >= 24 and h - 3 or h - 2
  local lines = {}
  if status.energy and status.capacity and status.capacity > 0 then
    lines[#lines + 1] = { "Power", ("%d%%"):format(math.floor(status.energy / status.capacity * 100 + 0.5)) }
  end
  if status.honey then lines[#lines + 1] = { "Honey", ("%.1f B"):format(status.honey / 1000) } end
  lines[#lines + 1] = { "Waiting", tostring(status.waiting) }
  for _, line in ipairs(lines) do
    if y >= buttonTop then break end
    row(y, line[1], line[2])
    y = y + 1
  end
  for _, problem in ipairs(status.problems) do
    if y >= buttonTop then break end
    ui.text(buffer, 2, y, ui.fit(problem, w - 2), COLOURS.problem, COLOURS.bg)
    y = y + 1
  end

  buttonPair(buttonTop,
    { "STATS", COLOURS.buttonText, COLOURS.buttonBg, function() view, statsKey = "stats", nil end },
    { "CONFIG", COLOURS.buttonText, COLOURS.buttonBg, function() view = "menu" end })
end

-- Totals for all combs or one type: < and > step through them.
local function drawStats()
  local w, h = monW, monH
  local narrow = w < 26
  local choices, index = { false }, 1
  for _, key in ipairs(shown) do
    choices[#choices + 1] = key
    if key == statsKey then index = #choices end
  end
  if index == 1 then statsKey = nil end -- taken off the list meanwhile
  local function step(by)
    return function() statsKey = choices[(index - 1 + by) % #choices + 1] or nil end
  end

  title("Totals")
  button(1, 2, 3, 4, "<", COLOURS.buttonText, COLOURS.buttonBg, step(-1))
  button(w - 2, 2, w, 4, ">", COLOURS.buttonText, COLOURS.buttonBg, step(1))
  hits[#hits + 1] = { x1 = 4, y1 = 2, x2 = w - 3, y2 = 4, action = step(1) }
  local name = statsKey and types[statsKey].label or "All combs"
  ui.center(buffer, 3, ui.fit(name, w - 6), statsKey and routeColour(statsKey) or COLOURS.text, COLOURS.bg)

  local total = totalsFor(statsKey)
  row(6, "Combs in", formatCount(total.centrifuged))
  row(7, "Loot out", formatCount(total.out))
  row(8, "Direct", formatCount(total.direct))
  row(9, "Since", formatDuration(now() - stats.since), COLOURS.dim)

  -- Loot per comb centrifuged: 50% = one in two combs, 200% = two per comb.
  local buttonTop = h >= 24 and h - 3 or h - 2
  local y, last = 11, buttonTop - 2
  ui.text(buffer, 2, y, ui.fit("Loot per comb", w - 2), COLOURS.rate, COLOURS.bg)
  y = y + 1
  if #total.loot == 0 then
    ui.text(buffer, 2, y, ui.fit("None yet", w - 2), COLOURS.faint, COLOURS.bg)
  end
  for i, entry in ipairs(total.loot) do
    if y > last then break end
    if y == last and i < #total.loot then
      ui.text(buffer, 2, y, ui.fit(("+%d more"):format(#total.loot - i + 1), w - 2), COLOURS.faint, COLOURS.bg)
      break
    end
    local pct = total.centrifuged > 0 and formatPercent(entry.count / total.centrifuged * 100) or "-"
    local value = narrow and pct or ("%5s %6s"):format(formatCount(entry.count), pct)
    ui.text(buffer, 2, y, ui.fit(stats.labels[entry.item] or entry.item, w - #value - 3), COLOURS.text, COLOURS.bg)
    ui.text(buffer, w - #value, y, value, COLOURS.rate, COLOURS.bg)
    y = y + 1
  end

  -- RESET asks first: it turns into a red "Reset?" button, any other tap cancels.
  local reset = { "RESET", COLOURS.buttonText, COLOURS.buttonBg, function() confirmReset = true end }
  if confirmReset then reset = { "Reset?", colours.white, COLOURS.problem, resetStats } end
  buttonPair(buttonTop, reset, { "BACK", COLOURS.doneText, COLOURS.doneBg, function() view = "main" end })
end

local function toggle(key)
  types[key].centrifuge = not types[key].centrifuge
  refused[key] = nil
  log(("%s now goes %s"):format(types[key].label, types[key].centrifuge and "to the centrifuge" or "straight to the output"))
  save(true)
end

-- Off the monitor (it comes back if that comb arrives again). Its Centrifuge /
-- Direct choice is kept for that case.
local function remove(key)
  for i, k in ipairs(shown) do
    if k == key then table.remove(shown, i) break end
  end
  log("Removed " .. types[key].label .. " from the list")
  save(true)
end

local function drawMenu()
  local w, h = monW, monH
  local narrow = w < 26
  title("Config")
  local y = 3
  if #shown == 0 then
    ui.text(buffer, 2, y, ui.fit("No combs yet", w - 2), COLOURS.dim, COLOURS.bg)
  end
  for _, key in ipairs(shown) do
    local on = types[key].centrifuge
    local label, fg, bg = on and "Centrifuge" or "Direct", colours.black, on and COLOURS.centrifuge or COLOURS.direct
    local action = function() toggle(key) end
    -- Tapping x turns the switch into a red "Remove?" button; any other tap cancels.
    if confirmRemove == key then
      label, fg, bg, action = "Remove?", colours.white, COLOURS.problem, function() remove(key) end
    end
    local function ask() confirmRemove = key end
    if narrow then
      ui.text(buffer, 2, y, ui.fit(types[key].label, w - 5), COLOURS.text, COLOURS.bg)
      button(w - 2, y, w, y, "x", colours.white, COLOURS.problem, ask)
      button(2, y + 1, w - 1, y + 1, label, fg, bg, action)
      y = y + 3
    else
      ui.text(buffer, 2, y, ui.fit(types[key].label, w - 20), COLOURS.text, COLOURS.bg)
      button(w - 16, y, w - 5, y, label, fg, bg, action)
      button(w - 3, y, w - 1, y, "x", colours.white, COLOURS.problem, ask)
      y = y + 2
    end
  end
  local buttonTop = h >= 24 and h - 3 or h - 2
  if y < buttonTop - 1 and #shown > 0 then
    ui.center(buffer, buttonTop - 2, ui.fit("Tap x to remove", w), COLOURS.faint, COLOURS.bg)
  end
  local bw = narrow and w - 2 or math.min(w - 2, 14)
  local bx = math.floor((w - bw) / 2) + 1
  button(bx, buttonTop, bx + bw - 1, buttonTop + 2, "DONE", COLOURS.doneText, COLOURS.doneBg, function()
    view = "main"
  end)
end

local function draw()
  if not buffer then return end
  hits = {}
  buffer.setVisible(false)
  buffer.setBackgroundColour(COLOURS.bg)
  buffer.clear()
  if view == "menu" then drawMenu() elseif view == "stats" then drawStats() else drawMain() end
  buffer.setVisible(true)
end

local function onTouch(x, y)
  lastTouch = now()
  -- The "Remove?" and "Reset?" buttons only last until the next tap.
  confirmRemove, confirmReset = nil, false
  for _, hit in ipairs(hits) do
    if x >= hit.x1 and x <= hit.x2 and y >= hit.y1 and y <= hit.y2 then
      hit.action()
      break
    end
  end
  draw()
end

-------------------------------------------------------------------------------
-- Setup: which inventory is the input and which is the output
-------------------------------------------------------------------------------

local function describe(name)
  local ok, items = pcall(peripheral.call, name, "list")
  if not ok then return "?" end
  local total, first = 0, nil
  for slot, item in pairs(items) do
    total = total + item.count
    if not first or slot < first then first = slot end
  end
  if total == 0 then return "empty" end
  local okDetail, detail = pcall(peripheral.call, name, "getItemDetail", first)
  return ("%d items, like %s"):format(total, okDetail and detail and detail.displayName or items[first].name)
end

local function choose(question, candidates)
  print(question)
  for i, name in ipairs(candidates) do
    term.setTextColour(colours.white)
    print((" %d  %s"):format(i, name))
    term.setTextColour(colours.lightGrey)
    print("    " .. describe(name))
  end
  term.setTextColour(colours.white)
  while true do
    write("Number: ")
    local picked = candidates[tonumber(read())]
    if picked then return picked end
    printError("Type one of the numbers above.")
  end
end

local function setup()
  local candidates = {}
  for _, name in ipairs(peripheral.getNames()) do
    if peripheral.hasType(name, "inventory") and not isCentrifuge(name) then candidates[#candidates + 1] = name end
  end
  table.sort(candidates)
  if #candidates < 2 then
    error(("Connect an input and an output inventory (found %d). Then run: comb-sorter setup"):format(#candidates), 0)
  end
  term.clear()
  term.setCursorPos(1, 1)
  term.setTextColour(colours.yellow)
  print("Comb sorter setup")
  term.setTextColour(colours.white)
  print()
  local input = choose("Which one is the INPUT, where the combs arrive?", candidates)
  local rest = {}
  for _, name in ipairs(candidates) do
    if name ~= input then rest[#rest + 1] = name end
  end
  print()
  local output = #rest == 1 and rest[1] or choose("Which one is the OUTPUT?", rest)
  settings.set("comb-sorter.input", input)
  settings.set("comb-sorter.output", output)
  settings.save()
  CONFIG.input, CONFIG.output = input, output
end

-------------------------------------------------------------------------------
-- Main loops
-------------------------------------------------------------------------------

local function header()
  term.setBackgroundColour(colours.black)
  term.clear()
  term.setCursorPos(1, 1)
  term.setTextColour(colours.yellow)
  print("Comb sorter")
  term.setTextColour(colours.white)
  print("Input:      " .. CONFIG.input)
  print("Output:     " .. CONFIG.output)
  print("Centrifuge: " .. (findCentrifuge() or "none found"))
  print("Monitor:    " .. (mon and ("%s (%dx%d)"):format(monName, monW, monH) or "none found"))
  term.setTextColour(colours.lightGrey)
  print("Tap CONFIG on the monitor to choose what gets centrifuged.")
  print("Tap STATS (or a comb) for totals and loot per comb.")
  print("Run `comb-sorter setup` to pick the barrels again.")
  print("Hold Ctrl+T to stop.")
  print()
  term.setTextColour(colours.white)
end

local function worker()
  local lastError
  while true do
    local ok, err = pcall(cycle)
    if not ok then
      if err == "Terminated" then error(err, 0) end
      previous, lastInside = nil, nil -- recount from scratch next time
      status.problems = { "Error, see PC" }
      if err ~= lastError then
        term.setTextColour(colours.red)
        log(tostring(err))
      end
    end
    lastError = not ok and err or nil
    if view ~= "main" and now() - lastTouch > MENU_TIMEOUT then
      view, confirmRemove, confirmReset = "main", nil, false
    end
    draw()
    sleep(INTERVAL)
  end
end

local function uiLoop()
  while true do
    local event, a, b, c = os.pullEvent()
    if event == "monitor_touch" and a == monName then
      onTouch(b, c)
    elseif event == "monitor_resize" and a == monName then
      -- Changing the text scale fires this too, so only react to real size changes.
      local w, h = mon.getSize()
      if w ~= monW or h ~= monH then
        attachMonitor()
        draw()
      end
    elseif (event == "peripheral" and not mon) or (event == "peripheral_detach" and a == monName) then
      attachMonitor()
      draw()
    end
  end
end

local args = { ... }
if args[1] and args[1] ~= "setup" then
  print("Usage: comb-sorter          sort combs (asks for the barrels the first time)")
  print("       comb-sorter setup    pick the input and output barrels again")
  return
end
if args[1] == "setup" or CONFIG.input == "" or CONFIG.output == "" then setup() end

attachMonitor()
header()
local ok, err = pcall(parallel.waitForAny, worker, uiLoop)

save(true)
if mon then
  pcall(function()
    mon.setTextScale(1)
    mon.setBackgroundColour(colours.black)
    mon.setTextColour(colours.white)
    mon.clear()
    mon.setCursorPos(1, 1)
    mon.write("Stopped")
  end)
end
term.setTextColour(colours.white)
if not ok and err ~= "Terminated" then
  printError(err)
else
  print("Comb sorter stopped.")
end
