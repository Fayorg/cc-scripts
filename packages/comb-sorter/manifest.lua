{
  description = "Productive Bees combs: rate per hour on a monitor, centrifuge or send straight to output",
  type = "app",
  depends = { "lib-ui" },
  commands = { ["comb-sorter"] = "main.lua" },
  -- Settings (comb-sorter.*) are defined in main.lua with descriptions; see `set`.
}
