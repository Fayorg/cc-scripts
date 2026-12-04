--[[
  Emulator harness. Runs inside CraftOS-PC (started by ./emu with --script),
  never in-game.

  Arguments: <mode> <package> <scenario> [seconds]
    mode "run":  windowed and interactive; monitors open as extra windows.
    mode "snap": headless; runs for N seconds, then writes /out/screens.json.

  Mounts set up by ./emu:
    /repo  this repository (read-only, so edits on your Mac show up on rerun)
    /out   capture output (snap mode only)
]]

local mode, pkgName, scenarioName, secondsArg = ...
scenarioName = scenarioName or "default"

local expect = require("cc.expect").expect

local PACKAGES = "/repo/packages"
local OUT = "/out"
local DEFAULT_SECONDS = 3

-- Terminal sizes of the computer types you can pick with `computer = "..."`.
local COMPUTERS = {
  advanced = { width = 51, height = 19 },
  pocket = { width = 26, height = 20 },
  turtle = { width = 39, height = 13 },
}

-- What a real CC:Tweaked monitor exposes (setTextScale/getTextScale are added separately).
local MONITOR_METHODS = {
  "write", "blit", "clear", "clearLine", "scroll", "getSize",
  "getCursorPos", "setCursorPos", "getCursorBlink", "setCursorBlink",
  "getTextColor", "getTextColour", "setTextColor", "setTextColour",
  "getBackgroundColor", "getBackgroundColour", "setBackgroundColor", "setBackgroundColour",
  "isColor", "isColour",
  "getPaletteColor", "getPaletteColour", "setPaletteColor", "setPaletteColour",
}

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function readFile(path)
  local handle = fs.open(path, "r")
  if not handle then return nil end
  local contents = handle.readAll()
  handle.close()
  return contents
end

local function writeFile(path, contents)
  local handle = assert(fs.open(path, "w"))
  handle.write(contents)
  handle.close()
end

local function deepCopy(value, seen)
  if type(value) ~= "table" then return value end
  seen = seen or {}
  if seen[value] then return seen[value] end
  local copy = {}
  seen[value] = copy
  for k, v in pairs(value) do copy[deepCopy(k, seen)] = deepCopy(v, seen) end
  return copy
end

-- Real peripheral calls hand back fresh tables, so mocks do too.
local function copyResults(...)
  local results = table.pack(...)
  for i = 1, results.n do results[i] = deepCopy(results[i]) end
  return table.unpack(results, 1, results.n)
end

local function resetPalette(target)
  for i = 0, 15 do
    local colour = 2 ^ i
    target.setPaletteColour(colour, term.nativePaletteColour(colour))
  end
end

---------------------------------------------------------------------------
-- Packages and scenarios
---------------------------------------------------------------------------

local function loadManifest(name)
  local path = PACKAGES .. "/" .. name .. "/manifest.lua"
  local source = readFile(path)
  if not source then error("package '" .. name .. "' not found (no " .. path .. ")", 0) end
  local manifest = textutils.unserialize(source)
  if type(manifest) ~= "table" then error("could not parse " .. path .. " (it must be a single Lua table)", 0) end
  return manifest
end

local function loadScenario(name)
  local dir = PACKAGES .. "/" .. pkgName .. "/emu"
  local path = dir .. "/" .. name .. ".lua"
  if not fs.exists(path) then
    if name == "default" then return {} end
    error("scenario not found: " .. path, 0)
  end
  local env = setmetatable({}, { __index = _G })
  env.EMU = {
    mode = mode,
    package = pkgName,
    dir = dir,
    --- Load another scenario of this package, e.g. to extend "default".
    load = function(other) return loadfile(dir .. "/" .. other .. ".lua", nil, env)() end,
  }
  local fn, err = loadfile(path, nil, env)
  if not fn then error(err, 0) end
  local scenario = fn()
  if type(scenario) ~= "table" then error(path .. " must return a table", 0) end
  return scenario
end

---------------------------------------------------------------------------
-- Monitors: sized exactly like CC:Tweaked does it (ServerMonitor.rebuild)
---------------------------------------------------------------------------

