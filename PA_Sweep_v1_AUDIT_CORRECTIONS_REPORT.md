# PA-Sweep v1 — Audit Corrections Report (FIX-1 to FIX-6)

Date: 2026-12-18

Scope: narrowly scoped reliability corrections for the six remaining findings from the independent post-R1–R8 audit.

Correction base `main`: `41ef2a21e0937c574edda810d83d538200fd1d68`  
Correction source commit: `fc1c0ee79af1c00d316211d5c3500519d1fdfcd3`  
Temporary workflow removal commit: `ba6594276847b8c3e0711ac3a70c7583a2472dd2`  
Documentation updates for the three existing reports and this new report are in the commit that adds this file.

GitHub source link: https://github.com/shadialidadianii-dot/mql-trading-bot/blob/main/PA_Sweep_v1.mq5  
Correction commit link: https://github.com/shadialidadianii-dot/mql-trading-bot/commit/fc1c0ee79af1c00d316211d5c3500519d1fdfcd3

## 1. Final source and build

| Item | Value |
|---|---|
| File | `PA_Sweep_v1.mq5` |
| Size | 94,789 bytes |
| Lines | 1,587 |
| SHA-256 | `c231ac52f118196908ec4e65228b3dbe7a63285880857f0010113aa4259cdc30` |
| Git blob SHA | `33191c0f2ada8ea239f96f5292c4d626dd4823d1` |
| Committed source match | **PASS** — remote `main` source downloaded after commit matches local compiled source by SHA-256, Git blob, and byte size |
| Compiler command | `MetaEditor64.exe /compile:PA_Sweep_v1.mq5 /log:compile_fix.log` |
| Exact compiler result | `Result: 0 errors, 0 warnings, 6396 msec elapsed, cpu='X64 Regular'` |
| Local rebuilt `.ex5` | 154,550 bytes, SHA-256 `0c3c0e540e8076224d149a4033a1f265d774e8c7f2f411bbdbde5e5ec0c5a762` |
| Repository `.ex5` | Not updated; remains stale at 82,000 bytes. Rebuild from committed `.mq5` before use. |

The first local correction compile produced one warning (`FileSize()` `ulong` to `long` conversion at `WriteVerifiedArchive()`). The variable type was corrected and the final compile is 0 errors, 0 warnings.

## 2. Mandatory restrictions

- Sweep/MSS strategy preserved.
- Entry and exit conditions unchanged.
- ATR, SL/TP methodology, risk percentage, position sizing, broker-level checks, and existing strategy inputs unchanged.
- No Phase 2 or Multi-Agent development.
- R9, R10, and R11 were not implemented.
- No live trades were placed.
- State evidence is archived and verified before any authorized overwrite or deletion.
- No unrelated refactoring.

Static diff confirms no changed lines in strategy or risk functions, input definitions, sweep/MSS calculations, SL/TP calculations, ATR calculations, risk sizing, daily loss/drawdown logic, or order direction/entry rules. The only changes inside `PrepareAndSendOrder()` are the three already-expected execution field assignments at lines 595–597.

## 3. Source diff summary

Complete diff against `41ef2a21e0937c574edda810d83d538200fd1d68`:

- 9 hunks, +138/−72 lines; source grew from 1,521 lines / 89,560 bytes to 1,587 lines / 94,789 bytes.
- Hunk 1 (around line 259): `HasPriorStateEvidence()` and `LoadSetupState()` optional `ignore_recovery_lock_evidence` flag.
- Hunks 2–3 (around line 798): `ReconcilePendingOrder()` remaining-volume source, expected-volume cross-checks, and unresolved history/partial state.
- Hunks 4–6 (around line 1174): archive helpers replaced/extended — unique filename, `WriteVerifiedArchive()`, snapshot archive content, `SnapshotForeignMagicState()`, exact-key `DeleteArchivedForeignMagicState()`.
- Hunk 7 (around line 1352): authorized manual `MAGIC_NAMESPACE` recovery now snapshots, verifies archive, deletes exact snapshot keys, and fails closed.
- Hunk 8 (around line 1377): `OnInit()` pre-recovery slot generation capture and recovery-lock evidence flag only for authorized `MAGIC_NAMESPACE`.
- Hunk 9 (around line 1444): `OnInit()` recovery generation and selection-rule verification after clean snapshot save.

