-- CoinGecko answers 429 (rate limited): the board should fall back to Coinbase.
local scenario = EMU.load("offline")
scenario.http["api%.coingecko%.com/api/v3/coins/markets"] = function()
  return '{"status":{"error_code":429}}', 429
end
return scenario
