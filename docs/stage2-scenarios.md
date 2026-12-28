# pg_lag_cause: Stage 2 scenario results

**Status: Stage 2 Diagnose, 2026-11-05. The design is [`design.md`](design.md); the list is
[`scenarios.md`](scenarios.md).**

**Note, 2026-12-15:** PostgreSQL 19.0 was rerun on 2026-12-15; the scenarios passed for S0-S6 and S11-S14 and the suite passed (31 assertions). S7-S10 remain external evidence and were not rerun here. The 2026-11-05 record below keeps its original wording.

The fixture is one primary and one asynchronous physical standby per major, 14 to 18 and 19 (RC2 until general availability) when
listed, built in one container with a second server, exact names and paths, no prune and no broad
selector. `ci/scenarios.sh <major>` creates and removes its own clusters; it does not start or stop a
shared container.

| ID | Case | Stage 2 result |
|---|---|---|
| S0 | Install and visibility | pass: the extension installs on the primary, the standby receives both readers through WAL, and `CREATE EXTENSION` on the standby is refused |
| S1 | Caught up | pass: no rows on either side |
| S2 | Idle primary, old last-replay timestamp | pass: no rows when the receive and replay LSNs are equal; the timestamp is not used alone |
| S3 | Primary: replaying behind | pass: a primary row, `not established` for the standby-side cause |
| S4 | Standby: configured delay | pass: `measured configuration` for `recovery_min_apply_delay`, not a fault |
| S5 | Primary: inactive slot, no walsender | pass: `certain`, with the standby's return explicitly not established |
| S6 | Standby: replay conflict | pass: `past event`, not the current cause |
| S7 | Standby: confirmed startup lock wait | **measured pass** on 14-18 and 19 (RC2 until general availability); blocker read from `pg_locks`; see [`s7-s10-evidence.md`](s7-s10-evidence.md) |
| S8 | Standby: long query is only a suspect | **measured pass** on 14-18 and 19 (RC2 until general availability); no conflict, no command; see [`s7-s10-evidence.md`](s7-s10-evidence.md) |
| S9 | Standby: WAL receiver stopped or restarting | **measured pass** on 14-18 and 19 (RC2 until general availability); stale receipt while status stayed streaming; see [`s7-s10-evidence.md`](s7-s10-evidence.md) |
| S10 | Primary: write or flush behind, not replay | **measured pass** on 14-18 and 19 (RC2 until general availability); `sent > flush = replay`, network/write only; see [`s7-s10-evidence.md`](s7-s10-evidence.md) |
| S11 | Grants | pass: a reader role can execute both readers; a role with no grant is refused; `PUBLIC` is revoked |
| S12 | Sibling `pg_lock_tree` | **accepted partial for v0.1**: the absent state is proved; the older/current sibling fixtures are not required because the sibling is optional and the basic report is complete without it |
| S13 | Matrix | pass per major for S0-S6, S11 and the absent S12 state; S7-S10 are external family-fixture evidence on the same majors |
| S14 | Masked stats regression | P5 delayed standby, reader without `pg_read_all_stats` | a masked walsender or receiver says `not measured`, never caught up or a stopped receiver | `stats are masked`, certainty `not measured`; no command | pass on 14, 15, 16, 17, 18 and 19 (RC2 until general availability) |

**S7-S10 evidence is external:** the family replication fixtures produced the measured rows in
[`s7-s10-evidence.md`](s7-s10-evidence.md). The single-container `ci/scenarios.sh` matrix prints that
evidence pointer and does not rerun those four fixtures unless `FAMILY_FIXTURES_DIR` is set. S8 has
no in-repo fixture or test file and is externally measured only.

The basic report is complete without any sibling; the sibling state says `not installed`, `not
supported` or `measured` and never guesses.

## What Stage 2 does not do

It does not implement Act, Detect, Review, samples, history, prune or alert state. It never runs,
cancels or drops anything. It never connects to the other node. It does not read `conninfo`, sender
host, sender port, query text or the server log.
