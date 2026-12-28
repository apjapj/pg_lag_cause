# pg_lag_cause: Stage 3 Act

**Status: Stage 3 of 0.1.0, written 2026-11-05. The design is [`design.md`](design.md); the
scenario list is [`scenarios.md`](scenarios.md).**

`lag_cause_command()` renders the Act rows for the Diagnose causes. It prints a statement and its
cost; it never runs one. It returns no row when the node is caught up.

| Diagnose cause | Act row | Certainty |
|---|---|---|
| **No active standby** (inactive physical slot, no walsender) | `SELECT pg_drop_replication_slot('<slot>');` for each inactive physical slot. Cost: the standby must be rebuilt from a fresh base backup and the retained WAL is released. Restart the standby instead if it will return. | `certain` |
| Network or standby write | no statement; the primary cannot establish network versus standby disk or CPU | `not established` |
| Standby replay | no statement from the primary; run the standby-side reader | `not established` |
| Replay state not established | no statement | `not established` |
| Replay blocked by a lock | **no statement**: the S7 fixture now proves the certain lock-wait diagnosis, but a cancel command is still not offered; that is a separate Act change. | `not established` |
| WAL receiver not streaming | no SQL; the note names the receiver state and points at the connection or the primary | `certain` |
| Replay is deliberately delayed | no statement; `recovery_min_apply_delay` is a setting, not a fault | `measured configuration` |
| Replay behind receive | no statement; the cause is not established | `not established` |
| Replay conflicts have occurred | no statement; the counters are past events | `past event` |
| Long query is a suspect | no statement; cancelling a suspect is not established as a fix | `suspect` |

**Known limitation corrected:** the primary standby-replay row now compares `flush_lsn` with
`replay_lsn`; the S10 fixture proves that a write/flush fault is named `network or standby write`
and is not also reported as standby replay.

The only command proved by the scaffold is the slot drop. No cancel-query command is offered for the
confirmed startup lock wait until a bounded fixture proves it.

## No-execution canaries

- `test/02_command.sql` creates an inactive physical slot, calls `lag_cause_command()`, checks the
  drop statement and the rebuild cost, then proves the slot still exists: the command was printed,
  not run.
- `ci/scenarios.sh` makes the same call on the primary and then proves the slot still exists, and
  calls the reader on a configured-delay standby and proves the setting is unchanged.
- The function contains no `EXECUTE`, no `pg_cancel_backend`, no `pg_drop_replication_slot` call and
  no dynamic SQL execution. The drop is text built with `format(%L)`; it is never run.

## Grants

`lag_cause_command()` is `EXECUTE` to the reader role, `PUBLIC` is revoked, a role with no grant is
refused, and the function is not `SECURITY DEFINER`. The same tests run on 14, 15, 16, 17, 18 and 19
RC with the family CI.

## What Stage 3 does not do

It does not run, cancel, terminate or drop anything. It does not add history, samples, alerts,
pruning or any automatic action. It does not read the server log or connect to the other node.
