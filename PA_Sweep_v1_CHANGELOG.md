# PA-Sweep v1 — Change Log

## Phase 2 Change Log (previous release)

### Scope

This patch corrects the implementation issues found during the code audit. It preserves the PA-Sweep v1 setup rules and adds no indicators, entry filters, or parameter optimization. No backtests were run, and live trading remains disabled by default.

### Changes

- **MSS timing and identity:** The EA stores the sweep candle timestamp and extreme, plus the timestamp and price of the confirmed internal swing that existed before the sweep. MSS now requires a later closed M15 candle to cross that reference from the opposite side. The sweep candle cannot qualify. Sweep, MSS, and expiry events are logged.
- **Signal deduplication and restart:** Pending setup fields and the last consumed MSS timestamp are stored in terminal global variables keyed to symbol and magic number. Signal consumption is persisted before an order attempt. A restart restores an unexpired setup when its source candle is still available; stale, incomplete, or invalid state is discarded safely. The EA seeds its current M15 bar timestamp on initialization so it does not replay the most recent already-processed candle.
- **Daily loss protection:** The daily baseline is account equity saved with the account login, server identity, and broker server date. It remains stable across EA/terminal restarts and resets when the server date changes. Current account equity includes realized and floating P&L and charges reflected in equity, including commission and swap. If same-day persisted data is incomplete or invalid, new entries are blocked instead of resetting the baseline. Reaching the configured limit blocks new entries; existing positions are left open.
- **Risk sizing:** Direction-specific `OrderCalcProfit` estimates the one-lot loss between the normalized entry reference and stop. Volume is reduced by the configured `InpEstimatedCommissionPerLot` round-turn allowance, bounded by broker min/max/step, and rounded down. A minimum lot that exceeds the risk budget is skipped. Estimated risk and volume are logged.
- **Price and broker constraints:** Entry reference, SL, and TP are normalized to the symbol tick size. SL and TP are validated independently against the greater of broker stop and freeze distances. The EA skips invalid levels rather than widening the stop; position size is calculated from the normalized stop.
- **Position blocking:** `InpBlockForeignPositions` controls whether manual and other-EA positions on the same symbol block entries. The EA's own positions always block another entry.

### Final configuration correction

The explicit final configuration sets `InpMaxDailyLossPercent=1.0`. Per-trade risk remains 0.25%, and `InpEnableTrading` remains false by default. This changes configuration only; strategy logic is unchanged.

### Commission input

`InpEstimatedCommissionPerLot` remains configurable and defaults to `0.0` because no broker commission schedule was available. Zero is only a placeholder for the sizing allowance; it does not represent realistic backtesting costs. Set it to the broker's round-turn commission per lot before testing, and configure tester commission costs separately. Actual commissions and swaps reflected in account equity remain covered by the daily equity limit.

### Validation

- MetaEditor compilation: **0 errors, 0 warnings**.
- Backtests: **not run**, as requested.
- Live trading: remains **disabled by default** (`InpEnableTrading=false`).
- Profitability: no profitability claim is made.

---

## Reliability Phase 1 — H1, H2, H3 (this release)

### Scope

This release addresses the three high-priority findings from the static audit of `PA_Sweep_v1.mq5`:

- **H1:** single-instance protection was missing.
- **H2:** reconciliation treated "not found" as permission to retry.
- **H3:** corrupt state was reset automatically and could erase in-flight execution knowledge.

The trading strategy is unchanged. Entry logic, MSS logic, sweep detection, SL/TP calculation, ATR handling, risk percentages, volume rounding, daily/drawdown limits, broker level checks, and all existing trading inputs keep their previous meaning and values. One new non-strategy input was added: `InpManualRecoveryId`.

### H1 — Single-instance protection

