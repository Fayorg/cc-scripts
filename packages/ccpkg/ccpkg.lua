--[[
  ccpkg: install and update packages from the GitHub repo.

  Packages are installed to /packages/<name>, their commands to /bin, and
  /startup/ccpkg.lua runs boot.lua on startup (auto-update, then the role).

  How updates stay cheap: one GitHub API call asks for the latest commit; only if
  it changed does a second call list the repo's files, and only packages whose
  folder changed are downloaded again. Files come from raw.githubusercontent.com
  at that exact commit, so there is no caching delay after a push.
]]

local ROOT = "/packages"
local BIN = "/bin"
local STATE_PATH = ROOT .. "/.state"
local TMP = ROOT .. "/.tmp"
local BOOT_PATH = "/startup/ccpkg.lua"
local PARALLEL_DOWNLOADS = 8

settings.define("ccpkg.repo", {
  description = "GitHub repo to install packages from (owner/name).",
  default = "Fayorg/cc-scripts", type = "string",
})
settings.define("ccpkg.branch", {
  description = "Branch to install and update from.",
  default = "main", type = "string",
})
settings.define("ccpkg.autoupdate", {
  description = "Check for package updates when the computer starts.",
  default = true, type = "boolean",
})
settings.define("ccpkg.role", {
  description = "Command run at startup (restarted if it crashes). Set with: ccpkg role <command>",
  type = "string",
})

local args = { ... }
local quiet = false

---------------------------------------------------------------------------
-- Output
---------------------------------------------------------------------------

local function coloured(colour, text)
  if term.isColour() then term.setTextColour(colour) end
  print(text)
  term.setTextColour(colours.white)
end

local function info(text) if not quiet then print(text) end end
local function good(text) coloured(colours.lime, text) end
local function warn(text) coloured(colours.orange, text) end

local function short(sha) return sha and sha:sub(1, 7) or "none" end

-- Fit text to the screen width (pocket computers are only 26 wide).
local function fit(text, width)
  width = width or term.getSize()
  if #text <= width then return text end
  return text:sub(1, width - 1) .. "~"
end

---------------------------------------------------------------------------
-- Files and state
---------------------------------------------------------------------------

local function readFile(path, binary)
  local handle = fs.open(path, binary and "rb" or "r")
  if not handle then return nil end
  local data = handle.readAll()
  handle.close()
  return data
end

local function writeFile(path, data, binary)
  local dir = fs.getDir(path)
  if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
  local handle, err = fs.open(path, binary and "wb" or "w")
  if not handle then error("could not write " .. path .. ": " .. tostring(err), 0) end
  handle.write(data)
  handle.close()
end

--[[ State: which packages are installed and from which commit.
  { commit = "<sha all packages were last synced to>",
    available = { names seen in the repo, for tab completion },
    packages = { [name] = { tree, commit, commands, depends, explicit, type, description } } }
]]
local function loadState()
  local data = readFile(STATE_PATH)
  local state = data and textutils.unserialize(data)
  if type(state) ~= "table" then state = {} end
  state.packages = state.packages or {}
  return state
end

local function saveState(state)
  writeFile(STATE_PATH, textutils.serialize(state))
end

---------------------------------------------------------------------------
-- GitHub
---------------------------------------------------------------------------

local function repo() return settings.get("ccpkg.repo") end
local function branch() return settings.get("ccpkg.branch") end

local function lowerKeys(t)
  local out = {}
  for k, v in pairs(t or {}) do out[tostring(k):lower()] = v end
  return out
end

-- GET a URL. Returns the body, or nil, error, status code, headers.
local function get(url, headers, binary)
  if not http then error("HTTP is disabled on this server (http.enabled in the CC: Tweaked config).", 0) end
  local response, err, failed = http.get { url = url, headers = headers, binary = binary }
  if not response then
    local code, responseHeaders
    if failed then
      code, responseHeaders = failed.getResponseCode(), failed.getResponseHeaders()
      failed.close()
    end
    return nil, err, code, lowerKeys(responseHeaders)
  end
  local body = response.readAll()
  response.close()
  return body
end

