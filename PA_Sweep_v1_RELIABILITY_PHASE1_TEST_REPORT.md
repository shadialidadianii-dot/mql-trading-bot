# PA-Sweep v1 — Reliability Phase 1 Test Report

Date: 2026-12-18
Initial Phase 1 source reviewed: `PA_Sweep_v1.mq5` (1,094 lines, 65,267 bytes), SHA-256 `0eee7a96ebf9f26ab15d833f7f18e3ef3c16ac54f1f087cd3c0f8aa2123232ab`.
Latest correction source reviewed: `PA_Sweep_v1.mq5` (1,587 lines, 94,789 bytes), SHA-256 `c231ac52f118196908ec4e65228b3dbe7a63285880857f0010113aa4259cdc30`.
Latest source commit: `fc1c0ee79af1c00d316211d5c3500519d1fdfcd3`.

## 1. Build result

| Check | Result | Detail |
|---|---|---|
| MetaEditor compile | **PASS** | MetaEditor64 build on the local MetaTrader 5 install: `Result: 0 errors, 0 warnings, 2435 msec elapsed, cpu='X64 Regular'` |
| Warning count | **PASS** | 0 warnings |

## 2. Static review

| Check | Result | Detail |
|---|---|---|
| Strategy functions unchanged | **PASS** | `ProcessClosedM15At()` strategy conditions are unchanged; only new expected-execution fields are reset on new/cleared setups. `PrepareAndSendOrder()` entry/SL/TP/ATR/risk/volume calculations are unchanged; the diff adds three expected-execution assignments before send (lines 595–597: `setup.expected_volume=volume; setup.expected_sl=sl; setup.expected_tp=tp;`). `IsSwingHigh/Low`, `GetPivots`, `GetLatestPivot`, `H1Bias`, `H1BiasAt`, `NormalizeToTick`, `NormalizeVolumeDown` were not edited. |
| Risk inputs unchanged | **PASS** | `InpRiskPercent=0.25`, `InpXAU/BTC_RiskPercent=0.25`, `InpRewardRisk=1.5`, `InpMaxDailyLossPercent=1.0`, `InpMaxDrawdownPercent=10.0`, `InpSetupExpiryBars=12`, `InpSwingStrength=3`, ATR inputs, and `InpEnableTrading=false` are unchanged. Only `InpManualRecoveryId=0` was added. |
| Snapshot format compatibility | **PASS** | Slot fields and names (`V,G,A..R`) and execution-state values 0–3 are unchanged. Validation now uses absolute bounds instead of current input values. |
| H1 lock release ownership check | **PASS (static)** | `ReleaseInstanceLock()` and `HeartbeatInstanceLock()` compare stored owner token before writing. |
| H1 tester behavior | **PASS (static)** | File lock skipped in Strategy Tester/optimization and logged. |
| H2 no automatic retry after send | **PASS (static)** | In `ManagePendingExecution()`, `EXEC_SUBMITTING`/`EXEC_UNCERTAIN` can only call `ReconcilePendingOrder()` and finalize. The only path back to sending is the `!request_made` branch, which runs only when `PrepareAndSendOrder()` returns before calling `trade.Buy/Sell`. |
| H2 strong identifiers only | **PASS (static)** | Matches are limited to exact signal comment or saved ticket with symbol+magic check. No time-based deal matching remains. |
| H2 transitions persisted first | **PASS (static)** | `READY` attempt state, `SUBMITTING` pre-send state, `UNCERTAIN` response state, finalization, and recovery lock are written and flushed before subsequent actions. |
| H3 corrupt state not reset | **PASS (static)** | `STATE_LOAD_CORRUPT` sets `CORRUPT_STATE` recovery lock and returns `INIT_FAILED` before any state-slot write. |
| H3 input change safety | **PASS (static)** | `ReadStateSlot()` no longer compares stored age/attempts with current input values. |
| H3 evidence preservation | **PASS (static)** | State slot global variables are not written on corrupt detection; only recovery-lock keys are added. |

## 3. Runtime and scenario tests

No interactive terminal/broker session was available in this environment. None of these scenarios were executed. They are **NOT TESTED**. Static reasoning is listed only to show what the code intends.

