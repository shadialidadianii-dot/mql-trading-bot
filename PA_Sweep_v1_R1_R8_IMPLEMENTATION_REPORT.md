# PA-Sweep v1 — R1–R8 Implementation Report

Date: 2026-12-18

Starting source commit (repository `main`): `b1b607cfedd013dd6b7c8531c93d2215a4a155f8` (source blob `514963c858672eac6f4a2876985c864cb55cc2ee`, SHA-256 `0eee7a96ebf9f26ab15d833f7f18e3ef3c16ac54f1f087cd3c0f8aa2123232ab`).

Final source: `PA_Sweep_v1.mq5`, 89,560 bytes, 1,521 lines.
Final source SHA-256: `74d7bcb068489ed16afa4941e243089fabcd3daaa76de73ede0bce608b2e8390`.
Git blob SHA (local computed): `ca6322e879c1de53c06ebb3ab75c08044f26f04e`.

Recoverable local backup made before edits: `PA_Sweep_v1_phase1_backup.mq5`, SHA-256 `0eee7a96ebf9f26ab15d833f7f18e3ef3c16ac54f1f087cd3c0f8aa2123232ab`. It is not committed.

## 1. Summary of R1–R8 fixes

| ID | Fix implemented |
|---|---|
| R1 | `HeartbeatInstanceLock()` now fails closed. If the lock record cannot be parsed, ownership/active status does not match, or `WriteLockRecord()` fails, the lock handle is closed, `instance_lock_held=false`, and `persistence_ready=false`. `OnTick()` and `OnTimer()` then stop trading and reconciliation for this session. |
| R2 | `OnInit()` checks `EventSetTimer(INSTANCE_HEARTBEAT_SECONDS)`. If it returns false, the EA logs an error, releases the ATR handle and single-instance lock, and returns `INIT_FAILED`. |
| R3 | `LoadSetupState()` returns `STATE_LOAD_CORRUPT` when state slots are missing or invalid but prior evidence exists. `HasPriorStateEvidence()` checks peak-equity key `H`, the legacy key, partial slot fields, and recovery-lock keys. `OnInit()` sets `CORRUPT_STATE` recovery lock and returns `INIT_FAILED`; no fresh snapshot is created silently. |
| R4 | `SaveSetupState()` computes the next generation above the maximum valid generation found in both slots (`MaxValidSlotGeneration()`). Manual `CORRUPT_STATE` recovery captures the maximum prior valid generation, archives evidence, invalidates both slot markers, writes a clean snapshot at generation `max+1`, and verifies the recovered generation is above the other slot. Restart selects the recovered snapshot by generation. |
| R5 | `ReadStateSlot()` requires `a` and `m` to be exactly `0.0` or `1.0`. Values such as `0.5` or `2` invalidate the snapshot. Derived checks use `==1.0` instead of `>0.5`. |
| R6 | `CollectForeignMagicEvidence()` scans Global Variables under the same account/server/symbol base prefix for keys belonging to another magic. If found without matching manual recovery, `OnInit()` sets a persistent `MAGIC_NAMESPACE` recovery lock (reason `3`) and returns `INIT_FAILED`. Manual recovery for that lock archives foreign keys with `ArchiveForeignMagicState()`, then removes them with `DeleteForeignMagicState()`. |
| R7 | `ArchiveCurrentState()` writes both state slots, peak equity `H`, and recovery-lock keys to a text file in the terminal common `Files` folder before any manual recovery write. `ArchiveForeignMagicState()` archives foreign-magic keys for R6 recovery. If archiving fails, manual recovery stops, the recovery lock is kept, and `INIT_FAILED` is returned. Corrupt/superseded state is not overwritten without an archive. |
| R8 | `PrepareAndSendOrder()` stores requested volume, SL, and TP in new optional slot fields `X`, `K`, `J`. Accepted responses (`DONE`, `DONE_PARTIAL`, `PLACED`) no longer finalize immediately; they persist `EXEC_UNCERTAIN` and run `ProcessUncertainExecution()`. `ReconcilePendingOrder()` verifies symbol, magic, direction, actual filled volume, remaining active order volume, position, and SL/TP from the position, active order, deals, and history order before confirming. Partial fills and placed orders stay pending; no automatic retry is sent. Rejected/canceled/expired zero-fill orders finalize without retry. Partial terminal fills require position/history verification. |

