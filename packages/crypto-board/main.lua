--[[
  Crypto price board for CC: Tweaked
  ----------------------------------
  Shows live prices of BTC, ETH and other major coins on a monitor
  (by default the one on top of the computer), with each coin's 24h change
  and a 7-day price chart.

  Tap a coin to open it full screen: a big live price that updates with
  every trade (Coinbase websocket), a live / 24h / 7d chart, the latest
  trades and more stats. Tap "< Back" to go back to the list.
  Tap anywhere else on the list to refresh it.

  Prices come from CoinGecko's free API (no key needed). If CoinGecko is
  down or rate limited, it falls back to Coinbase.

  Needs:  CC: Tweaked with the HTTP API on (http.enabled = true), and
          websockets on for the live view (http.websocket_enabled = true,
          if your config has that line). Both are on by default.
          An Advanced Monitor (gold): only those show colour and can be tapped.
          A normal monitor shows the list in black & white.
          A monitor of 3x2 blocks or bigger is recommended.

  Hold Ctrl+T to stop.

  Install:        ccpkg install crypto-board
  Start on boot:  ccpkg role crypto-board
  Settings (per computer, kept across updates), e.g.:
                  set crypto-board.monitorSide right
                  set crypto-board.currency eur
  Run "set" to list them all, "set crypto-board.currency" to see one's description.
]]

-- Per-computer settings; their defaults and descriptions show up in the `set` program.
local function option(name, default, description)
  local key = "crypto-board." .. name
  settings.define(key, { default = default, description = description, type = type(default) })
  return settings.get(key)
end

local CONFIG = {
  monitorSide    = option("monitorSide", "top",
    "Side or name of the monitor. If there is none there, the first monitor found is used."),
  currency       = option("currency", "usd", "Currency for prices: usd, eur, gbp, ... (CoinGecko's vs_currency)."),
  currencySymbol = option("currencySymbol", "$", 'Shown before prices: "$", "EUR ", or "" for none.'),
  refreshSeconds = option("refreshSeconds", 60, "Seconds between list updates. Keep it at 30 or more (rate limits)."),
  textScale      = option("textScale", 0, "Monitor text scale from 0.5 to 5, or 0 to pick automatically."),
  title          = option("title", "CRYPTO PRICES", "Title shown at the top of the list."),
  detailTimeout  = option("detailTimeout", 300,
    "Seconds without a tap before a coin's page goes back to the list (0 = never)."),

  -- The coins to show, top to bottom. "id" is the coin's "API ID" on coingecko.com.
  -- The live view uses the Coinbase market SYMBOL-CURRENCY (e.g. BTC-USD); if Coinbase
  -- calls it something else, add  coinbase = "XYZ-USD"  to that coin.
  coins = {
    { id = "bitcoin",     sym = "BTC",  name = "Bitcoin"  },
    { id = "ethereum",    sym = "ETH",  name = "Ethereum" },
    { id = "binancecoin", sym = "BNB",  name = "BNB"      },
    { id = "solana",      sym = "SOL",  name = "Solana"   },
    { id = "ripple",      sym = "XRP",  name = "XRP"      },
    { id = "dogecoin",    sym = "DOGE", name = "Dogecoin" },
    { id = "cardano",     sym = "ADA",  name = "Cardano"  },
    { id = "litecoin",    sym = "LTC",  name = "Litecoin" },
  },
}
-- 0 means "automatic" / "never" for these two.
if CONFIG.textScale == 0 then CONFIG.textScale = nil end
if CONFIG.detailTimeout == 0 then CONFIG.detailTimeout = nil end

local RETRY_SECONDS = 30          -- wait before retrying after a failed update
local LIVE_URL = "wss://ws-feed.exchange.coinbase.com"
local LIVE_WINDOW = 300           -- seconds of history in the LIVE chart
local POLL_SECONDS = 3            -- how often to ask for the price when websockets don't work
local MAX_TRADES = 40             -- trades kept for the "recent trades" list
local STRIPE = colors.brown       -- palette slot repainted as the dark row-stripe colour
local STRIPE_RGB = 0x222222

local COLOR_THEME = {
  bg = colors.black, stripe = STRIPE,
  titleBg = colors.orange, titleText = colors.black,
  text = colors.white, sym = colors.white, dim = colors.lightGray, faint = colors.gray,
  up = colors.lime, down = colors.red, flat = colors.lightGray,
  warn = colors.orange, err = colors.red, busy = colors.yellow,
  buttonBg = colors.black, buttonText = colors.white,
  tabBg = colors.orange, tabText = colors.black,
  badgeLive = colors.lime, badgeWait = colors.yellow, badgeOff = colors.red, badgeText = colors.black,
}

local MONO_THEME = {
  bg = colors.black, stripe = colors.black,
  titleBg = colors.white, titleText = colors.black,
  text = colors.white, sym = colors.white, dim = colors.white, faint = colors.white,
  up = colors.white, down = colors.white, flat = colors.white,
  warn = colors.white, err = colors.white, busy = colors.white,
  buttonBg = colors.black, buttonText = colors.white,
  tabBg = colors.white, tabText = colors.black,
  badgeLive = colors.white, badgeWait = colors.white, badgeOff = colors.white, badgeText = colors.black,
}

-- colour value -> blit character ("0".."f")
local BLIT = {}
do
  local value = 1
  for i = 1, 16 do
    BLIT[value] = ("0123456789abcdef"):sub(i, i)
    value = value * 2
  end
end

local mon, monName, theme, layout, scale
local prices = {}                  -- coin id -> CoinGecko/Coinbase data
local status = {}                  -- last update, errors, ...
local view, detail = "list", nil   -- detail = the coin page being shown
local live = nil                   -- live feed for the coin page
local nextRefresh, lastRefresh = 0, 0
local lastDraw = 0
local liveSessions = 0

local function now()
  return os.epoch("utc") / 1000
end

-------------------------------------------------------------------------------
-- Number formatting
-------------------------------------------------------------------------------

local function withCommas(digits)
  local s = digits:reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (s:gsub("^,", ""))
end

