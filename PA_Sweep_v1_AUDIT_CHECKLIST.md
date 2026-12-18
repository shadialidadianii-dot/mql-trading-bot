# PA-Sweep v1 — Updated Audit Checklist

## Signal logic

- [x] Swing candidates use only candles available at confirmation time; M15 sweep lookup excludes the sweep candle from pivot confirmation.
- [x] H1 directional bias comes from confirmed pivots on closed H1 candles.
- [x] Sweep requires a closed M15 candle to trade through a prior confirmed swing and close back across it.
- [x] Sweep candle time and sweep extreme are persisted.
- [x] MSS reference is a confirmed internal swing whose timestamp precedes the sweep.
- [x] MSS requires a subsequent closed candle to cross the reference level; sweep candle cannot confirm MSS.
- [x] Setup age advances on closed M15 bars and expires after the configured limit.
- [x] Sweep, MSS, and expiry events are logged.
- [x] The MSS candle timestamp is persisted as consumed before an order attempt.

## Risk and order handling

- [x] Daily reference equity persists by account/server and resets when the broker server date advances. First use initializes it; incomplete/invalid same-day state blocks entries safely.
- [x] Daily equity loss includes realized and floating account P&L and charges reflected in equity, including commission and swap.
- [x] Daily limit blocks new entries; it does not automatically close existing positions.
- [x] Daily loss default is 1.0% as requested; per-trade risk defaults remain 0.25%.
- [x] Position risk uses directional `OrderCalcProfit`, configured risk percent, and configurable round-turn commission allowance.
- [x] Commission allowance remains configurable; 0.0 is a placeholder and must not be treated as realistic backtesting commission.
- [x] Volume respects broker minimum, maximum, and step; it rounds down and skips when minimum volume exceeds the risk budget.
- [x] Entry reference, SL, and TP are normalized to trade tick size.
- [x] SL and TP are independently checked against broker stop/freeze levels; invalid levels are rejected without widening stop risk.
- [x] Manual/other-EA position blocking is configurable; own positions always block another entry.
- [x] Live trading remains disabled by default.

## Restart and persistence

- [x] Pending setup and consumed MSS timestamp persist in terminal global variables.
- [x] Restart restores valid setup state only when the sweep candle remains in local history and the setup is not expired.
- [x] Invalid or incomplete setup data is discarded safely.
- [x] The current M15 bar is seeded on initialization to avoid replaying the most recent processed closed candle.
- [x] If persistence of a consumed MSS identity fails, the order is skipped.

## Validation status

- [x] MetaEditor compile: 0 errors, 0 warnings.
- [ ] Strategy Tester runs: not run in Phase 2.
- [ ] Broker-specific symbol, commission, spread, and historical data validation: still required before backtesting.
