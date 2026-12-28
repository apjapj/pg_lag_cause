# pg_lag_cause changes

## 0.1.0 (2026-12-28)

The first public release.

- Recorded defects run in CI, 2026-12-27: the four patches in `defects/` run on PostgreSQL 15 and 19
  and each must make the test that first caught it fail again.

- Skeleton: control file, install and uninstall script pair, planned grants matrix, lint, PGXN
  metadata, CI and the negative contract check.
- `lag_cause()`, `lag_cause_text()` and `lag_cause_lock_tree_state()`, the ranked
  primary/standby rows, the certainty values `certain`, `measured configuration`, `measured`,
  `suspect`, `past event`, `not established` and `not measured`, and the named not-established cases.
  The scenarios prove S0 to S6, S11 and S13; S7 to S10 are measured by the external family fixtures
  and recorded in `docs/s7-s10-evidence.md`. S8 is externally measured only and has no in-repo test.
  A defects suite re-injects the two bugs found while building the primary-side rows and the text
  renderer.
- `lag_cause_command()` prints the drop statement and rebuild cost for an inactive
  physical slot; a configured delay, a suspect, a past event and every unproved cause get no
  statement and say `not established` or their own certainty. A confirmed startup lock wait and a
  long-query suspect get no cancel command in 0.1.0; a bounded cancel fixture and an Act decision are
  later work. Added no-execution canaries, the reader grants tests and two Act defects.
- Correctness: the startup process's blocker is read from the granted conflicting lock in `pg_locks`; `pg_blocking_pids()` is empty for the startup process and missed the case. The S7 evidence is external; the in-repo Act still offers no cancel command.
- Correctness: a receiver that reports `streaming` while `last_msg_receipt_time` is stale is now reported as `WAL receiver not streaming`, with a threshold of twice `wal_receiver_status_interval` plus one second. The S9 stale-receiver evidence is external.
- Correctness: the primary standby-replay row now compares `flush_lsn` with `replay_lsn`, not `sent_lsn` with replay. A write/flush fault is named `network or standby write` and is not also reported as standby replay. The S10 fixture proves the distinction.
- Release checks: a stated inactive-slot benchmark with a self-check, a no-op upgrade fingerprint check on two scratch databases, and an uninstall check for `DROP EXTENSION` and the install/uninstall script pair. S7 to S10 measured evidence is in `docs/s7-s10-evidence.md`; S8 is externally measured only and has no in-repo test; S12 is accepted as a partial for v0.1.
- No history or alert table; those are not part of v0.1.

Security contact: security@slonik.vip.