-- A price without the currency symbol: 59,076.00 / 0.1452 / 0.00001234
local function formatNumber(p)
  if type(p) ~= "number" then return "--" end
  local decimals = 2
  if p >= 100000 then
    decimals = 0
  elseif p > 0 and p < 1 then
    decimals = math.min(8, math.max(4, 3 - math.floor(math.log(p) / math.log(10))))
  end
  local s = string.format("%." .. math.floor(decimals) .. "f", p)
  local int, rest = s:match("^(%d+)(.*)$")
  if not int then return s end
  return withCommas(int) .. rest
end

local function formatPrice(p)
  if type(p) ~= "number" then return "--" end
  return CONFIG.currencySymbol .. formatNumber(p)
end

local function formatChange(c, decimals)
  if type(c) ~= "number" then return "--" end
  local s = string.format("%." .. (decimals or 2) .. "f%%", c)
  if c >= 0 and s:sub(1, 1) ~= "-" then s = "+" .. s end
  return s
end

-- Big numbers with 3 significant digits: 1.19T, 202B, 73.8M
local function formatBig(v, prefix)
  if type(v) ~= "number" then return nil end
  prefix = prefix or ""
  for _, unit in ipairs({ { 1e12, "T" }, { 1e9, "B" }, { 1e6, "M" }, { 1e3, "K" } }) do
    if v >= unit[1] then
      local x = v / unit[1]
      local fmt = x >= 100 and "%.0f" or (x >= 10 and "%.1f" or "%.2f")
      return prefix .. string.format(fmt, x) .. unit[2]
    end
  end
  return prefix .. formatNumber(v)
end

-- Trade sizes: 0.000022 / 1.5 / 12.75
local function formatSize(v)
  if type(v) ~= "number" then return "--" end
  if v >= 10000 then return formatBig(v) end
  local decimals = v >= 100 and 2 or (v >= 1 and 4 or 6)
  local s = string.format("%." .. decimals .. "f", v):gsub("0+$", ""):gsub("%.$", "")
  return s
end

local function formatDuration(seconds)
  seconds = math.max(0, math.floor(seconds + 0.5))
  if seconds < 60 then return seconds .. "s" end
  if seconds < 3600 then return math.floor(seconds / 60) .. "m" end
  return math.floor(seconds / 3600) .. "h"
end

-------------------------------------------------------------------------------
-- Fetching prices for the list
-------------------------------------------------------------------------------

local function getJSON(url)
  local res, err, errRes = http.get(url, { ["Accept"] = "application/json" })
  if not res then
    if errRes then
      local code = errRes.getResponseCode()
      errRes.close()
      if code == 429 then return nil, "rate limited (HTTP 429)" end
      return nil, "HTTP " .. tostring(code)
    end
    return nil, err or "request failed"
  end
  local body = res.readAll()
  res.close()
  local ok, data = pcall(textutils.unserializeJSON, body)
  if not ok or type(data) ~= "table" then return nil, "bad reply" end
  return data
end

