{
  description = "Demo: ME storage dashboard on a monitor. Touch the monitor to change the sort order.",
  type = "app",
  depends = { "lib-ui" },
  commands = { ["demo-dashboard"] = "main.lua" },
  -- Per-computer settings with their defaults. Change in-game with: set demo-dashboard.scale 1
  settings = {
    ["demo-dashboard.refresh"] = 5,
    ["demo-dashboard.scale"] = 0.5,
  },
}
