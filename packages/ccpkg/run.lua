--[[
  Loads a package's program with the environment the shell would give it, plus
  `require` access to the libraries in its `depends`.

  Used by the /bin launchers in-game and by the emulator (tools/emu/harness.lua),
  so a program behaves the same in both places.
]]
local runner = {}

-- Loaded with dofile, so there is no `require` here; load CC's implementation directly.
local makePackage = dofile("/rom/modules/main/cc/require.lua").make

local function readManifest(root, name)
  local path = root .. "/" .. name .. "/manifest.lua"
  local handle = fs.open(path, "r")
  if not handle then error("package '" .. name .. "' is not installed (no " .. path .. ")", 0) end
  local manifest = textutils.unserialize(handle.readAll())
  handle.close()
  if type(manifest) ~= "table" then error("could not read " .. path .. " (it must be one Lua table)", 0) end
  return manifest
end
runner.readManifest = readManifest

--- Folders of every library `name` depends on, directly or not.
function runner.libraryDirs(root, name)
  local dirs, seen = {}, {}
  local function visit(dep)
    if seen[dep] then return end
    seen[dep] = true
    for _, child in ipairs(readManifest(root, dep).depends or {}) do visit(child) end
    if dep ~= name then dirs[#dirs + 1] = root .. "/" .. dep end
  end
  visit(name)
  return dirs
end

--[[- Load a package program. Returns a function that runs it with `args`.
  opts.root        folder holding the packages ("/packages" in-game)
  opts.package     package name
  opts.entry       file inside the package, e.g. "main.lua"
  opts.args        list of arguments
  opts.shell       the caller's shell (and opts.multishell)
]]
function runner.load(opts)
  local dir = opts.root .. "/" .. opts.package
  local path = dir .. "/" .. opts.entry
  if not fs.exists(path) then error("program not found: " .. path, 0) end

  -- Defaults for the package's settings, so settings.get works without `set`.
  local manifest = readManifest(opts.root, opts.package)
  for key, value in pairs(manifest.settings or {}) do settings.define(key, { default = value }) end

  -- shell.getRunningProgram() reports the real file, not the /bin launcher.
  local programShell = opts.shell and setmetatable({
    getRunningProgram = function() return fs.combine(path) end,
  }, { __index = opts.shell })
  local env = setmetatable({ shell = programShell, multishell = opts.multishell }, { __index = _G })
  env.require, env.package = makePackage(env, dir)
  local extra = {}
  for _, lib in ipairs(runner.libraryDirs(opts.root, opts.package)) do
    extra[#extra + 1] = lib .. "/?.lua;" .. lib .. "/?/init.lua"
  end
  if #extra > 0 then env.package.path = table.concat(extra, ";") .. ";" .. env.package.path end
  local args = opts.args or {}
  env.arg = { [0] = fs.combine(path), table.unpack(args) }

  local fn, err = loadfile(path, nil, env)
  if not fn then error(err, 0) end
  return function() return fn(table.unpack(args)) end
end

return runner
