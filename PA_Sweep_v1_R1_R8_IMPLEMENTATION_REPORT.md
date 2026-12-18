# PA-Sweep v1 — R1–R8 Implementation Report

Date: 2026-12-18

Starting source commit (repository `main`): `b1b607cfedd013dd6b7c8531c93d2215a4a155f8` (source blob `514963c858672eac6f4a2876985c864cb55cc2ee`, SHA-256 `0eee7a96ebf9f26ab15d833f7f18e3ef3c16ac54f1f087cd3c0f8aa2123232ab`).
R1–R8 implementation commit: `6c4fe42adfccea6aee9797a4f4180dc5da953ed8` (source blob `ca6322e879c1de53c06ebb3ab75c08044f26f04e`, SHA-256 `74d7bcb068489ed16afa4941e243089fabcd3daaa76de73ede0bce608b2e8390`, 89,560 bytes, 1,521 lines). Correction base `main`: `41ef2a21e0937c574edda810d83d538200fd1d68`.

Final source after FIX-1 to FIX-6: `PA_Sweep_v1.mq5`, 94,789 bytes, 1,587 lines.
Final source SHA-256: `c231ac52f118196908ec4e65228b3dbe7a63285880857f0010113aa4259cdc30`.
Final Git blob SHA: `33191c0f2ada8ea239f96f5292c4d626dd4823d1`.
Final source commit: `fc1c0ee79af1c00d316211d5c3500519d1fdfcd3`.

Recoverable local backup made before edits: `PA_Sweep_v1_phase1_backup.mq5`, SHA-256 `0eee7a96ebf9f26ab15d833f7f18e3ef3c16ac54f1f087cd3c0f8aa2123232ab`. It is not committed.

## 1. Summary of R1–R8 fixes

| ID | Fix implemented |
|---|---|
| R1 | `HeartbeatInstanceLock()` now fails closed. If the lock record cannot be parsed, ownership/active status does not match, or `WriteLockRecord()` fails, the lock handle is closed, `instance_lock_held=false`, and `persistence_ready=false`. `OnTick()` and `OnTimer()` then stop trading and reconciliation for this session. |
| R2 | `OnInit()` checks `EventSetTimer(INSTANCE_HEARTBEAT_SECONDS)`. If it returns false, the EA logs an error, releases the ATR handle and single-instance lock, and returns `INIT_FAILED`. |
| R3 | `LoadSetupState()` returns `STATE_LOAD_CORRUPT` when state slots are missing or invalid but prior evidence exists. `HasPriorStateEvidence()` checks peak-equity key `H`, the legacy key, partial slot fields, and recovery-lock keys. `OnInit()` sets `CORRUPT_STATE` recovery lock and returns `INIT_FAILED`; no fresh snapshot is created silently. |
| R4 | `SaveSetupState()` computes the next generation above the maximum valid generation found in both slots (`MaxValidSlotGeneration()`). Manual `CORRUPT_STATE` recovery archives evidence, captures both pre-recovery slot validity/generation values before invalidation, invalidates both slot markers, writes a clean snapshot strictly above every valid pre-recovery generation, and checks the restart selection rule selects the recovered slot. FIX-5 removed the check of an already-invalidated other slot. |
| R5 | `ReadStateSlot()` requires `a` and `m` to be exactly `0.0` or `1.0`. Values such as `0.5` or `2` invalidate the snapshot. Derived checks use `==1.0` instead of `>0.5`. |
| R6 | `CollectForeignMagicEvidence()` scans Global Variables under the same account/server/symbol base prefix for keys belonging to another magic. If found without matching manual recovery, `OnInit()` sets a persistent `MAGIC_NAMESPACE` recovery lock (reason `3`) and returns `INIT_FAILED`. FIX-1/FIX-2 manual recovery snapshots exact foreign keys/values, archives and verifies them, deletes only exact verified keys, and continues in one operation. Only during authorized `MAGIC_NAMESPACE` recovery, `LoadSetupState()` ignores current recovery-lock keys as prior evidence; `H`, legacy, and slot evidence checks remain active. |
| R7 | `ArchiveCurrentState()` writes both state slots, peak equity `H`, and recovery-lock keys to a binary UTF-8 file in the terminal common `Files` folder before any manual recovery write. `ArchiveForeignMagicState()` archives every key in the foreign snapshot. FIX-2 `WriteVerifiedArchive()` checks byte count, calls `FileFlush()` (void), closes, reopens, checks `FileSize()`, reads back all bytes and compares exact content. Archive filenames include tick count and `FILE_COMMON` existence suffix. If any step fails, nothing is deleted, the recovery lock is kept, and `INIT_FAILED` is returned. |
| R8 | `PrepareAndSendOrder()` stores requested volume, SL, and TP in new optional slot fields `X`, `K`, `J`. Accepted responses (`DONE`, `DONE_PARTIAL`, `PLACED`) no longer finalize immediately; they persist `EXEC_UNCERTAIN` and run `ProcessUncertainExecution()`. `ReconcilePendingOrder()` verifies symbol, magic, direction, actual filled volume, remaining volume, position, and SL/TP from the position, active order, deals, and history order before confirming. FIX-3 keeps pending when history is `ORDER_STATE_PARTIAL` or pending, even for old snapshots and even if a position exists and no active order is visible. FIX-4 reports remaining volume from active order or `hist_remaining` with source label and cross-checks requested volume when known. No automatic retry is sent. |

