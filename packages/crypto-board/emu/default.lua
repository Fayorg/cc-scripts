-- Live: real CoinGecko and Coinbase data over the internet (needs network).
--   ./emu run crypto-board      tap a coin to open its live page (Coinbase websocket)
-- For a repeatable snapshot without network, use the "offline" scenario.
return {
  computer = "advanced",
  duration = 6,
  peripherals = {
    top = { type = "monitor", blocks = { 5, 3 } },
  },
}