local function monitorSize(blocksWide, blocksHigh, scale)
  local function dim(blocks, pixels)
    return math.max(1, math.floor((blocks - 0.3125) / (scale * pixels / 64) + 0.5))
  end
  return dim(blocksWide, 6), dim(blocksHigh, 9)
end

local function checkScale(scale)
  expect(1, scale, "number")
  local half = math.floor(scale * 2)
  if half < 1 or half > 10 then error("Expected number in range 0.5-5", 0) end
  return half / 2
end

local function checkBlocks(name, spec)
  local blocks = spec.blocks or { 1, 1 }
  local w, h = blocks[1], blocks[2]
  if type(w) ~= "number" or type(h) ~= "number" or w < 1 or h < 1 or w > 8 or h > 6 then
    error("monitor '" .. name .. "': blocks must be {width, height}, at most {8, 6}", 0)
  end
  return w, h
end

-- A terminal that discards everything; parent for the headless monitor buffers.
local nullTerm = {}
do
  local function noop() end
  for _, method in ipairs(MONITOR_METHODS) do nullTerm[method] = noop end
  nullTerm.isColor = function() return true end
  nullTerm.isColour = nullTerm.isColor
  nullTerm.getSize = function() return 1000, 1000 end
  nullTerm.getCursorPos = function() return 1, 1 end
  nullTerm.getPaletteColor = term.nativePaletteColour
  nullTerm.getPaletteColour = term.nativePaletteColour
end

-- Headless monitor: an in-memory window we can read back for the snapshot.
local function virtualMonitor(name, spec)
  local bw, bh = checkBlocks(name, spec)
  local scale = 1
  local win = window.create(nullTerm, 1, 1, 1, 1, false)
  local monitor = {}
  for _, method in ipairs(MONITOR_METHODS) do monitor[method] = win[method] end
  if spec.color == false then
    monitor.isColor = function() return false end
    monitor.isColour = monitor.isColor
  end

  local function resize()
    local w, h = monitorSize(bw, bh, scale)
    local ow, oh = win.getSize()
    if w ~= ow or h ~= oh then
      win.reposition(1, 1, w, h)
      return true
    end
  end

  function monitor.setTextScale(value)
    local new = checkScale(value)
    if new == scale then return end
    scale = new
    if resize() then os.queueEvent("monitor_resize", name) end
  end
  function monitor.getTextScale() return scale end

  return {
    types = { "monitor" },
    methods = monitor,
    window = win,
    blocks = { bw, bh },
    color = spec.color ~= false,
    scale = function() return scale end,
    reset = function()
      scale = 1
      resize()
      win.setBackgroundColour(colours.black)
      win.setTextColour(colours.white)
      win.clear()
      win.setCursorPos(1, 1)
      win.setCursorBlink(false)
      resetPalette(win)
    end,
  }
end