R9 (`TimeLocal()` lease clock), R10 (local `CTrade` rejection handling), and R11 (history failure vs state-save failure) were not changed.

## 2. Files modified

| File | Change |
|---|---|
| `PA_Sweep_v1.mq5` | Implemented R1–R8. |
| `PA_Sweep_v1_CHANGELOG.md` | Added R1–R8 release section. |
| `PA_Sweep_v1_RELIABILITY_PHASE1_TEST_REPORT.md` | Added R1–R8 implementation matrix and updated results. |
| `PA_Sweep_v1_R1_R8_IMPLEMENTATION_REPORT.md` | This report; updated for FIX-1 to FIX-6 and the actual `PrepareAndSendOrder()` diff. |
| `PA_Sweep_v1_AUDIT_CORRECTIONS_REPORT.md` | New correction report for FIX-1 to FIX-6. |
| `PA_Sweep_v1.ex5` | Rebuilt locally with MetaEditor from the final correction source (154,550 bytes, SHA-256 `0c3c0e540e8076224d149a4033a1f265d774e8c7f2f411bbdbde5e5ec0c5a762`). The repository `.ex5` was not updated in this correction. |

## 3. Source diff summary

Diff against `PA_Sweep_v1_phase1_backup.mq5`:

- Added `expected_volume`, `expected_sl`, `expected_tp` to `SetupState`.
- Added recovery reason `RECOVERY_REASON_MAGIC_NAMESPACE=3`.
- `ReadStateSlot()`: strict boolean check for `a`/`m`; optional `X`/`K`/`J` validation; optional `load_into_globals` parameter.
- Added `MaxValidSlotGeneration()`, `HasAnyStateSlotField()`, `HasPriorStateEvidence()`.
- `SaveSetupState()`: generation above all valid slots; writes `X`,`K`,`J`.
- `LoadSetupState()`: R3 missing-slot-with-evidence handling.
- `ReadRecoveryLock()` / `RecoveryReasonName()`: accept and name reason `3`.
- Added archiving and cross-magic helpers: `StateBasePrefix`, `ArchiveFileName`, `WriteVerifiedArchive`, `ArchiveCurrentState`, `CollectForeignMagicEvidence`, `SnapshotForeignMagicState`, `ArchiveForeignMagicState`, `DeleteArchivedForeignMagicState`, `InvalidateAllStateSlots`. FIX-2 removed `WriteArchiveLine` and the re-enumerating `DeleteForeignMagicState`.
- `HasPriorStateEvidence()` / `LoadSetupState()`: optional `ignore_recovery_lock_evidence` used only during authorized manual `MAGIC_NAMESPACE` recovery (FIX-1); `H`, legacy, and slot evidence checks remain active.
- `HeartbeatInstanceLock()`: fail-closed on parse/ownership/write failure.
- `OnInit()`: timer check; archive before manual recovery; R6 detection; FIX-2 exact snapshot/archive/delete; R4/FIX-5 pre-recovery generation capture, invalidation and selection-rule verification; FIX-1 MAGIC_NAMESPACE one-pass manual recovery.
- `PrepareAndSendOrder()`: persists the three already-computed expected-execution fields before send (`setup.expected_volume=volume`, `setup.expected_sl=sl`, `setup.expected_tp=tp` at lines 595–597).
- `FinalizePendingSignal()` and setup creation/cleanup: clear expected execution fields.
- Added `PriceMatches`, `VolumeMatches`, order/position/deal direction helpers, `VerifySlTp`, `ProcessUncertainExecution`.
- `ReconcilePendingOrder()`: full verification of position, active order, deals, and history order; FIX-3 unresolved history `ORDER_STATE_PARTIAL`/pending handling; FIX-4 active-vs-history remaining volume source and expected-volume cross-checks; no immediate finalize.
- `ManagePendingExecution()`: accepted retcodes go to persisted `EXEC_UNCERTAIN` verification instead of immediate finalization.

