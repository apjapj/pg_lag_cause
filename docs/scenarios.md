# pg_lag_cause: scenarios for v0.1

**Status: approved; Stage 2 results are recorded in [`stage2-scenarios.md`](stage2-scenarios.md).** The design note is
[`design.md`](design.md).**

The fixture is one primary and one asynchronous physical standby per major, 14 to 18 and 19.0 when
listed. It uses the family replication scaffold: one container with a second PostgreSQL server,
exact names and paths, an internal network, removal by exact name, no prune and no broad selector.
`CREATE EXTENSION pg_lag_cause` runs on the primary; the standby receives the functions through WAL.
Cases that depend on a standby run there as well, because the tool deliberately reports one node's
view.

Each case below states the scaffold scenario, the setup, what the report must say and whether the
current scaffold can form it. **Gap** means the case is recorded as `not_measured` with the reason
until a bounded setup exists; it is never skipped silently.

## The list

| ID | Case | Scaffold | What it proves | Expected report | Available |
|---|---|---|---|---|---|
| S0 | Install and visibility | P1 asynchronous standby | `CREATE EXTENSION` on the primary; functions present on the standby after replay; `CREATE EXTENSION` on the standby refused | install succeeds once; standby sees the same functions; standby install is refused | yes |
| S1 | Caught up | P1 asynchronous standby | equal receive and replay LSNs are not lag | no finding on either side | yes |
| S2 | Idle primary, old last-replay timestamp | P1 asynchronous standby | `pg_last_xact_replay_timestamp` alone is not a lag signal | no finding when the LSNs are equal | yes |
| S3 | Primary: replaying behind | P5 delayed standby | the primary can show replay lag without knowing the standby-side cause | replay row, `not established` for the cause; command points at the standby | yes |
| S4 | Standby: configured delay | P5 delayed standby | `recovery_min_apply_delay` is a measured setting, not a fault | measured delay row; no SQL command | yes |
| S5 | Primary: inactive slot, no walsender | P8 slot holding WAL | a disconnected standby is certain from slot and sender state | certain row; the command states the rebuild cost | yes |
| S6 | Standby: replay conflict | P4 long standby query, `max_standby_streaming_delay = 1s` | a cancelled query and a rising conflict counter are past events, not proof of the current cause | past-event row; not the current cause | yes |
| S7 | Standby: confirmed startup lock wait | external family fixture | a long query blocks the startup process and the granted conflicting `pg_locks` row names it | certain row; no cancel command in 0.1.0 | measured externally; no in-repo fixture |
| S8 | Standby: long query is only a suspect | external family fixture | a long read is a suspect unless the lock evidence exists | suspect row, `not established` | measured externally only; no in-repo test |
| S9 | Standby: WAL receiver stopped or restarting | external family fixture | the receiver state is certain and there is no SQL fix | certain row; no statement, the note names the receiver state | measured externally; no in-repo fixture |
| S10 | Primary: write or flush behind, not replay | external family fixture | the primary can show where WAL stopped but not why | `not established` between network and standby write | measured externally; no in-repo fixture |
| S11 | Grants: reader with and without stats visibility | P1 asynchronous standby | the report refuses without `EXECUTE` and marks masked fields | refused, or `not established`, never a guess | yes |
| S12 | Sibling: `pg_lock_tree` absent, older, current | P1 asynchronous standby | the basic rows are identical and only the expanded fields change state | four states: not installed, not supported, not established, measured | accepted partial for v0.1: absent is proved; older/current need a fixture, and the sibling is optional |
| S13 | Matrix | all of the above | every case runs on each major it claims | each cell is a pass or a named gap | yes |
| S15 | Standby: replay paused by `pg_wal_replay_pause()` (0.2.0) | P9 asynchronous standby | the pause is certain, explains the gap, and the resume statement is printed, not run | certain row; `SELECT pg_catalog.pg_wal_replay_resume();`; still paused after the call; on 19 the behind-since time | yes |
| S16 | Standby: paused at a recovery target (0.2.0) | P10 standby with `recovery_target_lsn` | resuming would end recovery, so no statement | certain row naming the target; no statement; the cost names the promotion | yes |
| S17 | Standby: archive-only, `primary_conninfo` empty (0.2.0) | P11 archiving primary, standby with `restore_command` | archive feed is certain and is not a stopped receiver | certain row saying `primary_conninfo` is empty (never its value); no receiver or missing-state row | yes |
| S18 | Standby: replay waits on a snapshot conflict (0.2.0) | P12 standby, repeatable-read reader, `VACUUM` on the primary | the startup wait event names the conflict | certain row naming `RecoveryConflictSnapshot`; no statement; on 19 the behind-since time | yes |

## What each case asserts

- **Side.** Every row names the node whose view it is. A primary row never claims a standby cause and
  a standby row never claims a sending or slot state it cannot see.
- **LSN, not timestamp.** Lag is decided from receive and replay LSNs; an old last-replay timestamp
  with equal LSNs is not lag.
- **Certainty.** The output is one of certain, measured configuration, suspect, past event or
  not established. A configured delay is measured and is not a fault; a conflict counter is a past
  event; a long query without lock evidence is a suspect.
- **Act.** `lag_cause_command()` returns text and a cost; it never executes the statement. The
  granted-reader test proves the function is callable and the no-grant test proves it is refused.
- **No secrets.** No scenario selects `conninfo`, sender host, sender port or query text into the
  report, and no fixture writes one into a table.
- **Honest gaps.** A case the scaffold cannot form is `not_measured` with the reason. It is not a
  pass and it is not a silent skip.

## The matrix

Run S0 to S13 on PostgreSQL 14, 15, 16, 17 and 18, and on 19.0 when the family lists it. Run the
S11 grants leg twice: once as a role with `pg_read_all_stats` and once without. Run S12 with
`pg_lock_tree` absent, with an older version and with a current version; the basic rows must be
identical in all three.

## Out of scope for this list

- Detect, samples, history, prune and alert state; those are v0.2.
- Logical replication, cascading standbys, promotion, failover and restore.
- Operating-system, network and disk metrics; this tool names a database-visible cause, not a host
  measurement.
- Automatic cancel, terminate or slot drop; the operator still decides.
- Any case that needs a second network or a second container: the current scaffold places both
  servers in one entry container. Those cases are gaps until the scaffold provides a bounded
  multi-node setup.

## What this list does not prove

The S0 to S6, S11, S13 and S15 to S18 cells are run by `ci/scenarios.sh`. S7 to S10 are measured by the external
family replication fixtures and recorded in [`s7-s10-evidence.md`](s7-s10-evidence.md); they are not
rerun by the single-container matrix unless `FAMILY_FIXTURES_DIR` is set. S8 is externally measured
only and has no in-repo test. S12 is the accepted v0.1 partial described above.