| # | Test | Result | Static expectation / procedure |
|---|---|---|---|
| 1 | Multiple EA instances on same symbol and account | **NOT TESTED** | Start EA on two charts with same login/server/symbol/magic. Expected: first acquires lock; second fails `OnInit` and logs `REJECTED`. |
| 2 | Simultaneous startup | **NOT TESTED** | Start both charts at the same time. Expected: exclusive file open allows only one; the other logs rejection. Needs verification on target terminal build. |
| 3 | Simultaneous shutdown | **NOT TESTED** | Stop both instances while one holds lock. Expected: only owner writes `RELEASED`; non-owner never modifies record. |
| 4 | Unexpected termination / stale lock recovery | **NOT TESTED** | Kill terminal process holding lock, then restart after lease expiry (>15 s). Expected: stale record logged and taken over. Immediate restart within lease is rejected by design. |
| 5 | Cross-terminal single-instance | **NOT TESTED** | Start EA in two terminals on same PC. Expected: both use the common folder lock file; one is rejected. Different PCs are not covered by a local file lock. |
| 6 | Order-send timeout | **NOT TESTED** | Simulate `TRADE_RETCODE_TIMEOUT`. Expected: state becomes `UNCERTAIN`, saved; no retry; reconciliation by comment/ticket; lock if unresolved at deadline. |
| 7 | Delayed broker response | **NOT TESTED** | Broker acknowledges only later. Expected: no resend; confirmation only if history/position matches signal identity. |
| 8 | Disconnection during send | **NOT TESTED** | Disconnect network around order send. Expected: same as timeout; manual recovery if unconfirmed. |
| 9 | Terminal restart during uncertain execution | **NOT TESTED** | Kill terminal after save of `EXEC_SUBMITTING` or `EXEC_UNCERTAIN`. Expected: restored as `UNCERTAIN`, reconciled by comment/ticket, no automatic retry. |
| 10 | Corrupted persistence slots | **NOT TESTED** | Corrupt both `...V0`/`...V1` slot values (or set age out of numeric range). Expected: `CORRUPT_STATE` lock set, `INIT_FAILED`, slots unchanged in terminal global variables. |
| 11 | Manual recovery after corrupt state | **NOT TESTED** | Set `InpManualRecoveryId` to logged lock ID, reload. Expected: clean snapshot with cursor = latest closed M15; lock cleared; input reset to 0 advised. |
| 12 | Manual recovery after unresolved execution | **NOT TESTED** | Set `InpManualRecoveryId` to logged lock ID, reload. Expected: pending signal finalized, no retry, lock cleared. |
| 13 | Recovery lock with wrong/missing ID | **NOT TESTED** | Reload without ID or with wrong ID. Expected: `INIT_FAILED`, lock retained, no state writes. |
| 14 | Restart with input changes | **NOT TESTED** | Change expiry/attempt inputs while state has pending/uncertain signal. Expected: snapshot still validates and execution knowledge is preserved. |
| 15 | Duplicate-order prevention | **NOT TESTED** | Run all timeout/restart scenarios with live or simulated broker. No claim of "impossible" is made. Broker-side uncertainty is handled by fail-closed lock, but this must be proven on the target broker. |

## 4. Known limitations and remaining risks

1. **Cross-PC protection is absent.** The lock is a local file in the terminal common folder. A second computer trading the same account/symbol/magic is not blocked by the lock. Existing position blocking still applies once a position is visible, but simultaneous orders from two computers cannot be prevented by a local lock.
2. **File-lock semantics need runtime proof.** The design relies on MQL5/Windows enforcing exclusive open when share flags are absent, plus the lease check. Both mechanisms are implemented, but simultaneous-start behavior must be tested on the target terminal build.
3. **Crash restart delay.** After a hard process kill with no `OnDeinit`, the previous record can keep its lease for up to 15 seconds. A restart within that window is rejected. Wait for lease expiry and reload.
4. **Broker history visibility.** If an order fills but the deal/order is never visible with matching comment or saved ticket (for example, broker rewrites comments and the process crashed before capturing the ticket), reconciliation stays UNCERTAIN and requires manual recovery. This is intentional fail-closed behavior.
5. **Comment dependency.** After a crash before any response, identity depends on the exact broker-retained order comment. Comment rewriting or truncation can force manual recovery.
6. **Positions/daily/peak keys tied to terminal.** Recovery evidence and locks live in terminal global variables. Running the EA on a different terminal installation does not see the same lock/state.
7. **Strategy Tester lock skipped.** The file lock is intentionally disabled in tester/optimization. Multi-instance testing must be done on live/demo charts.
8. **Existing compile artifact is stale.** The repository `PA_Sweep_v1.ex5` was not rebuilt by this change. Rebuild in MetaEditor from the new `.mq5` before use.
9. **Earlier audit items remain open** (not in Phase 1 scope): partial-fill verification, post-fill SL/TP/volume check, commission default 0.0, per-bar observation logs, peak sampling only on M15 bars / attempts, daily baseline set at first evaluation after day rollover, and recovery-skip logging.
10. **No profitability or Strategy Tester claim.** Compilation does not test trading behavior.

