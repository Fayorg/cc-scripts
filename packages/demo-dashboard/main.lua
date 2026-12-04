-- Demo dashboard: lists the items in an ME system on a monitor.
-- Needs an Advanced Peripherals ME Bridge and a monitor next to the computer.
local ui = require("ui")

local monitor = peripheral.find("monitor") or error("No monitor attached", 0)
local bridge = peripheral.find("meBridge") or error("No ME Bridge attached", 0)
local refresh = settings.get("demo-dashboard.refresh")

monitor.setTextScale(settings.get("demo-dashboard.scale"))

local sortModes = { "amount", "name" }
local sortMode = 1

-- Advanced Peripherals 0.7 calls the stack size `amount`, newer versions call it `count`.
local function amountOf(item) return item.amount or item.count or 0 end

local function sortedItems()
  local items = bridge.listItems()
  if sortModes[sortMode] == "amount" then
    table.sort(items, function(a, b) return amountOf(a) > amountOf(b) end)
  else
    table.sort(items, function(a, b) return a.displayName < b.displayName end)
  end
  return items
end

local function draw()
  local width, height = monitor.getSize()
  local items = sortedItems()
  monitor.setBackgroundColour(colours.black)
  monitor.clear()

  -- Header
  ui.fill(monitor, 1, 1, width, 1, colours.blue)
  ui.text(monitor, 2, 1, "ME Storage", colours.white, colours.blue)
  local sortLabel = "sort: " .. sortModes[sortMode]
  ui.text(monitor, width - #sortLabel, 1, sortLabel, colours.lightBlue, colours.blue)

  -- Capacity bar
  local used, total = bridge.getUsedItemStorage(), bridge.getTotalItemStorage()
  local label = ("%s / %s bytes"):format(ui.short(used), ui.short(total))
  ui.text(monitor, 2, 3, label, colours.lightGrey, colours.black)
  local fraction = used / total
  ui.bar(monitor, 2, 4, width - 2, fraction, fraction > 0.8 and colours.red or colours.green, colours.grey)

  -- Item rows
  local top = 0
  for _, item in ipairs(items) do top = math.max(top, amountOf(item)) end
  for row = 1, math.min(#items, height - 6) do
    local item, y = items[row], row + 5
    local count = ui.short(amountOf(item))
    local nameWidth = math.floor(width * 0.45)
    ui.text(monitor, 2, y, ui.fit(item.displayName, nameWidth), colours.white, colours.black)
    ui.text(monitor, nameWidth + 3, y, count, colours.yellow, colours.black)
    local barX = nameWidth + 10
    if width - barX > 2 then
      ui.bar(monitor, barX, y, width - barX, top > 0 and amountOf(item) / top or 0, colours.cyan, colours.grey)
    end
  end
  return #items
end

term.clear()
term.setCursorPos(1, 1)
print("demo-dashboard")
print(("Monitor %s, ME Bridge %s"):format(peripheral.getName(monitor), peripheral.getName(bridge)))
print("Touch the monitor to change the sort order.")
print()

local timer = os.startTimer(0)
while true do
  local event, a = os.pullEvent()
  if event == "timer" and a == timer then
    local count = draw()
    print(("[%s] %d item types"):format(textutils.formatTime(os.time(), true), count))
    timer = os.startTimer(refresh)
  elseif event == "monitor_touch" then
    sortMode = sortMode % #sortModes + 1
    draw()
    print("Sort by " .. sortModes[sortMode])
  elseif event == "monitor_resize" then
    draw()
  end
end