No hunk is in a strategy, entry/exit, ATR, SL/TP, risk, sizing, daily baseline, or input block.

## 4. Corrections with source-level evidence

### FIX-1 — MAGIC_NAMESPACE manual recovery completes in one operation

Problem before fix: after deleting foreign keys, `LoadSetupState()` interpreted the current recovery-lock keys (`RID/RRS/RTM/RSG`) as prior state evidence and created a new `CORRUPT_STATE` lock, requiring a second recovery.

Correction:

- `HasPriorStateEvidence(bool ignore_recovery_lock=false)` at line 262. When the flag is true, it skips only the recovery-lock keys. It still checks peak-equity `H`, legacy key, and any state-slot field.
- `LoadSetupState(string &detail,bool ignore_recovery_lock_evidence=false)` passes that flag only to `HasPriorStateEvidence()`.
- `OnInit()` computes `ignore_recovery_lock_evidence=(manual_recovery && lock_reason==RECOVERY_REASON_MAGIC_NAMESPACE)` and calls `LoadSetupState(load_detail,ignore_recovery_lock_evidence)` at line 1441.
- General startup and all other recovery reasons use the default `false`, so R3 missing-state detection and corruption checks are not weakened.
- The manual recovery authorization check, recovery lock keys, and audit logging remain unchanged until clean state is saved and lock cleared.
- After successful recovery the new snapshot is saved and the recovery lock is cleared; a normal restart loads the snapshot without the old recovery keys.

Evidence: FIX-1 source lines 262–287, ~1433–1441, and manual recovery completion path in `OnInit()`.

### FIX-2 — Archive integrity and exact deletion

Problem before fix: archive verification checked only `FileWriteString()>0`; there was no full byte count or read-back; deletion re-enumerated live keys, so new keys could be deleted without archival; same-second retries could overwrite filenames.

Correction:

- `SnapshotForeignMagicState()` at line 1276 records exact foreign key names and numeric values before archive write. It fails on vanished keys, invalid numbers, or an empty snapshot when evidence was reported.
- `ArchiveFileName()` at line 1190 includes `GetTickCount()` and loops while `FileIsExist(fname,FILE_COMMON)` to add a suffix, so same-second retries cannot overwrite an earlier archive.
- `WriteVerifiedArchive()` at line 1198:
  - encodes complete content as UTF-8 bytes with `StringToCharArray(...,CP_UTF8)`;
  - writes in `FILE_WRITE|FILE_BIN|FILE_COMMON`;
  - checks `FileWriteArray()` return count equals full encoded byte count;
  - calls `FileFlush()` (MQL5 return type is `void`, so result cannot be checked by return value);
  - closes and reopens with `FILE_READ|FILE_BIN|FILE_COMMON`;
  - checks `FileSize()` equals expected bytes;
  - checks `FileReadArray()` count equals expected bytes;
  - converts read-back bytes and requires exact equality with the snapshot content string.
- `ArchiveCurrentState()` at line 1224 uses the same verified write helper and includes all slot fields, `H`, and all four recovery-lock keys.
- `ArchiveForeignMagicState()` at line 1301 writes every snapshot key/value and fails without returning success unless read-back verification passes.
- `DeleteArchivedForeignMagicState()` at line 1314 pre-checks every exact snapshot key is still present with the snapshotted value, deletes only those exact names, flushes Global Variables, and then runs `CollectForeignMagicEvidence()` again. If any foreign key remains (for example a concurrently added key), it fails closed and keeps the recovery lock. It never deletes newly appearing keys.
- `OnInit()` stops before deletion and returns `INIT_FAILED` with the lock kept if snapshot, archive, or verification fails.

Evidence: FIX-2 source lines 1190–1336 and manual recovery block in `OnInit()`.

### FIX-3 — Old snapshots cannot confirm partial history order

Problem before fix: old snapshots without expected volume could confirm a partial position when no active order was visible even while history order state remained `ORDER_STATE_PARTIAL`.

Correction:

- `unresolved_history_state=(hist_order_found && (hist_pending_state || hist_partial));` at line 811.
- Pending/partial history state returns `RECONCILE_PENDING` at the existing unresolved branch even when a matching position exists and no active order is visible.
- Old snapshots without expected volume (`X/K/J`) remain readable/valid but missing expected volume is never treated as proof of full execution.
- No automatic resend path was added or changed.