local function api(path, accept)
  local url = "https://api.github.com/repos/" .. repo() .. path
  local body, err, code, headers = get(url, {
    ["Accept"] = accept or "application/vnd.github+json",
    ["X-GitHub-Api-Version"] = "2022-11-28",
  })
  if body then return body end
  if (code == 403 or code == 429) and headers["x-ratelimit-remaining"] == "0" then
    local reset = tonumber(headers["x-ratelimit-reset"])
    local minutes = reset and math.max(1, math.ceil((reset - os.epoch("utc") / 1000) / 60))
    error(("GitHub's limit of 60 checks per hour (per server) is used up. Try again in %s min."):format(minutes or "a few"), 0)
  elseif code == 404 or code == 422 then
    error(("GitHub can't find %s (branch %s). Check: set ccpkg.repo / ccpkg.branch"):format(repo(), branch()), 0)
  end
  error("GitHub request failed: " .. tostring(err), 0)
end

local function rawUrl(commit, path)
  return ("https://raw.githubusercontent.com/%s/%s/%s"):format(repo(), commit, (path:gsub(" ", "%%20")))
end

local function latestCommit()
  -- GitHub lets shared caches keep this answer for 60s; a unique URL skips them,
  -- so a push is seen right away.
  local path = ("/commits/%s?t=%d"):format(branch(), os.epoch("utc"))
  local sha = api(path, "application/vnd.github.sha"):match("^%s*(%x+)")
  if not sha or #sha ~= 40 then error("Unexpected answer from GitHub when asking for the latest commit.", 0) end
  return sha
end