## 4. Strategy and risk logic preservation

Verified by diff and inspection:

- `IsSwingHigh`, `IsSwingLow`, `GetPivots`, `GetLatestPivot`, `H1Bias`, `H1BiasAt`, `NormalizeToTick`, `NormalizeVolumeDown`, `EffectiveRiskPercent`, `EffectiveATRBuffer`, `EffectiveSpreadLimit`, `EffectiveDeviation`, `RiskAllowed`, `TradingConditions`, and daily baseline logic are unchanged.
- `ProcessClosedM15At()` strategy conditions are unchanged. The only edits in that function reset the new expected-execution fields to zero when a new sweep or MSS signal is created.
- `PrepareAndSendOrder()` entry/SL/TP/ATR/risk/volume calculations are unchanged. The actual diff adds three assignments before send at lines 595–597: `setup.expected_volume=volume; setup.expected_sl=sl; setup.expected_tp=tp;`. The earlier statement that the function had no differences was incorrect and is corrected here (FIX-6).
- All existing input names and default values are unchanged. No input was added or removed in this step.
- No indicator, trading agent, or new entry filter was added.
- Template order comments remain `PS<signal_time>`.

## 5. MetaEditor compilation result

Command run on the final correction source:

```
MetaEditor64.exe /compile:PA_Sweep_v1.mq5 /log:compile_fix.log
```

Exact result line:

```
Result: 0 errors, 0 warnings, 6396 msec elapsed, cpu='X64 Regular'
```

`PA_Sweep_v1.ex5` was generated by this compile in the workspace: 154,550 bytes, SHA-256 `0c3c0e540e8076224d149a4033a1f265d774e8c7f2f411bbdbde5e5ec0c5a762`. Earlier R1–R8 compile result was `0 errors, 0 warnings, 4927 msec` for source SHA-256 `74d7bcb0...`.

## 6. Test matrix

No interactive MetaTrader terminal, demo account, or broker session was available. Runtime scenarios were not executed. Static implementation checks are shown as evidence only, not as runtime tests. The runtime status column uses only PASS, FAIL, or NOT TESTED.