R9 (`TimeLocal()` lease clock), R10 (local `CTrade` rejection handling), and R11 (history failure vs state-save failure) were not changed.

## 2. Files modified

| File | Change |
|---|---|
| `PA_Sweep_v1.mq5` | Implemented R1–R8. |
| `PA_Sweep_v1_CHANGELOG.md` | Added R1–R8 release section. |
| `PA_Sweep_v1_RELIABILITY_PHASE1_TEST_REPORT.md` | Added R1–R8 implementation matrix and updated results. |
| `PA_Sweep_v1_R1_R8_IMPLEMENTATION_REPORT.md` | This new report. |
| `PA_Sweep_v1.ex5` | Rebuilt locally with MetaEditor from the final source (143,688 bytes, SHA-256 `f4295df45efaf2d6eee5c59da23f9266ac1e5e9842841bd2db47e93f9dc1534f`). Repository update status is stated in the final delivery message. |

## 3. Source diff summary

Diff against `PA_Sweep_v1_phase1_backup.mq5`:

- Added `expected_volume`, `expected_sl`, `expected_tp` to `SetupState`.
- Added recovery reason `RECOVERY_REASON_MAGIC_NAMESPACE=3`.
- `ReadStateSlot()`: strict boolean check for `a`/`m`; optional `X`/`K`/`J` validation; optional `load_into_globals` parameter.
- Added `MaxValidSlotGeneration()`, `HasAnyStateSlotField()`, `HasPriorStateEvidence()`.
- `SaveSetupState()`: generation above all valid slots; writes `X`,`K`,`J`.
- `LoadSetupState()`: R3 missing-slot-with-evidence handling.
- `ReadRecoveryLock()` / `RecoveryReasonName()`: accept and name reason `3`.
- Added archiving and cross-magic helpers: `WriteArchiveLine`, `StateBasePrefix`, `ArchiveFileName`, `ArchiveCurrentState`, `CollectForeignMagicEvidence`, `ArchiveForeignMagicState`, `DeleteForeignMagicState`, `InvalidateAllStateSlots`.
- `HeartbeatInstanceLock()`: fail-closed on parse/ownership/write failure.
- `OnInit()`: timer check; archive before manual recovery; R6 detection; R4 generation/invalidation/verification; MAGIC_NAMESPACE manual recovery.
- `PrepareAndSendOrder()`: persist requested volume/SL/TP before send.
- `FinalizePendingSignal()` and setup creation/cleanup: clear expected execution fields.
- Added `PriceMatches`, `VolumeMatches`, order/position/deal direction helpers, `VerifySlTp`, `ProcessUncertainExecution`.
- `ReconcilePendingOrder()`: full verification of position, active order, deals, and history order; partial/placed handling; no immediate finalize.
- `ManagePendingExecution()`: accepted retcodes go to persisted `EXEC_UNCERTAIN` verification instead of immediate finalization.

## 4. Strategy and risk logic preservation

Verified by diff and inspection:

- `IsSwingHigh`, `IsSwingLow`, `GetPivots`, `GetLatestPivot`, `H1Bias`, `H1BiasAt`, `NormalizeToTick`, `NormalizeVolumeDown`, `EffectiveRiskPercent`, `EffectiveATRBuffer`, `EffectiveSpreadLimit`, `EffectiveDeviation`, `RiskAllowed`, `TradingConditions`, and daily baseline logic are unchanged.
- `ProcessClosedM15At()` strategy conditions are unchanged. The only edits in that function reset the new expected-execution fields to zero when a new sweep or MSS signal is created.
- `PrepareAndSendOrder()` entry/SL/TP/ATR/risk/volume calculations are unchanged. The only edits persist the already-computed volume/SL/TP before send.
- All existing input names and default values are unchanged. No input was added or removed in this step.
- No indicator, trading agent, or new entry filter was added.
- Template order comments remain `PS<signal_time>`.

## 5. MetaEditor compilation result

Command run on the final source:

```
MetaEditor64.exe /compile:PA_Sweep_v1.mq5 /log:compile_r1_r8.log
```

Exact result line:

```
Result: 0 errors, 0 warnings, 4927 msec elapsed, cpu='X64 Regular'
```

`PA_Sweep_v1.ex5` was generated by this compile in the workspace.

## 6. Test matrix