## 5. Repository integration and independent review (2026-12-18)

- Committed source: `PA_Sweep_v1.mq5` on `main`, commit `ced080a58ec33ebfcfbb106d278a5fac63d0f2d0`.
- GitHub blob SHA `514963c858672eac6f4a2876985c864cb55cc2ee` matches the local compiled file. SHA-256 `0eee7a96ebf9f26ab15d833f7f18e3ef3c16ac54f1f087cd3c0f8aa2123232ab`.
- Temporary transfer files removed in commit `8bad61bffbbbb2553c87e523415531d42276dd4d`.
- MetaEditor compile of the committed source: **PASS**, `Result: 0 errors, 0 warnings, 2902 msec elapsed`.
- No source code was changed during this review step.

### Independent review findings

| ID | Area | Finding | Severity |
|---|---|---|---|
| R1 | H1 | `HeartbeatInstanceLock()` only logs a warning when `WriteLockRecord()` fails. The lease can expire while the instance still trades. It should fail closed. | High |
| R2 | H1 | `EventSetTimer()` return value is ignored. If the timer fails, heartbeat stops, the lease expires, and another instance can take over while this instance still trades. | High |
| R3 | H3 | If both state slots are absent but `StateKey("H")` or other prior state evidence exists, `LoadSetupState()` returns `STATE_LOAD_NONE` and `OnInit()` creates a fresh snapshot. This can silently erase in-flight knowledge. | High |
| R4 | H3 | Manual recovery resets `state_generation=0` and writes slot 0. If the other slot is still valid with a higher generation (for example, missing-cursor recovery), the next start selects the old slot and can loop back into recovery. | High |
| R5 | H3 | `ReadStateSlot()` accepts boolean flags `a` and `m` with values such as 0.5. It does not require exactly 0 or 1. | Medium |
| R6 | H3 | State, lock, and recovery keys include `InpMagic`. Changing `InpMagic` starts a new namespace and does not see the old pending/uncertain execution or recovery lock. | Medium |
| R7 | H3 | Manual recovery overwrites corrupt state slots without archiving them first. Evidence is not preserved after recovery. | Medium |
| R8 | H2 | `TRADE_RETCODE_DONE_PARTIAL` and `TRADE_RETCODE_PLACED` finalize the signal immediately. Filled volume, remaining order state, SL/TP, and position are not verified. | Medium |
| R9 | H1 | Lease uses `TimeLocal()`. A system clock jump can make a live lock look stale or a stale lock look active. | Medium |
| R10 | H2 | `PrepareAndSendOrder()` treats any `true` return as a broker request, including local `CTrade` failures. This is fail-closed but can require manual recovery for simple local rejections. | Low |
| R11 | H3 | `ProcessClosedM15At()` returns `false` for both history failure and state-save failure. `RecoverUnprocessedM15()` then discards an unconfirmed setup and resets the cursor. | Low |

### Updated test matrix

