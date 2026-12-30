# pg_lag_cause changes

## 0.2.0 (2026-12-29)

- Security: every function pins `search_path = pg_catalog, pg_temp`. In 0.1.0 the functions ran
  with the caller's `search_path`, so a caller who put a schema that another role can write ahead
  of `pg_catalog` would run that role's functions or operators with the caller's rights. Ordinary
  paths were not exposed. `ALTER EXTENSION pg_lag_cause UPDATE` keeps the grants. Test
  `03_search_path.sql` and defect `search-path-unpinned`.
- New cause: **replay is paused** (`pg_get_wal_replay_pause_state()`, PostgreSQL 14 and later),
  certain. `lag_cause_command()` prints `SELECT pg_catalog.pg_wal_replay_resume();` with its cost,
  but no statement when a recovery target is set: replay pauses at the target by default, and
  resuming there ends recovery and promotes the standby. Scenarios S15 and S16.
- New cause: **replay is fed from the archive**, when `restore_command` is set and the startup
  process is running it or `primary_conninfo` is empty. An archive-only standby no longer reports a
  stopped receiver or missing replay state. Only whether `primary_conninfo` is empty is used; its
  value, which can hold a password, is never printed. Scenario S17.
- New causes from the startup process's wait event, while replay is behind receive: **replay waits
  on a recovery conflict** (buffer pin, snapshot or tablespace), certain, with the
  `max_standby_*_delay` settings; and **replay is busy applying WAL**, a one-sample suspect.
  Scenario S18.
- PostgreSQL 19: the standby rows say since when replay has been behind, from
  `pg_stat_recovery.current_chunk_start_time`, and whether that is longer than
  `max_standby_streaming_delay`. Older majors print no time; none is invented.
- Fix: a `pg_lock_tree` version with two parts, such as `1.3`, is read as `1.3.0`; a version that
  does not start with major.minor is `not supported` instead of an error.
- Printed statements are schema-qualified (`pg_catalog.pg_drop_replication_slot`).
- Upgrade: the 0.1.0 script moved to `previous/`; `scripts/check-upgrade.sh` proves the
  0.1.0 to 0.2.0 update matches a fresh install and runs in CI.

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
