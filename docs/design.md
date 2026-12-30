# pg_lag_cause: design note

**Status: implemented and released as 0.1.0.**
**The primary/standby scenario behind each cause is listed in [`scenarios.md`](scenarios.md); the recorded results, with the named gaps, are in [`stage2-scenarios.md`](stage2-scenarios.md). The checks made before the code existed are listed at the end.**

## The question

**Why is the standby behind?**

A standby is behind. The tool answers why, ranked worst first, and says what it can prove and what it
cannot. It is read-only, pure SQL, PostgreSQL 14 and later, with no restart and no
`shared_preload_libraries`.

There is no single installation that sees both sides. The extension is created on the **primary**;
the standby is read-only and receives the functions through WAL. `lag_cause()` detects
`pg_is_in_recovery()` and reports **one node's view**. The primary sees sending and slot state; the
standby sees replay, receiver, conflicts and long queries. A complete answer can require running it on
both, and every row says which side it is and what that side cannot see. There is no fan-out, no
dblink, no foreign data wrapper and no credential for the other node.

## Where it is installed, and what each side sees

`CREATE EXTENSION pg_lag_cause` runs on the **primary**, in one database. The standby is read-only:
it cannot run `CREATE EXTENSION`, and it receives the extension's catalog rows and function bodies
through WAL. Until replay reaches the install transaction the standby reports the extension as not
installed rather than guessing. The extension is per database: another database on the same server
is not seen, and no cross-database fan-out exists.

| Node | What it is | What it can prove | What it cannot see |
|---|---|---|---|
| primary | installed here; answers its own view | sending state, slots, current WAL LSN, walsender activity | standby replay, standby conflicts, standby queries and receiver |
| standby | functions arrive through WAL; read-only copy | recovery state, receive and replay LSNs, receiver state, conflicts, standby activity, locks, delay settings | slots and sending state on the primary, walsenders, other nodes |
| either | one node's view, one database | the rows that node can read | no dblink, foreign data wrapper, credential, fan-out or history |

A complete answer can need both nodes. Every row names its side, and a row from the primary says that
the standby-side cause is not established there. The tool never invents a connection to the other
node.

## Diagnose

| Side | Cause | Evidence | Certainty |
|---|---|---|---|
| primary | **No active standby.** A physical replication slot is inactive and no walsender is connected. | `pg_replication_slots.active`, no `pg_stat_replication` row | certain |
| primary | **Network or standby write.** WAL is sent but not written or flushed. | `write_lag` / `flush_lag` against `replay_lag` | not established which |
| primary | **Standby replay.** WAL is written but not replayed. | `replay_lag`, `pg_wal_lsn_diff(sent_lsn, replay_lsn)` | cause not established; run on the standby |
| standby | **Replay blocked by a lock.** The startup process is waiting for a lock held by a standby query. | `pg_locks` not granted for the startup pid, granted conflicting lock from another backend | certain |
| standby | **WAL receiver not streaming.** The receiver is stopped, waiting or restarting. | `pg_stat_wal_receiver.status`, last message times | certain |
| standby | **Replay behind receive.** WAL has arrived and is not replayed. | `pg_last_wal_receive_lsn()` minus `pg_last_wal_replay_lsn()` | cause not established |
| standby | **Replay is deliberately delayed.** `recovery_min_apply_delay` is set and the receive-replay gap is consistent with it. | the delay from `pg_settings`, receive and replay LSNs | measured configuration; not a fault |
| standby | **Replay is paused** (0.2.0). `pg_wal_replay_pause()` was called, or replay paused at a recovery target. | `pg_get_wal_replay_pause_state()`, the `recovery_target*` settings | certain |
| standby | **Replay is fed from the archive** (0.2.0). `restore_command` delivers the WAL, not streaming. | `restore_command`, the startup wait event `RestoreCommand`, whether `primary_conninfo` is empty (never its value) | certain |
| standby | **Replay waits on a recovery conflict** (0.2.0). The startup process waits for standby queries that conflict with replay. | startup wait event `BufferPin`, `RecoveryConflictSnapshot` or `RecoveryConflictTablespace`, the `max_standby_*_delay` settings | certain at the sample |
| standby | **Replay is busy applying WAL** (0.2.0). The startup process was applying WAL, not waiting. | no startup wait event, or an `IO` / `LWLock` wait | suspect (one sample) |
| standby | **Replay conflicts have occurred.** Queries were cancelled to let replay continue. | `pg_stat_database_conflicts` counters | past events; not proof of the current cause |
| standby | **Long query is a suspect.** A long read transaction can hold replay back. | `pg_stat_activity` age and state | suspect; the log would prove it |
| either | **Caught up.** | receive and replay LSNs equal, or replay lag zero | no finding |