- A lock file is created in the terminal common folder (live/demo charts) or the local tester folder (Strategy Tester). Name: `PAS2_<login>_<serverhash>_<symbolhash>_<magic>.lock`.
- The file is held open without sharing flags for the life of the EA. On Windows the OS releases the handle if the terminal terminates unexpectedly.
- The lock record stores: owner token, lease time, login, server hash, symbol hash, magic, terminal hash, and status (`ACTIVE` / `RELEASED`).
- A lease of 15 seconds is refreshed every 5 seconds by `OnTimer`. If a lock record exists with a different active owner and an unexpired lease, acquisition is rejected.
- A record with an expired lease or status `RELEASED` is taken over as a stale lock and the takeover is logged.
- Release checks that the record owner matches this instance before writing `RELEASED`. It never modifies or releases another owner's lock.
- Heartbeat checks the record owner before refreshing. If the owner changed, the handle is closed and trading stays blocked.
- Acquisition, rejection (with holder details when readable), heartbeat failure, stale takeover, release, and owner-mismatch events are logged.
- Strategy Tester and optimization runs skip the file lock and log that fact, because each tester run is an isolated environment.
- `OnInit` returns `INIT_FAILED` when another live instance holds the lock. The rejected instance does not load or write state.

### H2 — Safe order reconciliation

- `ReconcilePendingOrder()` now matches only strong identifiers for the current signal:
  - exact signal comment `PS<signal_time>`;
  - saved order ticket, matched against active order ticket, history order ticket, deal order ticket, position identifier, or deal position identifier;
  - symbol and magic must always match.
- The old time-window fallback (any own deal after the request time) was removed.
- Reconciliation returns one of: `RECONCILE_ERROR`, `RECONCILE_NOT_FOUND`, `RECONCILE_PENDING`, `RECONCILE_CONFIRMED`, `RECONCILE_REJECTED`.
- `RECONCILE_NOT_FOUND` and `RECONCILE_ERROR` are treated as UNCERTAIN. They never cause an automatic retry.
- Once `EXEC_SUBMITTING` or `EXEC_UNCERTAIN` is reached, the EA never sends another order for that signal. It only reconciles.
- If reconciliation confirms execution (matching position, fill deal, filled/partially filled history order), the signal is finalized as consumed.
- If a matching history order is rejected, canceled, or expired and no matching deal exists, the signal is finalized as consumed without a retry.
- If the execution deadline passes without confirmation, the EA sets a persistent recovery lock with reason `UNRESOLVED_EXECUTION`, finalizes the signal as consumed, and requires explicit manual recovery.
- The `SUBMITTING -> UNCERTAIN` transition is persisted before reconciliation continues. Pre-send retries remain allowed only when `PrepareAndSendOrder()` returns false before calling the trade function (no broker request was sent).
- `OnTimer` also calls `ManagePendingExecution()` so reconciliation does not depend only on price ticks.

### H3 — Fail-closed corrupt-state recovery

- `LoadSetupState()` now returns `STATE_LOAD_NONE`, `STATE_LOAD_OK`, or `STATE_LOAD_CORRUPT` with a detail string.
- If both state slots exist but fail validation, the EA does not reset state. It:
  - writes a persistent recovery lock with reason `CORRUPT_STATE`;
  - leaves both state slots untouched as evidence;
  - logs a clear error with the lock ID, the validation detail, and instructions;
  - releases the single-instance lock and returns `INIT_FAILED`.
- While a recovery lock is active, the EA refuses to start (or stops trading during a session), and all automatic retries are disabled.
- The recovery lock is stored in terminal global variables under the existing account/server/symbol/magic scope: `...RID` (lock ID), `...RRS` (reason), `...RTM` (time), `...RSG` (signal time).
- Manual recovery requires the operator to set the new input `InpManualRecoveryId` to the lock ID printed in the log, then reload the EA.
  - For `UNRESOLVED_EXECUTION`: any restored pending/uncertain signal is finalized as consumed with no retry; state remains as saved.
  - For `CORRUPT_STATE`: a clean state snapshot is created with cursor and consumed floor set to the latest closed M15 candle. Peak equity is reset to current equity. No historical candle is replayed.
  - The lock is cleared and logged only after the state save succeeds.
  - The log reminds the operator to reset `InpManualRecoveryId` to 0.