No interactive MetaTrader terminal, demo account, or broker session was available. Runtime scenarios were not executed. Static implementation checks are shown as evidence only, not as runtime tests. The runtime status column uses only PASS, FAIL, or NOT TESTED.

| Test | Runtime status | Static evidence / expected behavior |
|---|---|---|
| Heartbeat write failure | **NOT TESTED** | R1: `HeartbeatInstanceLock()` logs `CRITICAL`, closes handle, sets `instance_lock_held=false` and `persistence_ready=false`. Trading stops. |
| Timer initialization failure | **NOT TESTED** | R2: `OnInit()` checks `EventSetTimer()`; on false releases lock/handle and returns `INIT_FAILED`. |
| Missing state slots with previous evidence | **NOT TESTED** | R3: `LoadSetupState()` returns `STATE_LOAD_CORRUPT` if `H`, legacy, partial slot, or recovery keys exist; `OnInit()` sets `CORRUPT_STATE` lock and fails init. |
| Manual recovery followed by terminal restart | **NOT TESTED** | R4: recovery archives state, invalidates both slots, writes generation `max valid + 1`, verifies other slot generation is lower. Restart loads highest valid generation. |
| Invalid boolean values (0.5, 2) | **NOT TESTED** | R5: `ReadStateSlot()` rejects `a`/`m` unless exactly `0.0` or `1.0`. |
| Magic-number change with existing state | **NOT TESTED** | R6: `CollectForeignMagicEvidence()` finds other-magic keys under same account/server/symbol; sets `MAGIC_NAMESPACE` lock and returns `INIT_FAILED`. |
| Archive write failure | **NOT TESTED** | R7: `ArchiveCurrentState()` / `ArchiveForeignMagicState()` return false on open/write failure; `OnInit()` keeps recovery lock and returns `INIT_FAILED` before state changes. |
| Partial fills | **NOT TESTED** | R8: `ReconcilePendingOrder()` verifies filled volume, remaining active order, position, symbol, magic, direction, SL, TP; returns `RECONCILE_PENDING` until terminal and verified. |
| Placed orders | **NOT TESTED** | R8: active order with zero fill returns `RECONCILE_PENDING`; order levels/side/volume are verified; no retry is sent. |
| Full fills | **NOT TESTED** | R8: `DONE` persists `EXEC_UNCERTAIN`; reconciliation verifies position/order/deal volume and SL/TP before finalizing. |
| Unresolved broker execution | **NOT TESTED** | R8/H2: no retry; uncertain state reconciles until deadline, then sets `UNRESOLVED_EXECUTION` lock. |
| Restart during uncertain execution | **NOT TESTED** | Restored `SUBMITTING` becomes `UNCERTAIN`; expected SL/TP/volume restore when present; reconciliation continues without resend. |
| MetaEditor compile | **PASS** | 0 errors, 0 warnings, 4927 msec. |
| Strategy and risk logic unchanged | **PASS (static diff)** | Diff changed only reliability/state/execution-verification code and zeroing of new expected-execution fields. |

## 7. Remaining risks

1. **R9 remains:** the single-instance lease uses `TimeLocal()`. A system clock jump can affect stale/live lease detection.
2. **R10 remains:** `PrepareAndSendOrder()` returns true for any request path; some local `CTrade` failures may require reconciliation/manual recovery.
3. **R11 remains:** `ProcessClosedM15At()` still returns false for both history failure and state-save failure.
4. **Runtime proof absent:** multi-instance file locking, timer failure, archiving, partial fills, placed orders, and restart behavior need demo verification on the target terminal/broker build.
5. **Broker history/comment dependency:** reconciliation still depends on broker-retained comment `PS<signal_time>` and/or saved order ticket. Comment rewriting/truncation can force manual recovery.
6. **Local-only lock:** the common-folder lock does not cover another computer trading the same account/symbol/magic.
7. **Partial-fill edge:** if broker order state/volume is not visible before the execution deadline, the signal becomes `UNRESOLVED_EXECUTION` and requires manual recovery. This is fail-closed by design.
8. **Cross-magic recovery:** manual `MAGIC_NAMESPACE` recovery deletes archived foreign-magic state keys after archiving. The operator must use the correct lock ID and confirm the archive file exists.
9. **No duplicate-order guarantee:** no claim is made that duplicate orders are impossible. Broker-side uncertainty is handled by no-retry and fail-closed recovery lock, but it is not runtime-proven.
10. **Live trading:** remains disabled by default (`InpEnableTrading=false`).