On the primary, rank disconnected first, then network/write, then replay. On the standby, rank a
confirmed startup lock wait first, then a stopped receiver, then a configured delay (a measured
setting, not a fault), then replay behind receive, then conflict counters and long-query suspects.
A paused replay ranks first and replaces the unexplained receive-replay row; an archive-fed standby
ranks with the receiver, and a standby that is archive-only by configuration (empty
`primary_conninfo`) gets no stopped-receiver or missing-state row. A recovery-conflict wait or a busy
replay replaces the unexplained replay row. On PostgreSQL 19 the standby rows add since when replay
has been behind, from `pg_stat_recovery.current_chunk_start_time`: the time replay last caught up with
streamed WAL, the same clock `max_standby_streaming_delay` counts from. It is used only while replay is
behind receive, is NULL on a standby that has streamed nothing yet (measured on 19.0), and needs
`pg_read_all_stats`. `lag_cause()` returns the rows; `lag_cause_text()` renders them. An idle standby whose
`pg_last_xact_replay_timestamp` is old is **not** behind when the LSNs are equal; the tool never uses
that timestamp alone.

## Act

`lag_cause_command()` returns the least destructive runnable statement, its cost and its note; it never
runs anything.

- A paused replay (0.2.0): `SELECT pg_catalog.pg_wal_replay_resume();`, certain, when no recovery
  target is set. With a target set, no statement: replay pauses at the target by default
  (`recovery_target_action = pause`), and resuming there ends recovery and promotes the standby
  (read in the PostgreSQL 19 source; S16 proves no statement is printed).
- An archive-fed standby, a recovery-conflict wait and a busy replay (0.2.0): no statement; the fix
  is configuration, waiting, or the standby's CPU and disk.
- A confirmed startup lock wait and a long standby query that is only a suspect: **not in 0.1.0** or 0.2.0.
  No cancel statement is printed. The lock wait is certain and the long query is a suspect, but a
  bounded cancel fixture and an Act decision are later work; cancelling is not a fix for a network or
  replay-I/O cause.
- A stopped WAL receiver: no SQL. The note names the receiver state and says the fix is on the
  connection or the primary; the tool does not pretend a statement exists.
- A configured `recovery_min_apply_delay`: no SQL. The note names the setting and says the lag is
  intended; removing it is a configuration change, not a fix.
- An inactive physical slot: restart the standby, or, only if it is gone for good,
  `SELECT pg_drop_replication_slot('<slot>');`. Cost: the standby must be rebuilt from a fresh base
  backup, and the tool cannot establish that it will not return.
- Primary-side replay lag: no SQL. The command points at the standby-side `lag_cause()`; the cause is
  not established from the primary.

## What it reads, and what it cannot see

On the primary: `pg_stat_replication`, `pg_replication_slots`, `pg_current_wal_lsn()`, and
`pg_stat_activity` for the walsender. On the standby: `pg_is_in_recovery()`,
`pg_last_wal_receive_lsn()`, `pg_last_wal_replay_lsn()`, `pg_stat_wal_receiver`,
`pg_stat_database_conflicts`, `pg_stat_activity`, `pg_locks` for the granted conflicting lock, and
`pg_settings` for the standby delay settings. It reads no table data, no statistics from another
node, no log and no operating system metric. It never selects `pg_stat_wal_receiver.conninfo`,
`sender_host` or `sender_port`.

v0.1 is read-only: it keeps no history table, no alert state and no sampler, and writes nothing.

**Not established, and said so in the output:**

- **Why the primary's standby is replaying slowly.** The primary has `replay_lag`, not the standby's
  conflicts or long queries. It says to run the standby-side Diagnose.
- **Why the standby is behind when replay is not blocked.** A long query is a suspect; the server log
  would name a conflict. Replay CPU and I/O are invisible without the operating system.