- Restarting the EA without the matching recovery ID never clears the lock.
- A recovery lock record that is itself incomplete/corrupt remains active and logs that manual inspection of the terminal global variables is required.
- Input-dependent validation bounds in `ReadStateSlot()` were replaced with absolute sanity limits (`n <= 1,000,000`, `q <= 1,000,000`). Changing `InpSetupExpiryBars`, `InpMaxExecutionAttempts`, or other inputs no longer invalidates an existing snapshot or erases in-flight execution knowledge.
- A restored snapshot without a valid M15 cursor is treated as corrupt and triggers a recovery lock instead of a silent reset.
- New input validation rejects negative ATR buffer inputs.

### Files and compatibility

- State snapshot format, key names, and execution-state numeric values are unchanged. Existing Phase 2 state slots remain readable.
- Existing daily-baseline keys and behavior are unchanged.
- Existing command comments and order behavior are unchanged.
- Added one input: `InpManualRecoveryId` (default `0`, manual recovery only).
- Added `OnTimer()` for lease heartbeat and reconciliation.
- Saved compiled `PA_Sweep_v1.ex5` in the repository was not regenerated here; rebuild it in MetaEditor from the updated source before use.

### Validation

- Static review of the full modified source: completed.
- MetaEditor compilation: **0 errors, 0 warnings** (see test report).
- Runtime, Strategy Tester, multi-instance, timeout, restart, and broker tests: **NOT TESTED** in this environment. See `PA_Sweep_v1_RELIABILITY_PHASE1_TEST_REPORT.md`.
- Live trading remains disabled by default (`InpEnableTrading=false`).

---

## Repository integration and independent review (2026-12-18)

- The modified `PA_Sweep_v1.mq5` was uploaded to `main` in commit `ced080a58ec33ebfcfbb106d278a5fac63d0f2d0`. GitHub blob SHA: `514963c858672eac6f4a2876985c864cb55cc2ee`. SHA-256: `0eee7a96ebf9f26ab15d833f7f18e3ef3c16ac54f1f087cd3c0f8aa2123232ab`. Size: 65,267 bytes, 1,094 lines.
- Temporary transfer files were removed in commit `8bad61bffbbbb2553c87e523415531d42276dd4d`.
- MetaEditor compile of the committed source: **0 errors, 0 warnings**.
- Independent review found code-level defects. See `PA_Sweep_v1_RELIABILITY_PHASE1_TEST_REPORT.md` for details: H1 heartbeat write failure does not fail closed; `EventSetTimer` return is ignored; H3 missing state slots with existing state evidence can silently reset; manual recovery resets generation and can select an old valid slot; boolean flags are not strictly validated; changing `InpMagic` starts a new state namespace; corrupt slots are not archived during manual recovery.
- No source code changes were made in this review step. Fixes require approval.
- Runtime tests remain **NOT TESTED**. No claim is made that duplicate orders are impossible.

---

## Reliability Phase 1 Fixes — R1 to R8 (2026-12-18)

### Scope

This release implements the eight approved review findings R1–R8. Strategy and risk logic are unchanged: sweep detection, MSS conditions, entry/exit logic, SL/TP methodology, ATR calculations, risk percentages, position sizing, and all existing strategy inputs keep their previous values and behavior. No indicators or trading agents were added. R9, R10, and R11 were not implemented.

### Fixes

