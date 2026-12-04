--- Drawing helpers that work on any terminal-like object: term, a monitor, or a window.
-- Usage: local ui = require("ui")
local ui = {}

--- Fill a rectangle with a background colour.
function ui.fill(target, x, y, width, height, bg)
  target.setBackgroundColour(bg)
  local blank = (" "):rep(width)
  for row = y, y + height - 1 do
    target.setCursorPos(x, row)
    target.write(blank)
  end
end

--- Write text at a position, optionally changing colours first.
function ui.text(target, x, y, str, fg, bg)
  if fg then target.setTextColour(fg) end
  if bg then target.setBackgroundColour(bg) end
  target.setCursorPos(x, y)
  target.write(str)
end

--- Write text centred on a row.
function ui.center(target, y, str, fg, bg)
  local width = target.getSize()
  ui.text(target, math.floor((width - #str) / 2) + 1, y, str, fg, bg)
end

--- Draw a horizontal bar filled to `fraction` (0..1).
function ui.bar(target, x, y, width, fraction, fg, bg)
  fraction = math.max(0, math.min(1, fraction))
  local filled = math.floor(width * fraction + 0.5)
  ui.fill(target, x, y, filled, 1, fg)
  if filled < width then ui.fill(target, x + filled, y, width - filled, 1, bg) end
end

--- Shorten big numbers: 1234 -> "1.2k", 5600000 -> "5.6M".
function ui.short(n)
  if n >= 1e9 then return ("%.1fG"):format(n / 1e9) end
  if n >= 1e6 then return ("%.1fM"):format(n / 1e6) end
  if n >= 1e3 then return ("%.1fk"):format(n / 1e3) end
  return tostring(n)
end

--- Cut a string to at most `width` characters, adding "~" when shortened.
function ui.fit(str, width)
  if #str <= width then return str end
  return str:sub(1, width - 1) .. "~"
end

return ui