local function numbersOnly(list)
  if type(list) ~= "table" then return nil end
  local out = {}
  for _, v in ipairs(list) do
    if type(v) == "number" then out[#out + 1] = v end
  end
  if #out < 2 then return nil end
  return out
end

-- One request gets price, changes, stats and a 7-day chart for every coin.
local function fetchCoinGecko()
  local ids = {}
  for i, coin in ipairs(CONFIG.coins) do ids[i] = coin.id end
  local url = "https://api.coingecko.com/api/v3/coins/markets?vs_currency=" .. CONFIG.currency
    .. "&ids=" .. table.concat(ids, "%2C")
    .. "&sparkline=true&price_change_percentage=24h%2C7d"
  local data, err = getJSON(url)
  if not data then return nil, err end
  local out, count = {}, 0
  for _, m in ipairs(data) do
    if type(m) == "table" and m.id and tonumber(m.current_price) then
      out[m.id] = {
        price = tonumber(m.current_price),
        change = tonumber(m.price_change_percentage_24h),
        change7d = tonumber(m.price_change_percentage_7d_in_currency),
        high = tonumber(m.high_24h),
        low = tonumber(m.low_24h),
        volume = tonumber(m.total_volume),
        mcap = tonumber(m.market_cap),
        rank = tonumber(m.market_cap_rank),
        ath = tonumber(m.ath),
        athChange = tonumber(m.ath_change_percentage),
        supply = tonumber(m.circulating_supply),
        spark = numbersOnly(type(m.sparkline_in_7d) == "table" and m.sparkline_in_7d.price),
      }
      count = count + 1
    end
  end
  if count == 0 then return nil, "no prices in reply" end
  return out
end

local function coinbasePair(coin)
  return coin.coinbase or (coin.sym .. "-" .. CONFIG.currency:upper())
end

-- Fallback: one request per coin, price and 24h stats only.
local function fetchCoinbase()
  local out, count, lastErr = {}, 0, nil
  for _, coin in ipairs(CONFIG.coins) do
    local d, err = getJSON("https://api.exchange.coinbase.com/products/" .. coinbasePair(coin) .. "/stats")
    local last, open = d and tonumber(d.last), d and tonumber(d.open)
    if last then
      out[coin.id] = {
        price = last,
        change = (open and open > 0) and (last - open) / open * 100 or nil,
        high = tonumber(d.high),
        low = tonumber(d.low),
      }
      count = count + 1
    else
      lastErr = err or "no price"
    end
  end
  if count == 0 then return nil, lastErr end
  return out
end

local function refresh()
  local data, err = fetchCoinGecko()
  local source, warn = "CoinGecko", nil
  if not data then
    local geckoErr = err
    data, err = fetchCoinbase()
    if not data then
      status.error = "CoinGecko: " .. tostring(geckoErr) .. ", Coinbase: " .. tostring(err)
      status.warn = nil
      return false
    end
    source, warn = "Coinbase", "CoinGecko failed (" .. tostring(geckoErr) .. "), using Coinbase"
  end

  for _, coin in ipairs(CONFIG.coins) do
    local new, old = data[coin.id], prices[coin.id]
    if new then
      -- The fallback has no chart or market cap: keep what we had.
      if old then
        for k, v in pairs(old) do
          if new[k] == nil then new[k] = v end
        end
      end
      prices[coin.id] = new
    end
  end
  status.error, status.warn = nil, warn
  status.source, status.updated = source, os.date("%H:%M:%S")
  return true
end

-------------------------------------------------------------------------------
-- Live feed for a coin's page (Coinbase websocket, or polling as a fallback)
-------------------------------------------------------------------------------

-- Read one field from a Coinbase message without a full JSON parse
-- (BTC can send 40+ messages a second).
local function field(msg, name)
  return msg:match('"' .. name .. '":"?([^",}]*)')
end

local function addTick(l, p, t)
  local ticks = l.ticks
  local last = ticks[#ticks]
  if last and t - last.t < 0.5 then
    last.p = p  -- one point per half second is plenty for the chart
  else
    ticks[#ticks + 1] = { t = t, p = p }
  end
  -- Keep LIVE_WINDOW seconds, plus one older point where the line starts.
  while #ticks > 2 and ticks[2].t < t - LIVE_WINDOW do table.remove(ticks, 1) end
end

local function applyTrade(l, p, size)
  local t = now()
  local dir = 0
  if l.price and p > l.price then dir = 1 elseif l.price and p < l.price then dir = -1 end
  if dir ~= 0 then l.dir = dir end
  l.price, l.lastTrade = p, t
  addTick(l, p, t)
  if size then
    table.insert(l.trades, 1, { t = t, p = p, size = size, dir = dir })
    if #l.trades > MAX_TRADES then l.trades[#l.trades] = nil end
    l.tradeCount = l.tradeCount + 1
  end
  l.dirty = true
end

local function onLiveMessage(l, msg)
  local kind = field(msg, "type")
  if kind == "ticker" and field(msg, "product_id") == l.pair then
    local p = tonumber(field(msg, "price"))
    if not p then return end
    l.open = tonumber(field(msg, "open_24h")) or l.open
    l.high = tonumber(field(msg, "high_24h")) or l.high
    l.low = tonumber(field(msg, "low_24h")) or l.low
    l.volume = tonumber(field(msg, "volume_24h")) or l.volume
    l.bid = tonumber(field(msg, "best_bid")) or l.bid
    l.ask = tonumber(field(msg, "best_ask")) or l.ask
    applyTrade(l, p, tonumber(field(msg, "last_size")))
  elseif kind == "error" then
    -- e.g. Coinbase doesn't list this coin in this currency
    l.state, l.why = "offline", field(msg, "reason") or field(msg, "message") or "feed error"
    if l.ws then pcall(l.ws.close) end
    l.ws = nil
    l.dirty = true
    if detail and detail.tab == "live" then detail.tab = "24h" end  -- nothing to show live
  end
end

local function startPolling(l, why)
  l.state, l.why, l.ws = "polling", why, nil
  l.dirty = true
  os.queueEvent("crypto_wake")  -- the price loop does the polling
end

local function connectLive(l)
  if not http.websocketAsync then
    startPolling(l, "websockets not available")
    return
  end
  -- A new address each time, so events from an old connection can't be mistaken for this one.
  liveSessions = liveSessions + 1
  l.url = LIVE_URL .. "/?session=" .. liveSessions
  l.state = "connecting"
  local ok, res, err = pcall(http.websocketAsync, l.url)
  if not ok or res == false then
    startPolling(l, tostring(ok and err or res))
  end
end

local function liveFailed(l, why)
  l.ws, l.why = nil, why
  l.failures = l.failures + 1
  if l.failures >= 3 then
    startPolling(l, why)
  else
    l.state = "connecting"
    l.retryTimer = os.startTimer(5)
  end
  l.dirty = true
end

local function onWebsocketEvent(event, url, a)
  local l = live
  if event == "websocket_success" then
    if l and url == l.url and not l.ws and l.state == "connecting" then
      l.ws, l.state, l.failures = a, "live", 0
      a.send('{"type":"subscribe","product_ids":["' .. l.pair .. '"],"channels":["ticker"]}')
      l.dirty = true
    else
      pcall(a.close)  -- a connection we no longer need
    end
  elseif l and url == l.url then
    if event == "websocket_message" then
      onLiveMessage(l, a)
    elseif event == "websocket_failure" then
      liveFailed(l, a or "can't connect")
    elseif event == "websocket_closed" and l.state ~= "offline" then
      liveFailed(l, a or "connection closed")
    end
  end
end

-- Used when websockets don't work: ask Coinbase for the price every few seconds.
local function pollLive(l)
  l.lastPoll = now()
  local base = "https://api.exchange.coinbase.com/products/" .. l.pair
  local t, err = getJSON(base .. "/ticker")
  if live ~= l then return end  -- the page was closed meanwhile
  if t and tonumber(t.price) then
    l.bid, l.ask = tonumber(t.bid) or l.bid, tonumber(t.ask) or l.ask
    local isNew = t.trade_id ~= l.lastTradeId
    l.lastTradeId = t.trade_id
    applyTrade(l, tonumber(t.price), isNew and tonumber(t.size) or nil)
    l.pollError = nil
  else
    l.pollError = err
  end
  if (l.statsAt or 0) < now() - 30 then
    local s = getJSON(base .. "/stats")
    if live ~= l then return end
    if s then
      l.open, l.high, l.low = tonumber(s.open) or l.open, tonumber(s.high) or l.high, tonumber(s.low) or l.low
      l.volume = tonumber(s.volume) or l.volume
      l.statsAt = now()
    end
  end
  l.dirty = true
end

local function closeLive()
  if live and live.ws then pcall(live.ws.close) end
  live = nil
end

local function openLive(coin)
  closeLive()
  live = {
    coin = coin, pair = coinbasePair(coin), state = "connecting", failures = 0,
    ticks = {}, trades = {}, tradeCount = 0, opened = now(), dir = 0,
  }
  connectLive(live)
end

-------------------------------------------------------------------------------
-- Monitor setup and list layout
-------------------------------------------------------------------------------

-- Columns, left to right: symbol, name (wide screens), price, 24h change, 7-day chart.
local function computeColumns(w, band)
  local C = {}
  local x = 2
  C.sym = x
  x = x + 5
  C.showName = band == 1 and w - x >= 40
  if C.showName then
    C.name = x
    x = x + 10
  end
  C.priceEnd = x + 10
  x = x + 12
  C.showChange = w - x >= 9
  if C.showChange then
    C.chg = x
    x = x + 9
  end
  x = x + 2
  C.spark, C.sparkW = x, w - x  -- leaves one empty column on the right
  C.showSpark = C.showChange and C.sparkW >= 6
  return C
end

local function computeLayout()
  local w, h = mon.getSize()
  local n = #CONFIG.coins
  local L = { w = w, h = h }
  L.header = h >= n + 3                  -- room for the column titles?
  L.top = L.header and 3 or 2            -- first coin row
  L.band = math.max(1, math.min(3, math.floor((h - L.top) / n)))  -- rows per coin
  L.cols = computeColumns(w, L.band)
  layout = L
end

-- Largest text that still fits every coin (preferably with the chart).
local function pickScale()
  if CONFIG.textScale then
    mon.setTextScale(CONFIG.textScale)
    return CONFIG.textScale
  end
  local n = #CONFIG.coins
  local needs = { { 36, n + 3 }, { 28, n + 2 } }  -- { min width, min height }
  for _, need in ipairs(needs) do
    for s = 5, 0.5, -0.5 do
      mon.setTextScale(s)
      local w, h = mon.getSize()
      if w >= need[1] and h >= need[2] then return s end
    end
  end
  mon.setTextScale(0.5)
  return 0.5
end

local function attachMonitor()
  mon, monName = nil, nil
  if CONFIG.monitorSide then
    local m = peripheral.wrap(CONFIG.monitorSide)
    if m and m.setTextScale then mon, monName = m, CONFIG.monitorSide end
  end
  if not mon then
    mon = peripheral.find("monitor")
    if mon then
      local ok, name = pcall(peripheral.getName, mon)
      monName = ok and name or "monitor"
    end
  end
  if not mon then return false end

  local color = mon.isColor and mon.isColor()
  theme = color and COLOR_THEME or MONO_THEME
  if color and mon.setPaletteColour then mon.setPaletteColour(STRIPE, STRIPE_RGB) end
  scale = pickScale()
  computeLayout()
  return true
end

-------------------------------------------------------------------------------
-- Drawing helpers
-------------------------------------------------------------------------------

local function put(x, y, text, fg, bg)
  mon.setCursorPos(x, y)
  mon.setTextColor(fg)
  mon.setBackgroundColor(bg)
  mon.write(text)
end

local function putRight(xEnd, y, text, fg, bg)
  put(xEnd - #text + 1, y, text, fg, bg)
end

local function fillRow(y, bg)
  mon.setCursorPos(1, y)
  mon.setBackgroundColor(bg)
  mon.clearLine()
end

local function trendStyle(c)
  if type(c) ~= "number" or math.abs(c) < 0.005 then return theme.flat, "-" end
  if c > 0 then return theme.up, "\30" end  -- up triangle
  return theme.down, "\31"                  -- down triangle
end

-- Pick the longest text that fits in `room` characters.
local function fitText(options, room)
  for _, text in ipairs(options) do
    if #text <= room then return text end
  end
  return ""
end

-- Draw a w x h cell area where lit(px, py) says which of its 2w x 3h pixels are on.
-- CC's characters 128-159 are 2x3 pixel blocks. They can't light the bottom-right
-- pixel, so cells that need it use the inverse character with the colours swapped.
local PIXEL_BITS = { 1, 2, 4, 8, 16 }  -- top-left, top-right, mid-left, mid-right, bottom-left

local function blitPixels(x, y, w, h, lit, fg, bg)
  local fgc, bgc = BLIT[fg], BLIT[bg]
  for row = 1, h do
    local text, fgs, bgs = {}, {}, {}
    local py = row * 3 - 2
    for cx = 1, w do
      local px = cx * 2 - 1
      local p = {
        lit(px, py) == true, lit(px + 1, py) == true,
        lit(px, py + 1) == true, lit(px + 1, py + 1) == true,
        lit(px, py + 2) == true, lit(px + 1, py + 2) == true,
      }
      local inverted = p[6]
      local code = 128
      for i = 1, 5 do
        if p[i] ~= inverted then code = code + PIXEL_BITS[i] end
      end
      text[cx] = string.char(code)
      if inverted then
        fgs[cx], bgs[cx] = bgc, fgc
      else
        fgs[cx], bgs[cx] = fgc, bgc
      end
    end
    mon.setCursorPos(x, y + row - 1)
    mon.blit(table.concat(text), table.concat(fgs), table.concat(bgs))
  end
end

-- Average (or interpolate) a series down to `count` points.
local function resample(values, count)
  local n, out = #values, {}
  if n >= count then
    for i = 1, count do
      local a = math.floor((i - 1) * n / count) + 1
      local b = math.max(a, math.floor(i * n / count))
      local sum = 0
      for j = a, b do sum = sum + values[j] end
      out[i] = sum / (b - a + 1)
    end
  else
    for i = 1, count do
      local pos = 1 + (i - 1) * (n - 1) / math.max(1, count - 1)
      local lo = math.floor(pos)
      local hi = math.min(lo + 1, n)
      out[i] = values[lo] + (values[hi] - values[lo]) * (pos - lo)
    end
  end
  return out
end

-- Filled area chart. lo/hi fix the vertical range (default: the data's own range).
local function drawChart(x, y, w, h, values, fg, bg, topGap, lo, hi)
  if w < 1 or h < 1 or #values < 2 then return end
  local pw, ph = w * 2, h * 3
  if topGap and ph > 2 then ph = ph - 1 end  -- keep the top pixel row empty
  local pts = resample(values, pw)
  if not lo then
    lo, hi = math.huge, -math.huge
    for _, v in ipairs(pts) do
      if v < lo then lo = v end
      if v > hi then hi = v end
    end
  end
  local heights = {}
  for i, v in ipairs(pts) do
    if hi > lo then
      heights[i] = math.max(1, math.min(ph, 1 + math.floor((v - lo) / (hi - lo) * (ph - 1) + 0.5)))
    else
      heights[i] = math.ceil(ph / 2)
    end
  end
  local top = h * 3
  blitPixels(x, y, w, h, function(px, py)
    return heights[px] ~= nil and heights[px] >= top - py + 1
  end, fg, bg)
end

-- Big digits for the live price: a 3x5 pixel font, drawn k pixels per font pixel.
local FONT = {
  ["0"] = { "111", "101", "101", "101", "111" },
  ["1"] = { "010", "110", "010", "010", "111" },
  ["2"] = { "111", "001", "111", "100", "111" },
  ["3"] = { "111", "001", "011", "001", "111" },
  ["4"] = { "101", "101", "111", "001", "001" },
  ["5"] = { "111", "100", "111", "001", "111" },
  ["6"] = { "111", "100", "111", "101", "111" },
  ["7"] = { "111", "001", "001", "010", "010" },
  ["8"] = { "111", "101", "111", "101", "111" },
  ["9"] = { "111", "101", "111", "001", "111" },
  ["."] = { "0", "0", "0", "0", "1" },
  [","] = { "0", "0", "0", "1", "1" },
}

-- Size in cells of `s` drawn at pixel scale k.
local function bigTextSize(s, k)
  local px = 0
  for i = 1, #s do
    local glyph = FONT[s:sub(i, i)]
    if glyph then px = px + #glyph[1] + 1 end
  end
  return math.ceil(math.max(0, px - 1) * k / 2), math.ceil(5 * k / 3)
end

local function drawBigText(x, y, s, k, fg, bg)
  local w, h = bigTextSize(s, k)
  local columns, px = {}, 0
  for i = 1, #s do
    local glyph = FONT[s:sub(i, i)]
    if glyph then
      for gx = 1, #glyph[1] do
        for _ = 1, k do
          px = px + 1
          columns[px] = { glyph, gx }
        end
      end
      px = px + k  -- gap between characters
    end
  end
  local offY = math.floor((h * 3 - 5 * k) / 2)  -- centre vertically
  blitPixels(x, y, w, h, function(cx, cy)
    local col = columns[cx]
    if not col then return false end
    local line = col[1][math.floor((cy - 1 - offY) / k) + 1]
    return line ~= nil and line:sub(col[2], col[2]) == "1"
  end, fg, bg)
  return w, h
end

-------------------------------------------------------------------------------
-- List view
-------------------------------------------------------------------------------

local function drawCoin(i, coin)
  local L, T, C = layout, theme, layout.cols
  local y = L.top + (i - 1) * L.band
  local bg = (i % 2 == 0) and T.stripe or T.bg
  for r = 0, L.band - 1 do fillRow(y + r, bg) end

  put(C.sym, y, coin.sym, T.sym, bg)
  if C.showName then put(C.name, y, coin.name:sub(1, 9), T.dim, bg) end
  if L.band >= 2 then put(C.sym, y + 1, coin.name:sub(1, 9), T.dim, bg) end

  local d = prices[coin.id]
  if not d then
    putRight(C.priceEnd, y, "n/a", T.faint, bg)
    return
  end
  putRight(C.priceEnd, y, formatPrice(d.price), T.text, bg)

  if C.showChange then
    local col, arrow = trendStyle(d.change)
    put(C.chg, y, arrow, col, bg)
    putRight(C.chg + 8, y, formatChange(d.change), col, bg)
    if L.band >= 2 and d.change7d then
      putRight(C.chg + 8, y + 1, "7d " .. formatChange(d.change7d, 1), (trendStyle(d.change7d)), bg)
    end
  end

  if C.showSpark and d.spark then
    local trend = d.change7d or (d.spark[#d.spark] - d.spark[1])
    -- Without row stripes (black & white monitors), a gap keeps neighbouring charts apart.
    drawChart(C.spark, y, C.sparkW, L.band, d.spark, (trendStyle(trend)), bg, T.stripe == T.bg)
  end
end

local function drawListFooter()
  local L, T = layout, theme
  local y = L.h
  fillRow(y, T.bg)
  local secondsLeft = math.max(0, math.ceil(nextRefresh - now()))
  local right = status.busy and "updating..." or ("next " .. secondsLeft .. "s")
  local room = math.max(0, L.w - #right - 3)
  local options, col = { "" }, T.faint
  if status.error then
    options, col = { "! Update failed, retrying", "! Update failed", "! Failed" }, T.err
  elseif status.updated then
    options = {
      "Updated " .. status.updated .. " via " .. status.source,
      "Updated " .. status.updated:sub(1, 5) .. " via " .. status.source,
      "Updated " .. status.updated,
      status.updated,
    }
    if status.warn then col = T.warn end
  end
  put(2, y, fitText(options, room), col, T.bg)
  putRight(L.w - 1, y, right, status.busy and T.busy or T.faint, T.bg)
end

local function drawList()
  local L, T, C = layout, theme, layout.cols
  mon.setBackgroundColor(T.bg)
  mon.clear()

  fillRow(1, T.titleBg)
  put(2, 1, CONFIG.title, T.titleText, T.titleBg)
  local clock = os.date("%H:%M")
  if #CONFIG.title + #clock + 4 <= L.w then putRight(L.w - 1, 1, clock, T.titleText, T.titleBg) end
  local hint = "tap a coin for details"
  local hintX = math.floor((L.w - #hint) / 2) + 1
  -- Centred, with at least two spaces between it and the title and the clock.
  if T == COLOR_THEME and hintX >= #CONFIG.title + 4 and hintX + #hint + #clock + 2 <= L.w then
    put(hintX, 1, hint, T.titleText, T.titleBg)
  end

  if L.header then
    put(C.sym, 2, "COIN", T.dim, T.bg)
    putRight(C.priceEnd, 2, "PRICE " .. CONFIG.currency:upper(), T.dim, T.bg)
    if C.showChange then putRight(C.chg + 8, 2, "24H", T.dim, T.bg) end
    if C.showSpark then put(C.spark, 2, "7 DAYS", T.dim, T.bg) end
  end

  if next(prices) == nil then
    local msg = status.error and "Can't reach the price APIs" or "Fetching prices..."
    local y = math.floor((L.h + 1) / 2)
    put(math.max(1, math.floor((L.w - #msg) / 2) + 1), y, msg, status.error and T.err or T.dim, T.bg)
  else
    for i, coin in ipairs(CONFIG.coins) do drawCoin(i, coin) end
  end

  drawListFooter()
end

-- Which coin is on screen row y (nil if none).
local function coinAt(y)
  local L = layout
  if y < L.top then return nil end
  local i = math.floor((y - L.top) / L.band) + 1
  if i <= #CONFIG.coins then return i end
  return nil
end

-------------------------------------------------------------------------------
-- Coin page (detail view)
-------------------------------------------------------------------------------

local TABS = { { id = "live", label = "LIVE" }, { id = "24h", label = "24H" }, { id = "7d", label = "7D" } }

-- 24h change in % and in money, from the live feed or else CoinGecko.
local function dayChange(d)
  local price = (live and live.price) or (d and d.price)
  if live and live.price and live.open and live.open > 0 then
    return (live.price - live.open) / live.open * 100, live.price - live.open, price
  end
  if d and d.change and price then
    return d.change, price - price / (1 + d.change / 100), price
  end
  return nil, nil, price
end

-- Values for the chart tab; nil plus a message when there's nothing to show yet.
local function chartValues(tab, d, count)
  if tab == "live" then
    local ticks = live and live.ticks or {}
    local t1 = now()
    if #ticks == 0 or t1 - ticks[1].t < 2 then
      return nil, (live and live.state == "offline") and "No live feed for this coin" or "Waiting for trades..."
    end
    local t0 = math.max(ticks[1].t, t1 - LIVE_WINDOW)
    local out, j = {}, 1
    for i = 1, count do
      local t = t0 + (t1 - t0) * (i - 1) / (count - 1)
      while j < #ticks and ticks[j + 1].t <= t do j = j + 1 end
      out[i] = ticks[j].p
    end
    return out, nil, t1 - t0
  end
  local spark = d and d.spark
  if not spark then return nil, "No chart data yet" end
  local values = {}
  for i = (tab == "24h") and math.max(1, #spark - 24) or 1, #spark do
    values[#values + 1] = spark[i]
  end
  local p = (live and live.price) or (d and d.price)
  if p then values[#values + 1] = p end
  return values
end

local function statItems(coin, d)
  d = d or {}
  local l = live or {}
  local items = {}
  local function add(label, value, color)
    if value then items[#items + 1] = { label, value, color } end
  end
  local high, low = l.high or d.high, l.low or d.low
  add("High", high and formatPrice(high))
  add("Low", low and formatPrice(low))
  add("Volume", formatBig(d.volume or (l.volume and l.price and l.volume * l.price), CONFIG.currencySymbol))
  add("Mkt cap", formatBig(d.mcap, CONFIG.currencySymbol))
  add("Bid", l.bid and formatPrice(l.bid))
  add("Ask", l.ask and formatPrice(l.ask))
  add("7d", d.change7d and formatChange(d.change7d), d.change7d and (trendStyle(d.change7d)))
  add("Rank", d.rank and ("#" .. math.floor(d.rank)))
  add("ATH", d.ath and formatPrice(d.ath))
  add("From ATH", d.athChange and formatChange(d.athChange, 1), d.athChange and (trendStyle(d.athChange)))
  add("Supply", d.supply and (formatBig(d.supply) .. " " .. coin.sym))
  return items
end

local function drawStats(x, y, width, rows, coin, d)
  local T = theme
  local items = statItems(coin, d)
  local cols = width >= 58 and 3 or (width >= 30 and 2 or 1)
  local cellW = math.floor((width + 2) / cols)
  for r = 1, rows do
    for c = 1, cols do
      local item = items[(r - 1) * cols + c]
      if item then
        local cx = x + (c - 1) * cellW
        local right = cx + cellW - 3
        local value = item[2]:sub(1, math.max(0, right - cx - #item[1]))
        put(cx, y + r - 1, item[1], T.dim, T.bg)
        putRight(right, y + r - 1, value, item[3] or T.text, T.bg)
      end
    end
  end
end

local function drawTrades(x, y1, y2, width)
  local T = theme
  for y = y1, y2 do put(x, y, string.rep(" ", width), T.text, T.stripe) end
  put(x + 1, y1 + 1, "RECENT TRADES", T.dim, T.stripe)
  local trades = live and live.trades or {}
  local withTime = width >= 32  -- time column only if there's room
  local priceEnd = x + (withTime and 20 or 11)
  for i = 1, math.min(#trades, y2 - y1 - 2) do
    local trade, y = trades[i], y1 + 2 + i
    local col = trade.dir > 0 and T.up or (trade.dir < 0 and T.down or T.text)
    if withTime then put(x + 1, y, os.date("%H:%M:%S", math.floor(trade.t)), T.faint, T.stripe) end
    putRight(priceEnd, y, formatNumber(trade.p), col, T.stripe)
    putRight(x + width - 2, y, formatSize(trade.size):sub(1, x + width - priceEnd - 3), T.dim, T.stripe)
  end
end

local function drawDetailFooter(w, h)
  local T, l = theme, live
  fillRow(h, T.bg)
  local left, col, right = { "" }, T.faint, ""
  if l and l.state == "live" then
    local ago = l.lastTrade and formatDuration(now() - l.lastTrade) .. " ago" or "-"
    left = { "Live from Coinbase, last trade " .. ago, "Last trade " .. ago, "Live" }
    local elapsed = now() - l.opened
    if elapsed >= 10 then
      right = math.floor(l.tradeCount / elapsed * 60 + 0.5) .. " trades/min"
    end
  elseif l and l.state == "polling" then
    left = { "Polling Coinbase every " .. POLL_SECONDS .. "s (" .. tostring(l.why) .. ")",
             "Polling Coinbase every " .. POLL_SECONDS .. "s", "Polling" }
    col = T.warn
    if l.pollError then left, col = { "Coinbase: " .. tostring(l.pollError), "No live data" }, T.err end
  elseif l and l.state == "connecting" then
    left = { "Connecting to Coinbase...", "Connecting..." }
  else
    left, col = { "No live data: " .. tostring(l and l.why), "No live data" }, T.err
  end
  if #right + 6 > w then right = "" end
  put(2, h, fitText(left, w - #right - 4), col, T.bg)
  if right ~= "" then putRight(w - 1, h, right, T.faint, T.bg) end
end

local function drawDetail()
  local T, w, h = theme, layout.w, layout.h
  local coin, l = detail.coin, live
  local d = prices[coin.id]
  mon.setBackgroundColor(T.bg)
  mon.clear()

  -- Title bar: back button, coin name, live badge.
  fillRow(1, T.titleBg)
  local back = " < Back "
  put(1, 1, back, T.buttonText, T.buttonBg)
  detail.backEnd = #back
  local badge, badgeBg = " OFFLINE ", T.badgeOff
  if l and l.state == "live" then
    badge, badgeBg = " LIVE ", T.badgeLive
  elseif l and l.state == "connecting" then
    badge, badgeBg = " CONNECTING ", T.badgeWait
  elseif l and l.state == "polling" then
    badge, badgeBg = " POLLING ", T.badgeWait
  end
  if #back + #badge + 2 <= w then putRight(w, 1, badge, T.badgeText, badgeBg) else badge = "" end
  local nameRoom = w - #back - #badge - 2
  local title = coin.name == coin.sym and coin.sym or (coin.sym .. "  " .. coin.name)
  put(#back + 2, 1, fitText({ title, coin.sym }, nameRoom), T.titleText, T.titleBg)

  -- A "recent trades" column on wide monitors.
  local panelW = (w >= 80 and 32) or (w >= 64 and 24) or 0
  local mw = w - panelW
  if panelW > 0 then drawTrades(mw + 1, 2, h - 1, panelW) end

  -- Big live price, coloured by the direction of the last trade.
  local change, changeAbs, price = dayChange(d)
  local y = h >= 16 and 3 or 2
  local priceH = 1
  if not price then
    put(2, y, (l and l.state == "connecting") and "Connecting..." or "No price yet", T.dim, T.bg)
  else
    local digits, unit = formatNumber(price), CONFIG.currency:upper()
    local priceCol = T.text
    if l and l.dir == 1 then priceCol = T.up elseif l and l.dir == -1 then priceCol = T.down end
    local drawn = false
    -- As big as fits: within the width, at most a quarter of the height.
    for k = 6, 1, -1 do
      local cw, ch = bigTextSize(digits, k)
      if cw + #unit + 3 <= mw - 1 and h - (y + ch) >= 6 and (k == 1 or ch <= h / 4) then
        drawBigText(2, y, digits, k, priceCol, T.bg)
        put(2 + cw + 1, y + ch - 1, unit, T.dim, T.bg)
        priceH, drawn = ch, true
        break
      end
    end
    if not drawn then put(2, y, formatPrice(price) .. " " .. unit, priceCol, T.bg) end
  end
  y = y + priceH

  -- 24h change under the price.
  if change then
    local col, arrow = trendStyle(change)
    local sign = changeAbs >= 0 and "+" or "-"
    local text = arrow .. " " .. sign .. formatPrice(math.abs(changeAbs)) .. "  " .. formatChange(change) .. "  24h"
    put(2, y, text:sub(1, mw - 2), col, T.bg)
  end
  y = y + 1

  -- Share the rest between stats and the chart (tabs row + at least 3 chart rows).
  local rest = h - y
  local statsRows = math.max(0, math.min(4, rest - 4))
  local gap = (rest - statsRows - 4 >= 2) and 1 or 0
  y = y + gap
  if statsRows > 0 then
    drawStats(2, y, mw - 2, statsRows, coin, d)
    y = y + statsRows + gap
  end

  -- Chart tabs.
  detail.tabsY, detail.tabs = y, {}
  local tx = 2
  for _, tab in ipairs(TABS) do
    local label = " " .. tab.label .. " "
    local active = detail.tab == tab.id
    put(tx, y, label, active and T.tabText or T.dim, active and T.tabBg or T.stripe)
    detail.tabs[#detail.tabs + 1] = { id = tab.id, x1 = tx, x2 = tx + #label - 1 }
    tx = tx + #label + 1
  end

  -- Chart, with its high and low on the right.
  local chartY, chartH = y + 1, h - y - 1
  local values, msg, span = chartValues(detail.tab, d, (mw - 2) * 2)
  if values and chartH >= 1 then
    local lo, hi = math.huge, -math.huge
    for _, v in ipairs(values) do
      if v < lo then lo = v end
      if v > hi then hi = v end
    end
    local hiText, loText = formatNumber(hi), formatNumber(lo)
    local labelW = math.max(#hiText, #loText) + 1
    local chartW = mw - 2 - labelW
    local pct = values[1] > 0 and (values[#values] - values[1]) / values[1] * 100 or 0
    local col = trendStyle(pct)
    drawChart(2, chartY, chartW, chartH, values, col, T.bg, false, lo, hi)
    putRight(mw - 1, chartY, hiText, T.dim, T.bg)
    if chartH > 1 then putRight(mw - 1, chartY + chartH - 1, loText, T.dim, T.bg) end
    local info = formatChange(pct)
    if span then info = fitText({ "last " .. formatDuration(span) .. "  " .. info, info }, mw - 1 - tx) end
    if #info > 0 and mw - #info > tx then putRight(mw - 1, y, info, col, T.bg) end
  elseif chartH >= 1 then
    put(2, chartY + math.floor((chartH - 1) / 2), msg or "No data", T.dim, T.bg)
  end

  drawDetailFooter(mw, h)
  if l then l.dirty = false end
end

local function draw()
  if not mon then return end
  if view == "detail" then drawDetail() else drawList() end
  lastDraw = now()
end

-------------------------------------------------------------------------------
-- Computer screen status
-------------------------------------------------------------------------------

local function drawStatus()
  local color = term.isColor and term.isColor()
  local function line(text, col)
    term.setTextColor(color and col or colors.white)
    print(text)
  end
  term.setBackgroundColor(colors.black)
  term.clear()
  term.setCursorPos(1, 1)
  line("Crypto price board", colors.yellow)
  line("")
  if mon then
    line(("Monitor: %s, %dx%d at text scale %s"):format(monName, layout.w, layout.h, tostring(scale)), colors.white)
  else
    line("No monitor found. Put one on top of the computer.", colors.red)
  end
  if status.updated then line("Last update: " .. status.updated .. " via " .. status.source, colors.white) end
  if status.warn then line(status.warn, colors.orange) end
  if status.error then line("Last try failed: " .. status.error, colors.red) end
  if view == "detail" and live then
    local how = ({ live = "live via websocket", connecting = "connecting...", polling = "polling",
                   offline = "no live data" })[live.state] or live.state
    line("Showing: " .. detail.coin.sym .. " (" .. how .. ")", colors.white)
    if live.why and live.state ~= "live" then line("  " .. tostring(live.why), colors.orange) end
  end
  line("")
  line("Tap a coin on the monitor to open it.", colors.lightGray)
  line("Hold Ctrl+T to stop.", colors.lightGray)
end

-------------------------------------------------------------------------------
-- Main loops
-------------------------------------------------------------------------------

local function requestRefresh()
  nextRefresh = math.min(nextRefresh, lastRefresh + 10)  -- not more than once every 10s (rate limits)
  os.queueEvent("crypto_wake")
end

local function openDetail(i)
  detail = { coin = CONFIG.coins[i], tab = "live", lastTouch = now() }
  view = "detail"
  openLive(detail.coin)
  draw()
  drawStatus()
end

local function closeDetail()
  closeLive()
  view, detail = "list", nil
  draw()
  drawStatus()
end

local function onTouch(x, y)
  if view == "list" then
    local i = coinAt(y)
    if i then openDetail(i) else requestRefresh() end
    return
  end
  detail.lastTouch = now()
  if y == 1 and x <= (detail.backEnd or 8) then
    closeDetail()
    return
  end
  if y == detail.tabsY then
    for _, tab in ipairs(detail.tabs or {}) do
      if x >= tab.x1 and x <= tab.x2 then
        detail.tab = tab.id
        draw()
      end
    end
  end
end

-- Downloads list prices every refreshSeconds (and polls the live price if websockets fail).
-- It runs side by side with uiLoop, so taps and live updates keep working during downloads.
local function priceLoop()
  while true do
    if now() >= nextRefresh then
      status.busy = true
      os.queueEvent("crypto_redraw")
      local ok = refresh()
      status.busy = false
      lastRefresh = now()
      nextRefresh = lastRefresh + (ok and CONFIG.refreshSeconds or RETRY_SECONDS)
      os.queueEvent("crypto_redraw")
      drawStatus()
    end
    local l = live
    if l and l.state == "polling" and now() - (l.lastPoll or 0) >= POLL_SECONDS then
      pollLive(l)
    end

    local wait = nextRefresh - now()
    if live and live.state == "polling" then
      wait = math.min(wait, POLL_SECONDS - (now() - (live.lastPoll or 0)))
    end
    local timer = os.startTimer(math.max(0.05, wait))
    local event, arg
    repeat
      event, arg = os.pullEvent()
    until (event == "timer" and arg == timer) or event == "crypto_wake"
  end
end

-- Handles taps, the monitor, the live feed, and drawing.
local function uiLoop()
  draw()
  local tick = os.startTimer(0.25)
  while true do
    local event, a, b, c = os.pullEvent()
    if event == "timer" and a == tick then
      tick = os.startTimer(0.25)
      if view == "detail" and CONFIG.detailTimeout and now() - detail.lastTouch > CONFIG.detailTimeout then
        closeDetail()
      elseif (view == "detail" and live and live.dirty) or now() - lastDraw >= 1 then
        draw()  -- live pages redraw up to 4 times a second, the list once a second
      end
    elseif event == "timer" and live and a == live.retryTimer then
      live.retryTimer = nil
      connectLive(live)
    elseif event == "crypto_redraw" then
      draw()
    elseif event == "monitor_touch" then
      if mon and a == monName then onTouch(b, c) end
    elseif event == "monitor_resize" and mon then
      -- Changing the text scale fires this too, so only react to real size changes.
      local w, h = mon.getSize()
      if w ~= layout.w or h ~= layout.h then
        attachMonitor()
        draw()
        drawStatus()
      end
    elseif event == "peripheral" or event == "peripheral_detach" then
      attachMonitor()
      draw()
      drawStatus()
    elseif event == "websocket_success" or event == "websocket_failure"
        or event == "websocket_message" or event == "websocket_closed" then
      local before = live and live.state
      onWebsocketEvent(event, a, b)
      if live and live.state ~= before then drawStatus() end
    end
  end
end

local function run()
  if not http then
    error("The HTTP API is off. Set http.enabled = true in the CC: Tweaked server config.", 0)
  end
  attachMonitor()
  drawStatus()
  parallel.waitForAny(priceLoop, uiLoop)
end

local ok, err = pcall(run)

closeLive()
if mon then
  pcall(function()
    if mon.setPaletteColour and term.nativePaletteColour then
      mon.setPaletteColour(STRIPE, term.nativePaletteColour(STRIPE))
    end
    mon.setTextScale(1)
    mon.setBackgroundColor(colors.black)
    mon.setTextColor(colors.white)
    mon.clear()
    mon.setCursorPos(1, 1)
    mon.write("Crypto board stopped")
  end)
end
term.setTextColor(colors.white)
term.setBackgroundColor(colors.black)
if not ok and err ~= "Terminated" then
  printError(err)
else
  print("Crypto board stopped.")
end