-- Windowed monitor: a real CraftOS-PC monitor, resized to CC:Tweaked's exact
-- character size (CraftOS-PC's own block sizing is slightly off).
local function guiMonitor(name, spec, nativeCall)
  local bw, bh = checkBlocks(name, spec)
  if not periphemu.create(name, "monitor") then error("could not create monitor '" .. name .. "'", 0) end
  local real = {}
  for _, method in ipairs(MONITOR_METHODS) do
    real[method] = function(...) return nativeCall(name, method, ...) end
  end
  local scale = 1
  local function apply()
    nativeCall(name, "setTextScale", scale)
    nativeCall(name, "setSize", monitorSize(bw, bh, scale))
  end

  local monitor = {}
  for method, fn in pairs(real) do monitor[method] = fn end
  function monitor.setTextScale(value)
    local new = checkScale(value)
    if new == scale then return end
    local ow, oh = monitorSize(bw, bh, scale)
    scale = new
    apply()
    local nw, nh = monitorSize(bw, bh, scale)
    if nw ~= ow or nh ~= oh then os.queueEvent("monitor_resize", name) end
  end
  function monitor.getTextScale() return scale end

  return {
    types = { "monitor" },
    methods = monitor,
    reset = function()
      scale = 1
      apply()
      real.setBackgroundColour(colours.black)
      real.setTextColour(colours.white)
      real.clear()
      real.setCursorPos(1, 1)
      real.setCursorBlink(false)
      resetPalette(real)
    end,
  }
end

-- Anything else: a table of functions (or constant values) from the scenario.
local function mockPeripheral(name, spec)
  if spec.type == nil then error("peripheral '" .. name .. "' needs a type", 0) end
  local types = type(spec.type) == "table" and spec.type or { spec.type }
  local methods = {}
  for method, impl in pairs(spec.methods or {}) do
    if type(impl) == "function" then
      methods[method] = function(...) return copyResults(impl(...)) end
    else
      methods[method] = function() return deepCopy(impl) end
    end
  end
  return { types = types, methods = methods }
end

---------------------------------------------------------------------------
-- Peripheral API: scenario peripherals take priority over CraftOS-PC's own
---------------------------------------------------------------------------

local function installPeripherals(scenario)
  local native = {}
  for _, fn in ipairs { "getNames", "isPresent", "getType", "hasType", "getMethods", "call" } do
    native[fn] = peripheral[fn]
  end

  local registry, monitors = {}, {}
  for name, spec in pairs(scenario.peripherals or {}) do
    if type(spec) ~= "table" then error("peripheral '" .. tostring(name) .. "' must be a table", 0) end
    local entry
    if spec.type == "monitor" then
      entry = mode == "run" and guiMonitor(name, spec, native.call) or virtualMonitor(name, spec)
      entry.name = name
      monitors[#monitors + 1] = entry
    else
      entry = mockPeripheral(name, spec)
    end
    registry[name] = entry
  end
  table.sort(monitors, function(a, b) return a.name < b.name end)

  function peripheral.getNames()
    local names, seen = {}, {}
    for _, name in ipairs(native.getNames()) do
      seen[name] = true
      names[#names + 1] = name
    end
    local extra = {}
    for name in pairs(registry) do
      if not seen[name] then extra[#extra + 1] = name end
    end
    table.sort(extra)
    for _, name in ipairs(extra) do names[#names + 1] = name end
    return names
  end

  function peripheral.isPresent(name)
    expect(1, name, "string")
    return registry[name] ~= nil or native.isPresent(name)
  end

  function peripheral.getType(p)
    if type(p) == "string" and registry[p] then return table.unpack(registry[p].types) end
    return native.getType(p)
  end

  function peripheral.hasType(p, wanted)
    if type(p) == "string" and registry[p] then
      for _, t in ipairs(registry[p].types) do
        if t == wanted then return true end
      end
      return false
    end
    return native.hasType(p, wanted)
  end

  function peripheral.getMethods(name)
    expect(1, name, "string")
    local entry = registry[name]
    if not entry then return native.getMethods(name) end
    local methods = {}
    for method in pairs(entry.methods) do methods[#methods + 1] = method end
    table.sort(methods)
    return methods
  end

  function peripheral.call(name, method, ...)
    expect(1, name, "string")
    expect(2, method, "string")
    local entry = registry[name]
    if not entry then return native.call(name, method, ...) end
    local fn = entry.methods[method]
    if not fn then error("No such method " .. method, 2) end
    return fn(...)
  end

  return monitors
end

---------------------------------------------------------------------------
-- Running the program
---------------------------------------------------------------------------

-- HTTP: scenario.http answers matching URLs, `websockets = false` hides them.
local STATUS_TEXT = {
  [400] = "Bad Request", [401] = "Unauthorized", [403] = "Forbidden", [404] = "Not Found",
  [429] = "Too Many Requests", [500] = "Internal Server Error", [503] = "Service Unavailable",
}

-- An object that behaves like the handle http.get returns.
local function fakeResponse(body, status, headers)
  local pos = 1
  local response = {}
  function response.readAll()
    local rest = body:sub(pos)
    pos = #body + 1
    return rest
  end
  function response.readLine(withTrailing)
    if pos > #body then return nil end
    local nl = body:find("\n", pos, true)
    local line = body:sub(pos, nl and (withTrailing and nl or nl - 1) or #body)
    pos = nl and nl + 1 or #body + 1
    return line
  end
  function response.read(count)
    if pos > #body then return nil end
    local chunk = body:sub(pos, pos + (count or 1) - 1)
    pos = pos + #chunk
    return chunk
  end
  function response.close() end
  function response.getResponseCode() return status end
  function response.getResponseHeaders() return headers or {} end
  return response
end

local function installHttp(scenario)
  if not http then return end
  if scenario.websockets == false then
    http.websocket, http.websocketAsync = nil, nil
  end
  local routes = scenario.http
  if not routes then return end

  local function answer(url, requestBody)
    for pattern, reply in pairs(routes) do
      if url:find(pattern) then
        local body, status, headers = reply, 200, nil
        if type(reply) == "function" then body, status, headers = reply(url, requestBody) end
        status = status or 200
        if type(body) == "table" then body = textutils.serializeJSON(body) end
        local response = fakeResponse(tostring(body or ""), status, headers)
        if status >= 400 then return nil, STATUS_TEXT[status] or ("HTTP " .. status), response end
        return response
      end
    end
    return nil, "Not mocked by the scenario: " .. url
  end

  http.get = function(url)
    if type(url) == "table" then url = url.url end
    return answer(url)
  end
  http.post = function(url, body)
    if type(url) == "table" then url, body = url.url, url.body end
    return answer(url, body)
  end
end

local function pickEntry(manifest, scenario)
  if scenario.run then return scenario.run end
  local names = {}
  for command in pairs(manifest.commands or {}) do names[#names + 1] = command end
  table.sort(names)
  if names[1] then return manifest.commands[names[1]] end
  return "main.lua"
end

-- Same loader the in-game /bin launchers use (packages/ccpkg/run.lua).
local runner = dofile(PACKAGES .. "/ccpkg/run.lua")

local function loadProgram(entry, args)
  return runner.load {
    root = PACKAGES, package = pkgName, entry = entry, args = args,
    shell = shell, multishell = multishell,
  }
end

-- Queue the scenario's scripted events at their times. Never returns.
local function eventFeeder(events, startClock)
  local queue = {}
  for _, event in ipairs(events or {}) do queue[#queue + 1] = event end
  table.sort(queue, function(a, b) return (a.at or 0) < (b.at or 0) end)
  for _, event in ipairs(queue) do
    local wait = (event.at or 0) - (os.clock() - startClock)
    if wait > 0 then
      local timer = os.startTimer(wait)
      repeat local _, id = os.pullEventRaw("timer") until id == timer
    end
    os.queueEvent(table.unpack(event))
  end
  while true do os.pullEventRaw("emu_never") end
end

local function runProgram(fn, result)
  return function()
    local ok, err = pcall(fn)
    if not ok then
      result.error = tostring(err)
      printError(err)
    end
    result.finished = true
  end
end

---------------------------------------------------------------------------
-- Capture (snap mode)
---------------------------------------------------------------------------

local function captureWindow(win, info)
  local width, height = win.getSize()
  info.width, info.height = width, height
  info.lines = {}
  for y = 1, height do
    local text, fg, bg = win.getLine(y)
    info.lines[y] = { text = text, fg = fg, bg = bg }
  end
  info.palette = {}
  for i = 0, 15 do
    local r, g, b = win.getPaletteColour(2 ^ i)
    info.palette[i + 1] = { r, g, b }
  end
  local cx, cy = win.getCursorPos()
  info.cursor = { x = cx, y = cy, blink = win.getCursorBlink(), fg = colours.toBlit(win.getTextColour()) }
  return info
end

---------------------------------------------------------------------------
-- Main
---------------------------------------------------------------------------

local function main()
  if mode ~= "run" and mode ~= "snap" then error("usage: harness.lua <run|snap> <package> [scenario] [seconds]", 0) end
  if not pkgName then error("no package given", 0) end

  local manifest = loadManifest(pkgName)
  local scenario = loadScenario(scenarioName)
  local entry = pickEntry(manifest, scenario)
  local args = scenario.args or {}

  -- Computer screen.
  local preset = scenario.computer or "advanced"
  local size = type(preset) == "table" and preset or COMPUTERS[preset]
  if not size then error("unknown computer '" .. tostring(preset) .. "' (advanced, pocket, turtle or {width=, height=})", 0) end
  local nativeTerm = term.native()
  local screen = window.create(nativeTerm, 1, 1, size.width, size.height, true)
  term.native = function() return screen end

  local monitors = installPeripherals(scenario)
  installHttp(scenario)

  for key, value in pairs(manifest.settings or {}) do settings.define(key, { default = value }) end
  for key, value in pairs(scenario.settings or {}) do settings.set(key, value) end

  local function freshStart()
    for _, monitor in ipairs(monitors) do monitor.reset() end
    term.redirect(screen)
    screen.setBackgroundColour(colours.black)
    screen.setTextColour(colours.white)
    screen.clear()
    screen.setCursorPos(1, 1)
    resetPalette(screen)
    if scenario.setup then scenario.setup() end
  end

  if mode == "snap" then
    local seconds = tonumber(secondsArg) or scenario.duration or DEFAULT_SECONDS
    freshStart()
    local result = {}
    local start = os.clock()
    local fn = loadProgram(entry, args)
    parallel.waitForAny(
      runProgram(fn, result),
      function()
        local timer = os.startTimer(seconds)
        repeat local _, id = os.pullEventRaw("timer") until id == timer
      end,
      function() eventFeeder(scenario.events, start) end
    )
    local elapsed = math.floor((os.clock() - start) * 10 + 0.5) / 10

    local screens = {
      captureWindow(screen, { name = "computer", kind = "computer", preset = type(preset) == "string" and preset or "custom", color = true }),
    }
    for _, monitor in ipairs(monitors) do
      screens[#screens + 1] = captureWindow(monitor.window, {
        name = monitor.name, kind = "monitor", blocks = monitor.blocks, scale = monitor.scale(), color = monitor.color,
      })
    end
    writeFile(OUT .. "/screens.json", textutils.serializeJSON({
      package = pkgName,
      scenario = scenarioName,
      mode = mode,
      elapsed = elapsed,
      finished = result.finished == true,
      error = result.error,
      screens = screens,
    }))
    return result.error and 1 or 0
  end

  -- Interactive mode: run, then offer a rerun that picks up your latest edits.
  while true do
    freshStart()
    local result = {}
    local ok, err = pcall(function()
      local fn = loadProgram(entry, args)
      parallel.waitForAny(runProgram(fn, result), function() eventFeeder(scenario.events, os.clock()) end)
    end)
    if not ok then printError(err) end

    term.redirect(screen)
    screen.setTextColour(colours.yellow)
    screen.setBackgroundColour(colours.black)
    local status = (not ok or result.error) and "stopped" or "exited"
    print(("[emu] %s %s. R = rerun with latest files, Q = shell"):format(pkgName, status))
    while true do
      local event, key = os.pullEventRaw()
      if event == "terminate" or (event == "key" and key == keys.q) then
        screen.setTextColour(colours.white)
        return 0
      elseif event == "key" and key == keys.r then
        break
      end
    end
    -- Swallow the "r" char event so the next run doesn't receive it.
    os.queueEvent("emu_drain")
    repeat local event = os.pullEventRaw() until event == "emu_drain"
  end
end

-- Config mistakes (errors raised with level 0) are shown without a traceback.
local function onError(err)
  if type(err) == "string" and not err:find("^[^:]+:%d+:") then return err end
  return debug.traceback(err)
end

local ok, result = xpcall(main, onError)
if mode == "snap" then
  if not ok then writeFile(OUT .. "/harness-error.txt", tostring(result) .. "\n") end
  os.shutdown(ok and result or 2)
elseif not ok then
  printError(result)
end