- **Network against standby write.** `write_lag` and `flush_lag` show where WAL stopped, not whether the
  cause is the network, the standby's disk, or its CPU.
- **A disconnected standby's future.** A slot and its retained WAL are visible; whether the standby
  will return, and how long it will take to catch up, are not.
- **A cumulative conflict count.** `pg_stat_database_conflicts` counts past cancellations; it is not a
  current cause without a series, and v0.1 keeps no series.
- **When a cause started.** v0.1 has no history; it answers the current view only. Review is v0.2.
- **A null or missing reply.** No `replay_lag` is not established, never zero.
- **Masked replication statistics.** Without `pg_read_all_stats`, the walsender LSNs and receiver
  state can be masked while the row count is visible. The reader then returns `stats are masked` with
  certainty `not measured` and the reason; it never says caught up or names a stopped receiver.
- **Multiple or cascading standbys.** The tool reports the rows the node can see; it has no topology
  and no cross-node fan-out.
- **Logical replication, promotion and failover.** Out of scope.

## Grants

Install needs a superuser for `CREATE EXTENSION` on the primary. The standby needs no install grant:
the objects arrive through WAL, and the read-only server refuses `CREATE EXTENSION` there.

| Object or role | Grant | Why | Without it |
|---|---|---|---|
| `CREATE EXTENSION` | superuser, primary only | writes the extension files and catalog rows | install refused |
| monitoring role | `pg_read_all_stats` or membership in `pg_monitor` | see other roles' sessions and the replication details the report needs | rows that depend on another session say `not established` |
| `lag_cause()`, `lag_cause_text()`, `lag_cause_command()` | `EXECUTE` to the reader role; `REVOKE ALL ... FROM PUBLIC` | the read-only interface | refused |
| the same functions on the standby | the same `EXECUTE` grant, which arrives with the extension through WAL | the standby must be queried directly | refused |
| `pg_replication_slots`, `pg_locks`, `pg_stat_database_conflicts` | readable by any role | the catalog data the report reads | not applicable |
| tables and write grants | none | v0.1 has no table, sampler or alert state and writes nothing | not applicable |

Nothing is `SECURITY DEFINER`; every function runs with the caller's rights. A reader without
`pg_read_all_stats` can still see its own sessions and the catalog rows that are open to all, and the
report marks the fields it cannot establish rather than omitting them silently.

## The fixture and the scenarios

One primary and one asynchronous physical standby per major, 14 to 18 and 19.0 when listed, from the
family replication scaffold: unique names and a label, an internal network, removal by exact name,
no prune and no broad selector. Install the extension on the primary and prove the functions are
readable on the standby through WAL.

The scenario list is in [`scenarios.md`](scenarios.md). It maps each case to a scaffold scenario where
one exists and names the cases the current scaffold does not provide. A case that cannot be formed is
`not_measured` with the reason; it is never a pass. The fixture asserts the side, the diagnosis, the
certainty and the Act cost, not only that a row exists. The history, prune and alert cases return in
v0.2 and are not part of the v0.1 fixture.

## The one risk

**Cancelling the wrong query, or dropping a slot that is still needed.** A long standby query is only a
suspect; the real cause can be the network, the standby's disk, or replay I/O. The mitigation is the
certainty column: a confirmed lock wait and a suspect are labelled but get no cancel command in
0.1.0, a slot drop states the rebuild cost, and the tool never runs anything automatically.

## Deferred to v0.2: Detect and Review

Detect and Review are **not in v0.1**. v0.1 proves the diagnosis and the command first. A sampler,
history, pruner, senders and alert state are more code than the Diagnose/Act split and prove no cause.
The hot standby is read-only, so a stateful sender or history table cannot run there; a primary-only
lag alert would see the lag number but not the standby's conflicts or long queries, which is exactly
the cause this tool exists to name. A record of every lag episode also needs its own retention and
privacy decision.

The v0.2 proposal is the one in the earlier version of this note: `lag_cause_sample()`, `lag_cause_history` and
`lag_cause_prune()` on the primary, the fixed 30-second and 5-minute rungs, the disconnected-slot
alert, subject `standby <slot> <cause>`, and the family payload and grants. How to cover the
standby-side cause without writing on the standby is the first v0.2 design question.

