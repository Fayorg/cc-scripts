-- Offline: fixed fake prices instead of CoinGecko/Coinbase, so snapshots are repeatable.
--   ./emu snap crypto-board offline

-- id = { price, 24h %, 7d %, market cap, 24h volume }
local MARKET = {
  { "bitcoin", 97250.12, 2.31, 5.4, 1.92e12, 41.2e9 },
  { "ethereum", 3612.55, -1.12, 3.8, 435e9, 18.4e9 },
  { "binancecoin", 652.30, 0.42, -2.1, 94e9, 1.6e9 },
  { "solana", 231.84, 4.75, 12.6, 110e9, 5.2e9 },
  { "ripple", 2.4187, -3.40, 21.0, 138e9, 9.8e9 },
  { "dogecoin", 0.39621, 1.05, -6.3, 58e9, 3.1e9 },
  { "cardano", 1.0712, -0.86, 8.9, 37e9, 1.4e9 },
  { "litecoin", 118.44, 0.00, -1.5, 8.9e9, 0.9e9 },
}

-- A deterministic 7-day hourly chart ending at `price`.
local function sparkline(price, change7d, seed)
  local start, points = price / (1 + change7d / 100), {}
  for i = 1, 168 do
    local wave = math.sin(i / 9 + seed) * 0.012 + math.sin(i / 3.7 + seed * 2) * 0.006
    points[i] = (start + (price - start) * (i - 1) / 167) * (1 + wave)
  end
  points[168] = price
  return points
end

local markets = {}
for rank, m in ipairs(MARKET) do
  local id, price, change, change7d, mcap, volume = table.unpack(m)
  markets[rank] = {
    id = id, current_price = price,
    price_change_percentage_24h = change, price_change_percentage_7d_in_currency = change7d,
    high_24h = price * 1.021, low_24h = price * 0.968, total_volume = volume, market_cap = mcap,
    market_cap_rank = rank, ath = price * 1.11, ath_change_percentage = -9.9, circulating_supply = mcap / price,
    sparkline_in_7d = { price = sparkline(price, change7d, rank) },
  }
end

-- Coinbase, used for a coin's live page (polling, since websockets are off here).
local trade = 0
local function ticker(url)
  trade = trade + 1
  local base = url:find("BTC%-") and 97250 or 100
  local price = base * (1 + math.sin(trade / 2) * 0.0008)
  return {
    price = ("%.2f"):format(price), bid = ("%.2f"):format(price - 0.5), ask = ("%.2f"):format(price + 0.5),
    size = ("%.6f"):format(0.0042 * (trade % 5 + 1)), trade_id = trade,
  }
end

return {
  computer = "advanced",
  duration = 3,
  peripherals = {
    top = { type = "monitor", blocks = { 5, 3 } },
  },
  websockets = false,
  http = {
    ["api%.coingecko%.com/api/v3/coins/markets"] = markets,
    ["api%.exchange%.coinbase%.com/products/[^/]+/ticker"] = ticker,
    ["api%.exchange%.coinbase%.com/products/[^/]+/stats"] = function(url)
      local base = url:find("BTC%-") and 97250 or 100
      return { open = base * 0.977, high = base * 1.021, low = base * 0.968, volume = 18234.5, last = base }
    end,
  },
}