- **R1 — Heartbeat fail-closed:** `HeartbeatInstanceLock()` now stops trading if lock ownership cannot be confirmed or if the lease record cannot be written. It closes the lock handle, sets `instance_lock_held=false`, and sets `persistence_ready=false`, so `OnTick()` and `OnTimer()` stop trading and reconciliation for this session.
- **R2 — Timer initialization check:** `OnInit()` checks the return value of `EventSetTimer()`. If the heartbeat timer cannot start, initialization releases the lock and indicator handle and returns `INIT_FAILED`.
- **R3 — Missing state slots with evidence:** `LoadSetupState()` and `HasPriorStateEvidence()` treat missing state slots as `STATE_LOAD_CORRUPT` when prior evidence exists (peak-equity key `H`, legacy key, partial slot fields, or recovery-lock keys). A persistent `CORRUPT_STATE` recovery lock is set; no fresh state is created silently.
- **R4 — Manual recovery generation:** `SaveSetupState()` now chooses the next generation above every existing valid slot generation. Manual `CORRUPT_STATE` recovery archives evidence, invalidates both slots, writes a clean snapshot above the maximum prior valid generation, and verifies the recovered generation is above the other slot. Restart therefore selects the recovered slot.
- **R5 — Strict boolean validation:** `ReadStateSlot()` accepts `a` and `m` only when they are exactly `0.0` or `1.0`. Values such as `0.5` or `2` make the snapshot invalid.
- **R6 — Cross-magic namespace guard:** `CollectForeignMagicEvidence()` scans Global Variables for the same account/server/symbol under another magic. If prior state, pending execution, or recovery keys exist, the EA sets a persistent `MAGIC_NAMESPACE` recovery lock (reason `3`) and returns `INIT_FAILED`. Manual recovery with that lock ID archives the foreign keys and clears them before continuing. Changing `InpMagic` cannot silently start a clean namespace.
- **R7 — Archiving before recovery writes:** Before any manual recovery write, `ArchiveCurrentState()` writes both state slots, peak-equity key, and recovery-lock keys to a text file in the terminal common `Files` folder. `ArchiveForeignMagicState()` archives foreign-magic keys for R6 recovery. If archiving fails, manual recovery stops, the recovery lock is kept, and initialization returns `INIT_FAILED`. Corrupt/superseded state is not overwritten without an archive.
- **R8 — Partial-fill and placed-order verification:** `PrepareAndSendOrder()` stores the requested volume, SL, and TP in new optional state slot fields `X`, `K`, and `J` (old snapshots without them remain valid). `DONE`, `DONE_PARTIAL`, and `PLACED` responses no longer finalize immediately. `ReconcilePendingOrder()` verifies actual filled volume, remaining active order volume, position presence, symbol, magic, direction, SL, and TP before confirming. Partial fills and placed orders stay `UNCERTAIN` until fully verified; no automatic retry is sent. Rejected/canceled orders with zero fill finalize without retry. Partial terminal fills are verified from the position/history order before finalizing. Unresolved execution still reaches `UNRESOLVED_EXECUTION` recovery lock at the deadline.

### Compatibility and files

- State snapshot format remains backward compatible: all prior slot keys `V,G,A,D,P,L,T,B,N,M,S,E,Q,Y,Z,U,O,C,R` are unchanged. Optional `X,K,J` fields are written by this version and validated when present.
- Recovery reasons: existing `1` (`CORRUPT_STATE`) and `2` (`UNRESOLVED_EXECUTION`) are unchanged; `3` (`MAGIC_NAMESPACE`) is added for R6.
- No strategy input, default, or parameter was changed.
- Source: `PA_Sweep_v1.mq5`, 89,560 bytes, 1,521 lines. SHA-256: `74d7bcb068489ed16afa4941e243089fabcd3daaa76de73ede0bce608b2e8390`.

### Validation

- MetaEditor compile of the final source: **0 errors, 0 warnings**, `Result: 0 errors, 0 warnings, 4927 msec elapsed, cpu='X64 Regular'`.
- `PA_Sweep_v1.ex5` was rebuilt locally from the final source with MetaEditor (143,688 bytes, SHA-256 `f4295df45efaf2d6eee5c59da23f9266ac1e5e9842841bd2db47e93f9dc1534f`).
- Runtime, demo, broker, multi-instance, timeout, partial-fill, and restart tests: **NOT TESTED** in this environment. See `PA_Sweep_v1_R1_R8_IMPLEMENTATION_REPORT.md` and `PA_Sweep_v1_RELIABILITY_PHASE1_TEST_REPORT.md`.
- Live trading remains disabled by default (`InpEnableTrading=false`). No claim is made that duplicate orders are impossible.