-- Run functions in parallel, a few at a time.
local function inBatches(jobs, size)
  for i = 1, #jobs, size do
    parallel.waitForAll(table.unpack(jobs, i, math.min(i + size - 1, #jobs)))
  end
end

--[[ Everything ccpkg needs to know about the repo at one commit:
  { commit, packages = { [name] = { name, tree, files = { relative paths } } }, manifests = { [name] = table } } ]]
local function loadRepo(commit)
  local listing = textutils.unserializeJSON(api("/git/trees/" .. commit .. "?recursive=1"))
  if type(listing) ~= "table" or type(listing.tree) ~= "table" then error("Could not read the repo's file list.", 0) end
  if listing.truncated then error("The repo is too large for GitHub to list in one request.", 0) end

  local packages = {}
  for _, entry in ipairs(listing.tree) do
    local name = entry.path:match("^packages/([^/]+)$")
    if name and entry.type == "tree" then packages[name] = { name = name, tree = entry.sha, files = {} } end
  end
  for _, entry in ipairs(listing.tree) do
    local name, file = entry.path:match("^packages/([^/]+)/(.+)$")
    -- emu/ holds emulator scenarios; they never go onto real computers.
    if name and entry.type == "blob" and packages[name] and not file:match("^emu/") then
      table.insert(packages[name].files, file)
    end
  end

  local manifests, errors, jobs = {}, {}, {}
  for name, pkg in pairs(packages) do
    jobs[#jobs + 1] = function()
      local body, err = get(rawUrl(commit, "packages/" .. name .. "/manifest.lua"))
      if not body then
        packages[name] = nil -- a folder without a manifest is not a package
        if err ~= "Not Found" then errors[#errors + 1] = name .. ": " .. tostring(err) end
        return
      end
      local manifest = textutils.unserialize(body)
      if type(manifest) ~= "table" then errors[#errors + 1] = name .. "/manifest.lua is not a valid Lua table" return end
      manifests[name] = manifest
    end
  end
  inBatches(jobs, PARALLEL_DOWNLOADS)
  if #errors > 0 then error("Could not read package manifests:\n  " .. table.concat(errors, "\n  "), 0) end
  return { commit = commit, packages = packages, manifests = manifests }
end

local function rememberAvailable(state, repoInfo)
  local names = {}
  for name in pairs(repoInfo.packages) do names[#names + 1] = name end
  table.sort(names)
  state.available = names
end

---------------------------------------------------------------------------
-- Installing
---------------------------------------------------------------------------

-- Package names in install order (dependencies first).
local function resolve(names, repoInfo)
  local order, visiting, done = {}, {}, {}
  local function visit(name, neededBy)
    if done[name] then return end
    if visiting[name] then error("Dependency loop involving " .. name, 0) end
    if not repoInfo.packages[name] then
      if neededBy then error(("%s needs '%s', which is not in the repo."):format(neededBy, name), 0) end
      error(("No package named '%s'. See: ccpkg list"):format(name), 0)
    end
    visiting[name] = true
    for _, dep in ipairs(repoInfo.manifests[name].depends or {}) do visit(dep, name) end
    visiting[name] = nil
    done[name] = true
    order[#order + 1] = name
  end
  for _, name in ipairs(names) do visit(name) end
  return order
end

local function commandOwner(state, command)
  for name, pkg in pairs(state.packages) do
    for _, cmd in ipairs(pkg.commands or {}) do
      if cmd == command then return name end
    end
  end
end

local function writeLauncher(command, package, entry)
  writeFile(BIN .. "/" .. command .. ".lua", table.concat({
    "-- Generated by ccpkg for package " .. package .. ". Do not edit: updates overwrite it.",
    'local runner = dofile("/packages/ccpkg/run.lua")',
    ("return runner.load { root = %q, package = %q, entry = %q, args = { ... }, shell = shell, multishell = multishell }()")
      :format(ROOT, package, entry),
    "",
  }, "\n"))
end

local function installBoot()
  if fs.exists("/startup") and not fs.isDir("/startup") then
    warn("Can't add the startup script: /startup is a file. Rename it to startup.lua and run ccpkg update --force.")
    return
  end
  writeFile(BOOT_PATH, table.concat({
    "-- Generated by ccpkg: adds /bin to the path, checks for updates, starts the role.",
    'if fs.exists("/packages/ccpkg/boot.lua") then shell.run("/packages/ccpkg/boot.lua") end',
    "",
  }, "\n"))
  -- Make `ccpkg` usable right away, without a reboot.
  if not (":" .. shell.path() .. ":"):find(":" .. BIN .. ":", 1, true) then shell.setPath(shell.path() .. ":" .. BIN) end
end

local function downloadPackage(repoInfo, name, dest)
  local errors, jobs = {}, {}
  for _, file in ipairs(repoInfo.packages[name].files) do
    jobs[#jobs + 1] = function()
      local body, err = get(rawUrl(repoInfo.commit, "packages/" .. name .. "/" .. file), nil, true)
      if body then
        writeFile(dest .. "/" .. file, body, true)
      else
        errors[#errors + 1] = file .. ": " .. tostring(err)
      end
    end
  end
  inBatches(jobs, PARALLEL_DOWNLOADS)
  return errors
end

local function installPackage(state, repoInfo, name, explicit)
  local manifest = repoInfo.manifests[name]
  local previous = state.packages[name]

  for command in pairs(manifest.commands or {}) do
    if not command:match("^[%w_%-]+$") then error(("%s: invalid command name '%s'"):format(name, command), 0) end
    local owner = commandOwner(state, command)
    if owner and owner ~= name then
      error(("%s and %s both provide the command '%s'."):format(name, owner, command), 0)
    end
  end

  -- Download everything first, then swap, so a failed download changes nothing.
  local staging = TMP .. "/" .. name
  fs.delete(staging)
  local errors = downloadPackage(repoInfo, name, staging)
  if #errors > 0 then
    fs.delete(staging)
    error("Download failed for " .. name .. ":\n  " .. table.concat(errors, "\n  "), 0)
  end
  fs.delete(ROOT .. "/" .. name)
  fs.move(staging, ROOT .. "/" .. name)

  local commands = {}
  for command, entry in pairs(manifest.commands or {}) do
    writeLauncher(command, name, entry)
    commands[#commands + 1] = command
  end
  table.sort(commands)
  for _, old in ipairs(previous and previous.commands or {}) do
    if not (manifest.commands or {})[old] then fs.delete(BIN .. "/" .. old .. ".lua") end
  end

  state.packages[name] = {
    tree = repoInfo.packages[name].tree,
    commit = repoInfo.commit,
    commands = commands,
    depends = manifest.depends or {},
    type = manifest.type or "app",
    description = manifest.description,
    explicit = explicit or (previous ~= nil and previous.explicit) or false,
  }
  saveState(state)
  if name == "ccpkg" then installBoot() end
end

-- Install `names` (and their dependencies) from repoInfo. Returns the packages changed.
local function installAll(state, repoInfo, names, explicitNames, force)
  local changed = {}
  for _, name in ipairs(resolve(names, repoInfo)) do
    local current = state.packages[name]
    if force or not current or current.tree ~= repoInfo.packages[name].tree then
      info((current and "Updating " or "Installing ") .. name .. "...")
      installPackage(state, repoInfo, name, explicitNames[name])
      changed[#changed + 1] = name
    elseif explicitNames[name] and not current.explicit then
      current.explicit = true
      saveState(state)
    end
  end
  fs.delete(TMP)
  return changed
end

---------------------------------------------------------------------------
-- Commands
---------------------------------------------------------------------------

local commands = {}

function commands.install(names, flags)
  if #names == 0 then error("Usage: ccpkg install <package> [package...]", 0) end
  local state = loadState()
  local commit = latestCommit()
  local repoInfo = loadRepo(commit)
  rememberAvailable(state, repoInfo)
  local explicit = {}
  for _, name in ipairs(names) do explicit[name] = true end
  local changed = installAll(state, repoInfo, names, explicit, flags.force)
  -- Only claim to be synced to this commit if nothing older is installed alongside.
  if state.commit == nil or state.commit == commit then state.commit = commit end
  saveState(state)
  if #changed == 0 then
    good("Already up to date.")
  else
    good(("Installed %s (%s)."):format(table.concat(changed, ", "), short(commit)))
  end
  for _, name in ipairs(names) do
    local cmds = state.packages[name].commands
    if #cmds > 0 and name ~= "ccpkg" then info("Run it with: " .. table.concat(cmds, ", ")) end
  end
end

function commands.update(_, flags)
  local state = loadState()
  local commit = latestCommit()
  if commit == state.commit and not flags.force then
    info("Up to date (" .. short(commit) .. ").")
    return
  end

  local repoInfo = loadRepo(commit)
  rememberAvailable(state, repoInfo)
  local names, explicit = {}, {}
  for name, pkg in pairs(state.packages) do
    if repoInfo.packages[name] then
      names[#names + 1] = name
      explicit[name] = pkg.explicit
    else
      warn(name .. " is no longer in the repo; keeping the installed copy.")
    end
  end
  table.sort(names)

  local changed = installAll(state, repoInfo, names, explicit, flags.force)
  state.commit = commit
  saveState(state)
  if #changed == 0 then
    info("Up to date (" .. short(commit) .. ").")
  else
    good(("Updated %s (%s)."):format(table.concat(changed, ", "), short(commit)))
    if settings.get("ccpkg.role") and not flags.boot then info("Reboot to restart the role with the new version.") end
  end
end

function commands.remove(names)
  if #names == 0 then error("Usage: ccpkg remove <package> [package...]", 0) end
  local state = loadState()
  local removing = {}
  for _, name in ipairs(names) do
    if name == "ccpkg" then
      error("ccpkg can't remove itself. To uninstall everything, delete /packages, /bin and " .. BOOT_PATH .. ".", 0)
    end
    if not state.packages[name] then error(name .. " is not installed.", 0) end
    removing[name] = true
  end
  for name, pkg in pairs(state.packages) do
    if not removing[name] then
      for _, dep in ipairs(pkg.depends or {}) do
        if removing[dep] then error(("%s is still needed by %s."):format(dep, name), 0) end
      end
    end
  end

  -- Also drop dependencies nothing needs any more.
  local needed = {}
  local function need(name)
    if needed[name] or not state.packages[name] then return end
    needed[name] = true
    for _, dep in ipairs(state.packages[name].depends or {}) do need(dep) end
  end
  for name, pkg in pairs(state.packages) do
    if pkg.explicit and not removing[name] then need(name) end
  end
  need("ccpkg")

  local removed = {}
  local role = settings.get("ccpkg.role")
  local roleCommand = role and role:match("^%S+")
  for name, pkg in pairs(state.packages) do
    if not needed[name] then
      for _, command in ipairs(pkg.commands or {}) do
        fs.delete(BIN .. "/" .. command .. ".lua")
        if command == roleCommand then
          settings.unset("ccpkg.role")
          settings.save()
          warn("Cleared the role (it used " .. command .. ").")
        end
      end
      fs.delete(ROOT .. "/" .. name)
      state.packages[name] = nil
      removed[#removed + 1] = name
    end
  end
  table.sort(removed)
  saveState(state)
  good("Removed " .. table.concat(removed, ", ") .. ".")
end

function commands.list()
  local state = loadState()
  local commit = latestCommit()
  local repoInfo = loadRepo(commit)
  rememberAvailable(state, repoInfo)
  saveState(state)
  print(("%s (%s, %s)"):format(repo(), branch(), short(commit)))
  local width = term.getSize()
  for _, name in ipairs(state.available) do
    local manifest = repoInfo.manifests[name]
    local mark = state.packages[name] and "*" or " "
    local kind = manifest.type == "lib" and "[lib] " or ""
    if state.packages[name] then
      if term.isColour() then term.setTextColour(colours.lime) end
    end
    print(fit(("%s %s"):format(mark, name), width))
    term.setTextColour(colours.white)
    if manifest.description then
      if term.isColour() then term.setTextColour(colours.lightGrey) end
      print(fit("    " .. kind .. manifest.description, width))
      term.setTextColour(colours.white)
    end
  end
  print("* = installed")
end

function commands.status()
  local state = loadState()
  print(("Repo:   %s (%s)"):format(repo(), branch()))
  print("Synced: " .. short(state.commit))
  print("Role:   " .. (settings.get("ccpkg.role") or "none"))
  print("Update on boot: " .. (settings.get("ccpkg.autoupdate") and "on" or "off"))
  print("Installed:")
  local names = {}
  for name in pairs(state.packages) do names[#names + 1] = name end
  table.sort(names)
  for _, name in ipairs(names) do
    local pkg = state.packages[name]
    local detail = #pkg.commands > 0 and "runs: " .. table.concat(pkg.commands, ", ") or (pkg.type == "lib" and "library" or "")
    if not pkg.explicit and name ~= "ccpkg" then detail = detail .. " (dependency)" end
    print(fit(("  %s  %s"):format(name, detail)))
  end
end

function commands.role(words)
  if #words == 0 then
    print("Role: " .. (settings.get("ccpkg.role") or "none"))
    print("Set it with: ccpkg role <command> [args]")
    return
  end
  if words[1] == "none" or words[1] == "off" then
    settings.unset("ccpkg.role")
    settings.save()
    good("Role cleared; nothing starts on boot.")
    return
  end
  if not shell.resolveProgram(words[1]) then error("No command named '" .. words[1] .. "'.", 0) end
  local role = table.concat(words, " ")
  settings.set("ccpkg.role", role)
  settings.save()
  good(("Role set: '%s' starts on boot and restarts if it crashes."):format(role))
  info("Reboot to start it now.")
end

local function setFlag(key, label, words)
  local value = words[1]
  if value ~= "on" and value ~= "off" then error("Usage: ccpkg " .. label .. " on|off", 0) end
  settings.set(key, value == "on")
  settings.save()
  good(label .. " " .. value .. ".")
end

function commands.autoupdate(words) setFlag("ccpkg.autoupdate", "autoupdate", words) end

function commands.branch(words)
  if not words[1] then print("Branch: " .. branch()) return end
  local previous = branch()
  settings.set("ccpkg.branch", words[1])
  local ok, err = pcall(latestCommit)
  if not ok then
    settings.set("ccpkg.branch", previous)
    error(err, 0)
  end
  settings.save()
  local state = loadState()
  state.commit = nil -- compare every package on the next update
  saveState(state)
  good("Now following branch " .. words[1] .. ". Run: ccpkg update")
end

local function help()
  print("ccpkg: packages from " .. repo())
  for _, line in ipairs {
    "ccpkg list               what's in the repo",
    "ccpkg install <pkg...>   install with dependencies",
    "ccpkg update [--force]   update everything",
    "ccpkg remove <pkg...>    uninstall",
    "ccpkg status             what's installed here",
    "ccpkg role <cmd>|none    run a command on boot",
    "ccpkg autoupdate on|off  update on boot",
    "ccpkg branch [name]      follow another branch",
  } do print(fit(line)) end
end

---------------------------------------------------------------------------
-- Main
---------------------------------------------------------------------------

local command = table.remove(args, 1)
local words, flags = {}, {}
for _, arg in ipairs(args) do
  local flag = arg:match("^%-%-(.+)$")
  if flag then flags[flag] = true else words[#words + 1] = arg end
end
quiet = flags.quiet or false

if not command or command == "help" or not commands[command] then
  if command and command ~= "help" then printError("Unknown command: " .. command) end
  help()
  return
end

local ok, err = pcall(commands[command], words, flags)
fs.delete(TMP)
if not ok then
  printError(err)
  error() -- non-zero result for shell.run, without printing twice
end