| Test | Runtime status | Static evidence / expected behavior |
|---|---|---|
| Heartbeat write failure | **NOT TESTED** | R1: `HeartbeatInstanceLock()` logs `CRITICAL`, closes handle, sets `instance_lock_held=false` and `persistence_ready=false`. Trading stops. |
| Timer initialization failure | **NOT TESTED** | R2: `OnInit()` checks `EventSetTimer()`; on false releases lock/handle and returns `INIT_FAILED`. |
| Missing state slots with previous evidence | **NOT TESTED** | R3: `LoadSetupState()` returns `STATE_LOAD_CORRUPT` if `H`, legacy, partial slot, or recovery keys exist; `OnInit()` sets `CORRUPT_STATE` lock and fails init. |
| Manual recovery followed by terminal restart | **NOT TESTED** | R4/FIX-5: recovery archives state, captures both pre-recovery valid generations, invalidates slots, writes a generation strictly above every valid pre-recovery generation, and verifies the restart selection rule selects the recovered slot. |
| Invalid boolean values (0.5, 2) | **NOT TESTED** | R5: `ReadStateSlot()` rejects `a`/`m` unless exactly `0.0` or `1.0`. |
| Magic-number change with existing state | **NOT TESTED** | R6/FIX-1: other-magic evidence sets `MAGIC_NAMESPACE` lock and fails init; authorized manual recovery archives/verifies exact snapshot, deletes only those keys, and continues in one operation without weakening `H`/legacy/slot checks. |
| Archive write failure | **NOT TESTED** | R7/FIX-2: snapshot, byte-count check, `FileFlush()` call, close/reopen, `FileSize()`, read-back byte and content compare; nothing deleted and lock kept on failure. |
| Partial fills | **NOT TESTED** | R8/FIX-3: verifies filled volume, remaining order, position, symbol, magic, direction, SL/TP; `ORDER_STATE_PARTIAL`/pending history stays `RECONCILE_PENDING`; old snapshots without expected volume are not confirmed from position-only. |
| Placed orders | **NOT TESTED** | R8/FIX-4: active order with zero fill returns `RECONCILE_PENDING`; order fields are verified; remaining volume logs active or history source and cross-checks requested volume when known; no retry is sent. |
| History-only pending remaining volume | **NOT TESTED** | FIX-4: uses `hist_remaining` when no active order exists, labels source `history order`, and cross-checks requested volume when available. |
| Full fills | **NOT TESTED** | R8: `DONE` persists `EXEC_UNCERTAIN`; reconciliation verifies position/order/deal volume and SL/TP before finalizing. |
| Unresolved broker execution | **NOT TESTED** | R8/H2: no retry; uncertain state reconciles until deadline, then sets `UNRESOLVED_EXECUTION` lock. |
| Restart during uncertain execution | **NOT TESTED** | Restored `SUBMITTING` becomes `UNCERTAIN`; expected SL/TP/volume restore when present; reconciliation continues without resend. |
| MetaEditor compile | **PASS** | Final correction source: 0 errors, 0 warnings, 6396 msec. |
| Strategy and risk logic unchanged | **PASS (static diff)** | Diff changed only state loading, reconciliation reporting/verification, archive helpers, recovery initialization, and the three expected-execution assignments/new-field resets. |
| Committed source matches compiled source | **PASS** | Remote source SHA-256 `c231ac52...` and blob `33191c0f...` match local compiled source (94,789 bytes). |

## 7. Remaining risks

