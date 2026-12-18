# PA-Sweep v1 — Phase 2 Change Log

## Scope

This patch corrects the implementation issues found during the code audit. It preserves the PA-Sweep v1 setup rules and adds no indicators, entry filters, or parameter optimization. No backtests were run, and live trading remains disabled by default.

## Changes

- **MSS timing and identity:** The EA stores the sweep candle timestamp and extreme, plus the timestamp and price of the confirmed internal swing that existed before the sweep. MSS now requires a later closed M15 candle to cross that reference from the opposite side. The sweep candle cannot qualify. Sweep, MSS, and expiry events are logged.
- **Signal deduplication and restart:** Pending setup fields and the last consumed MSS timestamp are stored in terminal global variables keyed to symbol and magic number. Signal consumption is persisted before an order attempt. A restart restores an unexpired setup when its source candle is still available; stale, incomplete, or invalid state is discarded safely. The EA seeds its current M15 bar timestamp on initialization so it does not replay the most recent already-processed candle.
- **Daily loss protection:** The daily baseline is account equity saved with the account login, server identity, and broker server date. It remains stable across EA/terminal restarts and resets when the server date changes. Current account equity includes realized and floating P&L and charges reflected in equity, including commission and swap. If same-day persisted data is incomplete or invalid, new entries are blocked instead of resetting the baseline. Reaching the configured limit blocks new entries; existing positions are left open.
- **Risk sizing:** Direction-specific `OrderCalcProfit` estimates the one-lot loss between the normalized entry reference and stop. Volume is reduced by the configured `InpEstimatedCommissionPerLot` round-turn allowance, bounded by broker min/max/step, and rounded down. A minimum lot that exceeds the risk budget is skipped. Estimated risk and volume are logged.
- **Price and broker constraints:** Entry reference, SL, and TP are normalized to the symbol tick size. SL and TP are validated independently against the greater of broker stop and freeze distances. The EA skips invalid levels rather than widening the stop; position size is calculated from the normalized stop.
- **Position blocking:** `InpBlockForeignPositions` controls whether manual and other-EA positions on the same symbol block entries. The EA's own positions always block another entry.

## Final configuration correction

The explicit final configuration sets `InpMaxDailyLossPercent=1.0`. Per-trade risk remains 0.25%, and `InpEnableTrading` remains false by default. This changes configuration only; strategy logic is unchanged.

## Commission input

`InpEstimatedCommissionPerLot` remains configurable and defaults to `0.0` because no broker commission schedule was available. Zero is only a placeholder for the sizing allowance; it does not represent realistic backtesting costs. Set it to the broker's round-turn commission per lot before testing, and configure tester commission costs separately. Actual commissions and swaps reflected in account equity remain covered by the daily equity limit.

## Validation

- MetaEditor compilation: **0 errors, 0 warnings**.
- Backtests: **not run**, as requested.
- Live trading: remains **disabled by default** (`InpEnableTrading=false`).
- Profitability: no profitability claim is made.