| Check | Result |
|---|---|
| Source uploaded to GitHub and hash matches local compiled file | **PASS** |
| Temporary files removed from repository | **PASS** |
| MetaEditor compile of committed source | **PASS** (0 errors, 0 warnings) |
| Strategy and risk inputs unchanged | **PASS** (no source edits in this step; prior diff) |
| H1 lock ownership check on release/heartbeat | **PASS (static)** |
| H1 heartbeat write failure fails closed | **FAIL** (R1) |
| H1 timer failure handled | **FAIL** (R2) |
| H1 simultaneous startup, stale lock, multi-terminal | **NOT TESTED** |
| H2 no automatic retry after send | **PASS (static)** |
| H2 strong identifier matching only | **PASS (static)** |
| H2 state transitions persisted before send | **PASS (static)** |
| H2 timeout, delayed response, disconnect, restart | **NOT TESTED** |
| H2 partial fill and post-fill verification | **FAIL** (R8) |
| H3 both slots corrupt -> recovery lock | **PASS (static)** |
| H3 missing slots with prior state evidence | **FAIL** (R3) |
| H3 manual recovery generation handling | **FAIL** (R4) |
| H3 strict boolean validation | **FAIL** (R5) |
| H3 input change safety for magic | **FAIL** (R6) |
| H3 evidence preservation on manual recovery | **FAIL** (R7) |
| H3 recovery lock persistence and manual authorization | **PASS (static)** |
| Runtime scenario tests | **NOT TESTED** |
| Duplicate-order proof | **NOT TESTED** |

## 6. Phase 2 prioritized roadmap

### P0 — fix before controlled demo testing

1. **R3:** Treat missing state slots with existing state evidence (`H`, legacy, or partial slot fields) as corrupt. Set `CORRUPT_STATE` recovery lock and fail closed.
2. **R4/R7:** On manual recovery, invalidate both slots and archive corrupt slot values before writing the clean snapshot. Set the new generation above any existing valid generation.
3. **R1/R2:** Make heartbeat write failure fail closed. Check `EventSetTimer()` result and fail initialization if the timer cannot start. Verify lock ownership before trading or use a shorter lease with an ownership check.
4. **R5:** Require `a` and `m` to be exactly 0 or 1 in `ReadStateSlot()`.
5. **R6:** Detect existing state or recovery keys for the same account/server/symbol under another magic and block or warn. Document that changing magic starts a new namespace.
6. **R8:** Verify partial fills and post-fill state: filled volume, remaining order, position, SL/TP, and magic. Do not finalize `DONE_PARTIAL`/`PLACED` without recording the fill state.

### P1 — before any live use

7. **R9:** Use a monotonic or server-based time source for the lease where possible, or document clock-jump risk.
8. **R10/R11:** Separate history failure from persistence failure. Review local `CTrade` rejection handling.
9. **Commission assumptions:** Keep `InpEstimatedCommissionPerLot=0.0` as a placeholder. Require broker cost configuration before testing.
10. **Logging:** Add per-bar observation logs and execution transition logs with signal time, ticket, retcode, and state.
11. **Recovery across restarts:** Add a documented recovery runbook and test corrupt slots, unresolved execution, and manual recovery on demo.
12. **Cross-terminal duplicate risk:** Local file lock does not cover two PCs. Add operational control or server-side idempotency check before live use.

### P2 — runtime proof on demo

13. Run multi-instance, simultaneous start/stop, timeout, disconnect, delayed response, terminal restart, corrupt slots, manual recovery, and duplicate-order tests on a demo account. Do not start live trading.
14. Do not start the Multi-Agent Trading System until Phase 1 fixes and demo tests are approved.

## 7. R1–R8 implementation review (2026-12-18)

Source: `PA_Sweep_v1.mq5`, 89,560 bytes, 1,521 lines.
Source SHA-256: `74d7bcb068489ed16afa4941e243089fabcd3daaa76de73ede0bce608b2e8390`.
Local Git blob SHA: `ca6322e879c1de53c06ebb3ab75c08044f26f04e`.
Backup before edits: `PA_Sweep_v1_phase1_backup.mq5` (SHA-256 `0eee7a96ebf9f26ab15d833f7f18e3ef3c16ac54f1f087cd3c0f8aa2123232ab`).

### Build

| Check | Result | Detail |
|---|---|---|
| MetaEditor compile | **PASS** | `Result: 0 errors, 0 warnings, 4927 msec elapsed, cpu='X64 Regular'` |
| Rebuilt `.ex5` | **PASS (local)** | `PA_Sweep_v1.ex5` generated locally by MetaEditor: 143,688 bytes, SHA-256 `f4295df45efaf2d6eee5c59da23f9266ac1e5e9842841bd2db47e93f9dc1534f` |
| Strategy and risk logic | **PASS (static diff)** | No strategy calculation changed; only reliability/state/execution-verification code and zeroing of new expected-execution fields changed. |