1. **R9 remains:** the single-instance lease uses `TimeLocal()`. A system clock jump can affect stale/live lease detection.
2. **R10 remains:** `PrepareAndSendOrder()` returns true for any request path; some local `CTrade` failures may require reconciliation/manual recovery.
3. **R11 remains:** `ProcessClosedM15At()` still returns false for both history failure and state-save failure.
4. **Runtime proof absent:** multi-instance file locking, timer failure, archiving, partial fills, placed orders, and restart behavior need demo verification on the target terminal/broker build.
5. **Broker history/comment dependency:** reconciliation still depends on broker-retained comment `PS<signal_time>` and/or saved order ticket. Comment rewriting/truncation can force manual recovery.
6. **Local-only lock:** the common-folder lock does not cover another computer trading the same account/symbol/magic.
7. **Partial-fill edge:** if broker order state/volume is not visible before the execution deadline, the signal becomes `UNRESOLVED_EXECUTION` and requires manual recovery. This is fail-closed by design.
8. **Cross-magic recovery:** manual `MAGIC_NAMESPACE` recovery deletes only exact snapshotted foreign keys after verified archive verification, then checks for remaining foreign keys and keeps the lock if any remain. Runtime archive/filesystem behavior on the target terminal is **NOT TESTED**; the operator must use the correct lock ID and confirm the archive file exists.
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
8. **Magic change and one-pass recovery (R6/FIX-1):** create valid state or recovery lock under magic A, stop EA, change `InpMagic` to B, start EA. Confirm `MAGIC_NAMESPACE` lock and `INIT_FAILED`; verify no clean namespace starts. Test manual recovery with lock ID: confirm exact foreign keys/values archived and verified, foreign keys removed, clean namespace created and lock cleared in one recovery; restart normally and confirm no old lock returns. Also verify a current-magic `H`/partial slot still blocks with corruption handling.
9. **Archive failure and retry names (R7/FIX-2):** make common `Files` folder unwritable, or interrupt/prevent archive reopen/read-back in a controlled test, and trigger manual recovery. Confirm recovery stops, lock stays, no foreign keys are deleted, and state slots are unchanged. Repeat recovery twice in the same second and confirm archive filenames are distinct and earlier archive is untouched. If a foreign key changes after snapshot, confirm deletion aborts and lock stays.
10. **Partial fills and old snapshots (R8/FIX-3):** on demo with very small volume and an illiquid/limited-liquidity symbol or simulated partial-fill condition, place a signal and confirm `DONE_PARTIAL` does not finalize. Check logs for filled/remaining volumes and SL/TP verification; confirm no resend. Test an old snapshot without `X/K/J` where history stays `ORDER_STATE_PARTIAL` and no active order is visible: confirm reconciliation stays pending, never confirms from position-only, and never resends. Verify finalization only after remaining order fills/cancels and verification succeeds.
11. **Placed orders and remaining-volume log (R8/FIX-4):** test with an order that stays placed (market closed, delayed execution, or pending state per broker). Confirm `PLACED` enters `EXEC_UNCERTAIN`, verifies active order symbol/magic/type/volume/SL/TP, stays pending while unfilled, and finalizes only after fill or rejected/canceled zero fill. Check history-only pending logs show nonzero `hist_remaining` with `history order` source and cross-check expected volume when present.
12. **Full fill (R8):** normal market fill. Confirm position, volume, SL, TP, symbol, magic, and direction are verified before finalization.
13. **Unresolved execution and restart:** simulate timeout/disconnect during send. Confirm `EXEC_UNCERTAIN`, no retry, reconciliation attempts, and `UNRESOLVED_EXECUTION` lock at deadline if unresolved. Kill terminal during `SUBMITTING`/`UNCERTAIN`, restart, and confirm restored as `UNCERTAIN` with reconciliation and no resend.
14. **Daily/drawdown/risk regression:** compare normal signals and sizing against the prior build on the same demo data. Confirm strategy/risk outputs match; strategy parameters must not change.
15. **Record results:** fill the runtime status column with PASS/FAIL/NOT TESTED and attach terminal logs and archive files. Do not start live trading until all critical scenarios pass and are reviewed.

## 9. Stop condition

R1–R8 implementation and the six audit corrections FIX-1 to FIX-6 are complete. R9, R10, and R11 were not implemented. Phase 2 and the Multi-Agent Trading System were not started. No live trades were placed. Wait for a new independent review and explicit approval before any additional modifications.