## Candidates for 0.3.0

Researched on 2026-12-29 and left out of 0.2.0 on purpose. Each is pure SQL and reads one node.

1. **A sync standby is blocking commits** (primary, 14 and later): backends waiting on `SyncRep`,
   the `sync_state` of each standby and `synchronous_standby_names`. The fix is a configuration
   change, so it is printed as advice, not a statement. The most valuable of the four.
2. **Slow standby disk and cascading standbys** (standby): `pg_stat_wal_receiver` written against
   flushed LSN, and the upstream host that shows a standby fed by another standby.
3. **Half-dead connection** (primary): `pg_stat_replication.reply_time` older than about twice
   `wal_receiver_status_interval`, or a walsender stuck in `catchup`.
4. **Replay limited by disk speed** (15 and 16 and later): `pg_stat_recovery_prefetch` and the
   startup process's I/O in `pg_stat_io`. Counters need two samples, so this waits for history.

Also still later: Detect and Review (history and alerts), below, and a cancel statement for a session
that blocks replay with a lock.

## Stages

This note and its scenario list were the approval item. The v0.1 stages below are implemented and
released as 0.1.0.

**v0.1**

1. Skeleton: control file, 0.1.0, install and uninstall scripts, grants matrix, lint, `pgxn.toml`, CI on
   14 to 18 and 19.0 when listed, and a **negative contract check**: no `NOTIFY`, no claimed
   channel, no history table.
2. Diagnose: `lag_cause()`, `lag_cause_text()`, the ranked causes, the primary/standby split, the
   certainty column and the "not established" cases; scenarios and a defects suite.
3. Act: `lag_cause_command()`, the least destructive statement and its cost, printed and never run.
4. Benchmark script with a stated fixture and a self-check; upgrade check; uninstall check; tag v0.1.

**v0.2**

5. Detect and Review, after v0.1 is released and the read-only-side design is decided.

## Out of scope

Alerts, samplers, history and pruning are out of v0.1 and deferred to v0.2, not rejected. Also out of
scope: logical replication; multiple or cascading standbys; cross-node fan-out; operating-system,
network and disk metrics; WAL volume and retention policy (`pg_wal_pressure`); the vacuum horizon a
standby holds back (`pg_bloat_cause`); synchronous replication tuning; query tuning; promotion and
failover; backup and restore; reading the server log; configurable thresholds; automatic cancel or slot
drop; lag prediction; and any host, address, `conninfo` or query text in a payload or history. The
answer is rows and text a person or a listener can read; the operator still decides.

## What was checked while writing this

Catalog column availability was checked on PostgreSQL 14 to 18; the exact columns and behaviours above
are otherwise from the PostgreSQL 18 manual and general knowledge. The scenario mapping was read
against the family replication scaffold in its current main. No replication fixture had been run when
this note was written; the scenario runs recorded afterwards, with their named gaps, are in
[`stage2-scenarios.md`](stage2-scenarios.md).

## Family contract

All objects are prefixed `lag_cause_*`. There is no custom setting; if one is added it is
`lag_cause.<setting>`.

**Optional sibling.** `pg_lock_tree` may expand the report on the standby. The documented reader is
`lock_tree_roots()`; it adds the root blocker, depth and longest wait behind the startup process's
replay wait to the basic startup-lock finding. The expanded fields are `not installed` when
`pg_lock_tree` is absent, `not supported` when it is older than 1.3.0, `not established` when the
reader's data or the caller's privilege cannot support the claim, and a measured value otherwise; zero
is a measured value, never "absent" or "cannot tell". The basic lag-cause report is complete and
identical without the sibling.

Detection is through `pg_extension` by `extname`; the namespace is read from
`pg_extension.extnamespace` joined to `pg_namespace`; the version is `pg_extension.extversion` compared
with 1.3.0. The documented function is called read-only with the caller's rights; no sibling table is
read, nothing is written, and no sibling setting is changed.

**S12 is an accepted v0.1 partial.** The v0.1 tests prove only the absent state: the basic rows are
complete with `not installed`. The older and current sibling fixtures and the installed/absent
coexist run are not part of v0.1 and are not claimed as proved; they are later fixture work. A pair
stack entry for `pg_lag_cause + pg_lock_tree` is added when both are released.