Evidence: FIX-3 source lines 802–832, especially line 811 and the pending branch.

### FIX-4 — Remaining-volume reporting and cross-check

Problem before fix: remaining volume used only active-order volume, so history-only pending orders logged zero even when history reported remaining volume.

Correction:

- Reconciliation now tracks `remaining_volume` and `remaining_source`.
- If an active order exists, `remaining_volume=active_remaining` with source `active order`.
- Otherwise, if a history order exists, `remaining_volume=hist_remaining` with source `history order` (line 804).
- Detail logs include the source label for partial and awaiting-fill messages.
- When requested volume is known:
  - active order initial volume must match requested volume;
  - remaining volume must not exceed requested volume plus tolerance;
  - active order filled + remaining must match active initial volume;
  - history order filled + remaining must match history initial volume.
- These checks affect reconciliation result/detail only; execution state is not changed solely for logging.

Evidence: FIX-4 source lines ~795–830.

### FIX-5 — Recovery generation verification without reading invalidated slot

Problem before fix: post-recovery check read the other slot after it had already been invalidated, so the check was inert.

Correction:

- `OnInit()` initializes `pre_valid0`, `pre_valid1`, `pre_g0`, `pre_g1` before recovery handling.
- In manual `CORRUPT_STATE` recovery, both slots are read with `ReadStateSlot(...,false)` before invalidation (line 1435), preserving each valid pre-recovery generation and computing `recovery_max_generation` from them.
- After clean snapshot save, `OnInit()` verifies:
  - new generation is strictly greater than `recovery_max_generation`;
  - new generation is strictly greater than each valid pre-recovery slot generation;
  - re-read both slots after save, apply the same selection rule as restart (`slot1` if valid and slot0 invalid/older, else slot0), and require the selected slot equals `active_state_slot` and its generation equals the new generation.
- Failure keeps the recovery lock and returns `INIT_FAILED`.

Evidence: FIX-5 source lines ~1428–1445, ~1499–1522.

### FIX-6 — Documentation accuracy

Problem before fix: the earlier reliability test report stated that `PrepareAndSendOrder()` had no differences; the actual R1–R8 diff added three expected-execution assignments at lines 595–597.

Correction:

- `PA_Sweep_v1_RELIABILITY_PHASE1_TEST_REPORT.md` Section 2 now states that `PrepareAndSendOrder()` calculations are unchanged and lists the three expected-execution assignments at lines 595–597.
- `PA_Sweep_v1_R1_R8_IMPLEMENTATION_REPORT.md` states the same and explicitly notes the earlier claim was incorrect.
- `PA_Sweep_v1_CHANGELOG.md` states the same in the correction section.
- This report states the same.
- No runtime test is claimed as passed.

Actual assignments:

```
setup.expected_volume=volume;
setup.expected_sl=sl;
setup.expected_tp=tp;
```

## 5. Test matrix

Runtime scenarios were not executed because no MetaTrader terminal, demo account, broker session, or isolated runtime file-system test was available in this environment. "Static" means source inspection and diff review only.

