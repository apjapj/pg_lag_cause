# S7 to S10: measured fixture evidence

**Measured 2026-11-06 with the family replication fixtures, before the v0.1 tag.**

**Note, 2026-12-15:** PostgreSQL 19.0 was rerun on 2026-12-15; the single-container scenarios passed for S0-S6 and S11-S14. These external S7-S10 fixtures were not rerun here. The 2026-11-06 record below keeps its original wording.

Each fixture was run on PostgreSQL 14, 15, 16, 17, 18 and 19 (RC2 until general availability). These are live results, not a CI
claim: the fixtures use Docker on a shared host and are not part of the single-container matrix.

| Scenario | 14 | 15 | 16 | 17 | 18 | 19 (RC2 until general availability) |
|---|---|---|---|---|---|---|
| S7 confirmed startup lock wait | pass | pass | pass | pass | pass | pass |
| S8 long query is only a suspect | pass | pass | pass | pass | pass | pass |
| S9 stale WAL receiver | pass | pass | pass | pass | pass | pass |
| S10 write/flush behind, replay at flush | pass | pass | pass | pass | pass | pass |

S7 proved the `replay blocked by a lock` row with certainty `certain`; the blocker was read from
`pg_locks` because `pg_blocking_pids()` is empty for the startup process. The blocker pids observed
were 73, 67, 67, 67, 69 and 73 on 14, 15, 16, 17, 18 and 19 (RC2 until general availability).

S8 proved `long query is a suspect` with certainty `suspect`, no conflict-counter change and no
command.

S9 proved `WAL receiver not streaming` with certainty `certain` while `status` stayed `streaming`
and `last_msg_receipt_time` was unchanged, then the receiver returned to streaming and the standby
caught up.

S10 proved `network or standby write` only, with `sent_lsn > flush_lsn = replay_lsn`, no
`standby replay` row and no command, then the proxy resumed and the standby caught up.

## Commands

The fixtures live with the shared replication fixtures. Set `FAMILY_FIXTURES_DIR` to that checkout
and run `ci/scenarios.sh <major>`; without it, the script points here and does not claim a run.