## 8. Demo testing plan

Use a demo account only, with `InpEnableTrading=false` for setup steps and small risk/volume only after the test plan is approved.

1. **Compile/deploy:** place the final `.mq5` and rebuilt `.ex5` in `MQL5/Experts`, compile in MetaEditor, confirm 0 errors/0 warnings. Record terminal build and broker server.
2. **Single-instance tests:** start EA on two charts with same login/server/symbol/magic. Confirm second fails init with lock rejection. Test simultaneous start, release on stop, abrupt process kill, and restart after the 15-second lease. Check lock file contents in the common `Files` folder.
3. **Heartbeat fail-closed (R1):** make the lock file/lease unwritable (for example hold it read-only from another process if possible, or simulate write failure in a controlled test build if allowed). Confirm log `CRITICAL`, trading stops, and no new orders are sent.
4. **Timer failure (R2):** verify via controlled test/instrumentation that `EventSetTimer` failure logs error, releases lock, and returns init failure. Do not use a production build change for this unless approved separately.
5. **Missing slots with evidence (R3):** create normal state, stop EA, delete both slot `V` keys while keeping `H` (or other slot fields/recovery keys) in Global Variables. Start EA. Confirm `CORRUPT_STATE` lock, `INIT_FAILED`, and no slot writes.
6. **Manual recovery + restart (R4):** set `InpManualRecoveryId` to logged ID, reload. Confirm archive file exists in common `Files`, both slots invalidated, clean snapshot created at generation above prior valid generation. Remove input ID after recovery. Restart and confirm recovered slot is selected (check logged generation and cursor). Also leave a higher-generation valid slot in the other slot before recovery to verify selection.
7. **Invalid booleans (R5):** set slot `A0` or `M0` to `0.5` and to `2`. Start EA. Confirm state is rejected as corrupt and `CORRUPT_STATE` recovery lock is set.
8. **Magic change (R6):** create valid state or recovery lock under magic A, stop EA, change `InpMagic` to B, start EA. Confirm `MAGIC_NAMESPACE` lock and `INIT_FAILED`; verify no clean namespace starts. Test manual recovery with lock ID: confirm foreign keys archived then removed, and clean/current namespace starts.
9. **Archive write failure (R7):** make common `Files` folder unwritable or pre-create a directory with the expected archive file name so `FileOpen` fails. Trigger manual recovery. Confirm recovery stops, lock stays, and state slots are unchanged.
10. **Partial fills (R8):** on demo with very small volume and an illiquid/limited-liquidity symbol or simulated partial-fill condition, place a signal and confirm `DONE_PARTIAL` does not finalize. Check logs for filled/remaining volumes and SL/TP verification; confirm no resend. Verify finalization only after remaining order fills/cancels and verification succeeds.
11. **Placed orders (R8):** test with an order that stays placed (market closed, delayed execution, or pending state per broker). Confirm `PLACED` enters `EXEC_UNCERTAIN`, verifies active order symbol/magic/type/volume/SL/TP, stays pending while unfilled, and finalizes only after fill or rejected/canceled zero fill.
12. **Full fill (R8):** normal market fill. Confirm position, volume, SL, TP, symbol, magic, and direction are verified before finalization.
13. **Unresolved execution and restart:** simulate timeout/disconnect during send. Confirm `EXEC_UNCERTAIN`, no retry, reconciliation attempts, and `UNRESOLVED_EXECUTION` lock at deadline if unresolved. Kill terminal during `SUBMITTING`/`UNCERTAIN`, restart, and confirm restored as `UNCERTAIN` with reconciliation and no resend.
14. **Daily/drawdown/risk regression:** compare normal signals and sizing against the prior build on the same demo data. Confirm strategy/risk outputs match; strategy parameters must not change.
15. **Record results:** fill the runtime status column with PASS/FAIL/NOT TESTED and attach terminal logs and archive files. Do not start live trading until all critical scenarios pass and are reviewed.

## 9. Stop condition

R1–R8 implementation is complete. R9, R10, and R11 were not implemented. Phase 2 and the Multi-Agent Trading System were not started. No live trades were placed. Wait for approval before any additional modifications.
