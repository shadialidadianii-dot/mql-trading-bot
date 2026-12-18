# PA-Sweep v1 — Reliability Phase 1 Test Report

Date: 2026-12-18
Source reviewed: `PA_Sweep_v1.mq5` (1,094 lines, 65,267 bytes)
Source SHA-256: `0eee7a96ebf9f26ab15d833f7f18e3ef3c16ac54f1f087cd3c0f8aa2123232ab`

## 1. Build result

| Check | Result | Detail |
|---|---|---|
| MetaEditor compile | **PASS** | MetaEditor64 build on the local MetaTrader 5 install: `Result: 0 errors, 0 warnings, 2435 msec elapsed, cpu='X64 Regular'` |
| Warning count | **PASS** | 0 warnings |

## 2. Static review

| Check | Result | Detail |
|---|---|---|
| Strategy functions unchanged | **PASS** | `diff` of `ProcessClosedM15At()` and `PrepareAndSendOrder()` against the prior source showed no differences. `IsSwingHigh/Low`, `GetPivots`, `GetLatestPivot`, `H1Bias`, `H1BiasAt`, `NormalizeToTick`, `NormalizeVolumeDown` were not edited. |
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