### Runtime test results (required list)

No interactive terminal, demo account, or broker session was available. All runtime tests are **NOT TESTED**. Static evidence is not a runtime result.

| Test | Status | Static evidence (not runtime) |
|---|---|---|
| Heartbeat write failure | **NOT TESTED** | R1 closes lock handle, sets `instance_lock_held=false` and `persistence_ready=false` on parse/ownership/write failure. |
| Timer initialization failure | **NOT TESTED** | R2 checks `EventSetTimer()` and returns `INIT_FAILED` after releasing lock and ATR handle. |
| Missing state slots with previous evidence | **NOT TESTED** | R3 returns `STATE_LOAD_CORRUPT` and sets `CORRUPT_STATE` lock when prior evidence exists. |
| Manual recovery followed by terminal restart | **NOT TESTED** | R4/FIX-5 archives, captures both pre-recovery valid generations, invalidates slots, writes generation strictly above every valid pre-recovery generation, and verifies the restart selection rule selects the recovered slot. |
| Invalid boolean values (0.5, 2) | **NOT TESTED** | R5 `ReadStateSlot()` requires exact `0.0` or `1.0` for `a` and `m`. |
| Magic-number changes with existing state | **NOT TESTED** | R6 sets `MAGIC_NAMESPACE` lock and fails init when other-magic keys exist. FIX-1 allows authorized manual recovery to archive, verify, delete exact snapshot keys, and continue in one operation without weakening `H`/legacy/slot evidence checks. |
| Archive write failure | **NOT TESTED** | FIX-2 checks byte count, calls `FileFlush()`, reopens, checks size and read-back content against snapshot, and deletes nothing on failure; archive filenames avoid same-second overwrite. |
| Partial fills | **NOT TESTED** | R8/FIX-3 verifies filled volume, remaining order, position, symbol, magic, SL/TP; `ORDER_STATE_PARTIAL` or pending history keeps reconciliation pending even with old snapshots; remaining volume uses active or history source and is cross-checked when requested volume is known. |
| Placed orders | **NOT TESTED** | R8/FIX-4 verifies active order fields and stays pending while unfilled; logs remaining volume from active order or history order with source label. |
| Full fills | **NOT TESTED** | R8 verifies filled volume and position/order SL/TP before finalizing. |
| Unresolved broker execution | **NOT TESTED** | No retry; deadline sets `UNRESOLVED_EXECUTION` lock. |
| Restart during uncertain execution | **NOT TESTED** | Restores as `UNCERTAIN`; reconciliation continues without resend. |

### Updated findings status

| Finding | Previous status | New status |
|---|---|---|
| R1 heartbeat write failure fail-closed | FAIL | Implemented (static); runtime **NOT TESTED** |
| R2 timer failure handled | FAIL | Implemented (static); runtime **NOT TESTED** |
| R3 missing slots with prior evidence | FAIL | Implemented (static); runtime **NOT TESTED** |
| R4 manual recovery generation | FAIL | Implemented (static); runtime **NOT TESTED** |
| R5 strict boolean validation | FAIL | Implemented (static); runtime **NOT TESTED** |
| R6 magic namespace guard | FAIL | Implemented (static); runtime **NOT TESTED** |
| R7 archive before manual recovery overwrite | FAIL | Implemented (static); runtime **NOT TESTED** |
| R8 partial-fill/placed-order verification | FAIL | Implemented (static); runtime **NOT TESTED** |
| R9 `TimeLocal()` lease clock | Open | Not in scope; remains open |
| R10 local `CTrade` rejection handling | Open | Not in scope; remains open |
| R11 history failure vs state-save failure | Open | Not in scope; remains open |

See `PA_Sweep_v1_R1_R8_IMPLEMENTATION_REPORT.md` for full fix details, diff summary, remaining risks, and the demo testing plan.

## 8. Audit corrections FIX-1 to FIX-6 (2026-12-18)

Source: `PA_Sweep_v1.mq5`, 94,789 bytes, 1,587 lines, SHA-256 `c231ac52f118196908ec4e65228b3dbe7a63285880857f0010113aa4259cdc30`, Git blob `33191c0f2ada8ea239f96f5292c4d626dd4823d1`. Source commit: `fc1c0ee79af1c00d316211d5c3500519d1fdfcd3`. Full details are in `PA_Sweep_v1_AUDIT_CORRECTIONS_REPORT.md`.