| Test / check | Result | Type | Evidence |
|---|---|---|---|
| MetaEditor compile of final source | **PASS** | Build | `0 errors, 0 warnings, 6396 msec` |
| Committed source matches compiled source | **PASS** | Static/remote hash | SHA-256 `c231ac52...`, blob `33191c0f...`, 94,789 bytes |
| Full diff inspected | **PASS** | Static | 9 hunks, +138/−72; only audited functions |
| Strategy/risk/inputs unchanged | **PASS** | Static | No changed lines in strategy/risk/input blocks; `PrepareAndSendOrder` only adds expected-field assignments |
| FIX-1 source-level behavior | **PASS** | Static | Recovery-lock evidence skipped only for authorized `MAGIC_NAMESPACE`; `H`/legacy/slot checks remain |
| FIX-2 source-level behavior | **PASS** | Static | Snapshot, byte count, `FileFlush()` call, reopen, size/read-back compare, exact-key deletion, fail closed, unique filenames |
| FIX-3 source-level behavior | **PASS** | Static | Pending/`ORDER_STATE_PARTIAL` history returns pending; old snapshots not confirmed from position-only |
| FIX-4 source-level behavior | **PASS** | Static | Active vs history remaining source, log label, expected-volume cross-checks |
| FIX-5 source-level behavior | **PASS** | Static | Pre-recovery capture, strict greater check, selection-rule check without invalidated-slot read |
| FIX-6 documentation consistency | **PASS** | Static | All three existing reports and correction report consistent |
| Temporary files removed from repository | **PASS** | Remote tree | `.tmp` absent; temporary workflow removed |
| MAGIC_NAMESPACE recovery and normal restart | **NOT TESTED** | Runtime | Static path only |
| MAGIC_NAMESPACE with concurrent foreign key after snapshot | **NOT TESTED** | Runtime | Post-delete check intended to fail closed |
| Archive write/reopen/read-back failure | **NOT TESTED** | Runtime | Fail-closed path only; no filesystem fault injection run |
| Same-second archive retry filename uniqueness | **NOT TESTED** | Runtime | Code uses tick count and existence suffix |
| Old snapshot + `ORDER_STATE_PARTIAL` history | **NOT TESTED** | Runtime | Pending path only |
| History-only pending remaining-volume log | **NOT TESTED** | Runtime | Uses `hist_remaining` and source label |
| CORRUPT_STATE recovery + restart slot selection | **NOT TESTED** | Runtime | Selection formula checked statically |
| Demo/broker partial fill/placed order/full fill regression | **NOT TESTED** | Runtime | No broker session |
| Multi-instance, timeout, disconnect, terminal restart | **NOT TESTED** | Runtime | No terminal session |

No test is marked PASS unless it was actually checked. No failure is hidden.

## 6. Remaining risks

1. **No runtime proof:** archive verification, `FileFlush`/reopen behavior, exact-key deletion, one-pass `MAGIC_NAMESPACE` recovery, recovery restart selection, partial history handling, and remaining-volume logs have not been executed on a MetaTrader terminal.
2. **Archive failure injection not tested:** code fails closed on snapshot/encode/open/write/reopen/size/read-back mismatch or post-delete remaining keys, but these branches need runtime fault testing on the target terminal.
3. **`FileFlush()` is `void` in MQL5:** its completion cannot be checked by return value. The correction calls it and then verifies through close/reopen/size/read-back. Filesystem durability under power loss is not proven by this test.
4. **Archive uniqueness is local:** filenames use local time, tick count, and `FileIsExist(...,FILE_COMMON)` suffix. Concurrent processes on other computers could race; local single-instance lock still applies for normal EA instances, and archive files are in the terminal common folder on this computer.
5. **Concurrent foreign key changes during recovery:** snapshot and pre-delete checks catch changes/deletions. A new key added after snapshot is not deleted; post-delete detection keeps the lock and requires another recovery. This is fail-closed by design.
6. **Partial-history old snapshots stay pending:** if a broker never moves a history order out of `ORDER_STATE_PARTIAL`/pending before the execution deadline, the EA reaches `UNRESOLVED_EXECUTION` and requires manual recovery. No automatic resend is attempted.
7. **Expected-volume cross-check limits:** checks depend on broker-reported order/history/position volumes and the saved `X/K/J` fields. Old snapshots do not have expected volume and remain less precise by design.
8. **R9, R10, R11 remain open:** `TimeLocal()` lease clock, local `CTrade` rejection classification, and combined history/state-save failure return remain out of scope.
9. **Other earlier limitations remain:** cross-PC lock gap, broker history/comment dependency, local recovery/state keys tied to terminal installation, and no duplicate-order guarantee.
10. **Repository `.ex5` is stale:** the local `.ex5` was rebuilt for verification, but the repository `.ex5` was not updated. Compile from committed `PA_Sweep_v1.mq5` before any use.
11. **No demo or live testing:** no demo order testing was started automatically. Live trading remains disabled by default (`InpEnableTrading=false`).

## 7. Stop condition

FIX-1 through FIX-6 are complete. No additional findings were implemented. R9, R10, and R11 were not implemented. Phase 2 and the Multi-Agent Trading System were not started. No live trades were placed. Stop here and wait for a new independent review and explicit approval.
