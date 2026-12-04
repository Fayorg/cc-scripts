-- Emulator scenario: what this computer is connected to when emulated.
--   ./emu run demo-dashboard     opens a window you can click (monitor_touch)
--   ./emu snap demo-dashboard    headless; writes .emu/out/demo-dashboard/default/snapshot.png
-- ccpkg never installs the emu/ folder on in-game computers.

local items = {
  { name = "minecraft:cobblestone", displayName = "Cobblestone", amount = 182340 },
  { name = "minecraft:iron_ingot", displayName = "Iron Ingot", amount = 23810 },
  { name = "minecraft:redstone", displayName = "Redstone Dust", amount = 51200 },
  { name = "minecraft:diamond", displayName = "Diamond", amount = 412 },
  { name = "allthemodium:allthemodium_ingot", displayName = "Allthemodium Ingot", amount = 96 },
  { name = "mekanism:ingot_osmium", displayName = "Osmium Ingot", amount = 7420 },
  { name = "ae2:certus_quartz_crystal", displayName = "Certus Quartz Crystal", amount = 3302 },
  { name = "minecraft:oak_log", displayName = "Oak Log", amount = 12044 },
  { name = "minecraft:coal", displayName = "Coal", amount = 640 },
  { name = "minecraft:glass", displayName = "Glass", amount = 4410 },
}

return {
  computer = "advanced", -- advanced | pocket | turtle | { width = 51, height = 19 }
  duration = 2,          -- seconds to run before the snapshot is taken

  -- settings.set() these before the program starts (manifest defaults apply otherwise)
  settings = {},

  peripherals = {
    -- Monitors are emulated: blocks = how many monitor blocks wide and high (max 8x6).
    top = { type = "monitor", blocks = { 4, 3 } },

    -- Anything else is a mock: a table of methods (functions or plain values).
    back = {
      type = "meBridge",
      methods = {
        listItems = function() return items end,
        getUsedItemStorage = 734003,
        getTotalItemStorage = 1048576,
      },
    },
  },

  -- Events queued at a time (seconds after start), e.g. touches or redstone.
  events = {},
}