### Static and build results

| Check | Result | Detail |
|---|---|---|
| MetaEditor compile of correction source | **PASS** | `Result: 0 errors, 0 warnings, 6396 msec elapsed, cpu='X64 Regular'` |
| Source diff limited to audited areas | **PASS (static)** | 9 hunks, +138/−72 lines against `41ef2a21e0937c574edda810d83d538200fd1d68`; only `HasPriorStateEvidence`, `LoadSetupState`, `ReconcilePendingOrder`, archive helpers, and `OnInit` recovery logic changed. |
| Strategy and risk logic unchanged | **PASS (static)** | No changed lines in entry/exit, sweep, MSS, ATR, SL/TP, risk percentage, position sizing, or input definitions. `PrepareAndSendOrder()` only adds the three expected-execution assignments at lines 595–597. |
| Committed source matches compiled source | **PASS** | Remote `main` source SHA-256 and Git blob match local compiled source (`c231ac52...`, blob `33191c0f...`, 94,789 bytes). |
| FIX-1 one-pass authorized MAGIC_NAMESPACE recovery | **PASS (static)** | Recovery-lock evidence is ignored only for authorized manual `MAGIC_NAMESPACE`; `H`/legacy/slot evidence checks remain active. |
| FIX-2 snapshot, verified archive, exact deletion | **PASS (static)** | Snapshot key names/values; full byte count, `FileFlush()` call, close/reopen, size and read-back compare; only exact snapshot keys deleted; fail closed; unique filenames. |
| FIX-3 old snapshot with partial history | **PASS (static)** | `ORDER_STATE_PARTIAL` or pending history returns `RECONCILE_PENDING`; no confirm from position-only when history is unresolved; no resend. |
| FIX-4 remaining-volume reporting | **PASS (static)** | Uses `active_remaining` when active order exists, else `hist_remaining` from history; logs source; cross-checks expected volume when known; no execution-state change solely for logging. |
| FIX-5 pre-recovery generation verification | **PASS (static)** | Captures both slots before invalidation; requires strict greater than every valid pre-recovery generation; verifies recovered slot selection rule. |
| FIX-6 documentation accuracy | **PASS** | Earlier `PrepareAndSendOrder()` claim corrected in this report; changelog and implementation report updated consistently. |
| Temporary upload files removed | **PASS** | Temporary workflow removed in commit `ba6594276847b8c3e0711ac3a70c7583a2472dd2`; `.tmp` directory absent from `main`. |

### Runtime scenarios (all **NOT TESTED**)

No MetaTrader terminal, demo account, broker session, or runtime file-system test was available. Static review is not runtime proof.

| Scenario | Result | Static evidence only |
|---|---|---|
| Authorized MAGIC_NAMESPACE recovery and restart | **NOT TESTED** | FIX-1 path ignores only recovery-lock keys during that recovery; new state saves and lock clears; next normal start sees no lock. |
| MAGIC_NAMESPACE with concurrent new foreign key | **NOT TESTED** | FIX-2 deletes only snapshotted keys; post-delete check keeps lock if foreign evidence remains. |
| Archive write/read-back failure | **NOT TESTED** | FIX-2 deletes nothing when open/write/size/read-back compare fails; lock kept. |
| Same-second retry archive filenames | **NOT TESTED** | FIX-2 uses tick count plus `FileIsExist(...,FILE_COMMON)` suffix loop. |
| Old snapshot + history `ORDER_STATE_PARTIAL` | **NOT TESTED** | FIX-3 keeps `RECONCILE_PENDING`; never confirms from position-only evidence. |
| History-only pending remaining-volume log | **NOT TESTED** | FIX-4 logs `hist_remaining` with `history order` source and cross-checks expected volume when present. |
| Manual CORRUPT_STATE recovery + restart selection | **NOT TESTED** | FIX-5 verifies strict generation increase and selection rule without reading invalidated other slot. |
| Full compile/demo/broker regression | **NOT TESTED** | Build is static; runtime strategy and broker behavior were not exercised. |

Remaining risks are listed in `PA_Sweep_v1_AUDIT_CORRECTIONS_REPORT.md`; all earlier runtime limitations still apply.
