-- Runs at startup (from /startup/ccpkg.lua): adds /bin to the path, sets up tab
-- completion, checks for updates, then starts this computer's role.

local BIN = "/bin"

if not (":" .. shell.path() .. ":"):find(":" .. BIN .. ":", 1, true) then
  shell.setPath(shell.path() .. ":" .. BIN)
end

-- Tab completion for ccpkg.
do
  local completion = require("cc.shell.completion")
  local subcommands = { "install ", "update", "remove ", "list", "status", "role ", "autoupdate ", "branch ", "help" }

  local function state()
    local handle = fs.open("/packages/.state", "r")
    if not handle then return {} end
    local data = textutils.unserialize(handle.readAll())
    handle.close()
    return type(data) == "table" and data or {}
  end

  local function argument(_, text, previous)
    local sub = previous[2]
    local choices = {}
    if sub == "install" then
      choices = state().available or {}
    elseif sub == "remove" then
      for name in pairs(state().packages or {}) do
        if name ~= "ccpkg" then choices[#choices + 1] = name end
      end
    elseif sub == "role" then
      choices = { "none" }
      for _, pkg in pairs(state().packages or {}) do
        for _, command in ipairs(pkg.commands or {}) do
          if command ~= "ccpkg" then choices[#choices + 1] = command end
        end
      end
    elseif sub == "autoupdate" then
      choices = { "on", "off" }
    end
    table.sort(choices)
    return require("cc.completion").choice(text, choices, sub == "install" or sub == "remove")
  end

  shell.setCompletionFunction("bin/ccpkg.lua", completion.build(
    { completion.choice, subcommands },
    { argument, many = true }
  ))
end

-- Check for updates. A failure (no internet, GitHub limit) never stops the boot.
if settings.get("ccpkg.autoupdate") ~= false and fs.exists(BIN .. "/ccpkg.lua") then
  shell.run(BIN .. "/ccpkg.lua", "update", "--quiet", "--boot")
end

-- Start the role, restarting it if it crashes.
local role = settings.get("ccpkg.role")
if not role or role == "" then return end

local function run(line)
  local words = {}
  for word in line:gmatch("%S+") do words[#words + 1] = word end
  local path = shell.resolveProgram(words[1])
  if not path then return false, "Role command not found: " .. words[1] end
  -- The same environment the shell gives programs, but we keep the error message.
  local env = setmetatable({ shell = shell, multishell = multishell }, { __index = _G })
  env.require, env.package = require("cc.require").make(env, fs.getDir(path))
  env.arg = { [0] = path, table.unpack(words, 2) }
  local fn, err = loadfile(path, nil, env)
  if not fn then return false, err end
  return pcall(fn, table.unpack(words, 2))
end

while true do
  local ok, err = run(role)
  if ok then return end
  if err == "Terminated" then
    print("Role stopped. Disable it with: ccpkg role none")
    return
  end
  printError(err)
  print("Restarting in 5 seconds. Press any key to cancel.")
  local timer = os.startTimer(5)
  while true do
    local event, id = os.pullEventRaw()
    if event == "timer" and id == timer then break end
    if event == "key" or event == "terminate" then
      print("Restart cancelled.")
      return
    end
  end
end
