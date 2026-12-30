# pg_lag_cause

**Why is the standby behind?**

![Terminal output of pg_lag_cause on a PostgreSQL 18 primary and standby: the primary sees WAL written but not replayed, the standby names the cause, replay is paused, and the resume command is printed with its cost.](https://github.com/apjapj/pg_incident_watch/raw/main/images/pg_lag_cause.png)

pg_lag_cause tells you why a physical standby is behind, worst cause first, from the node you run it
on. On the primary it reads the sending and slot state; on the standby it reads replay, the WAL
receiver, recovery conflicts, long queries and the locks that block replay. Each row says which side
it comes from, how certain it is, and what that side cannot see. Where one statement is proved to
help, it prints that statement with its cost; it never runs anything.

- PostgreSQL 14 or later. Pure SQL: no `shared_preload_libraries`, no restart.
- Create the extension on the primary; the standby receives it through WAL. Installing needs a
  superuser. Reading needs `EXECUTE` on its functions; `pg_read_all_stats` is optional and fills in
  other sessions' details, and rows it would need say `not measured` without it.
- A complete answer can need a run on both nodes. It never connects from one node to the other.
- Status: 0.2.0. It pins every function's `search_path`; 0.1.0 is no longer supported.

## Example

On a primary whose only standby has gone away and left its physical slot behind (PostgreSQL 18):

```sql
\t on
SELECT * FROM lag_cause_text();
```

```text
 1. no active standby [primary, certain]: the slot is inactive and no walsender is connected; whether the standby will return is not established
```

```sql
\x on
SELECT command, cost, detail FROM lag_cause_command();
```

```text
-[ RECORD 1 ]----------------------------------------------------------------------------------------------------------------------------------------------
command | SELECT pg_catalog.pg_drop_replication_slot('reporting_replica');
cost    | dropping the slot is safe only if the standby will not return; the standby must be rebuilt from a fresh base backup, and its retained WAL is released
detail  | the slot is inactive and no walsender is connected; restart the standby, or use this statement only if it is gone for good
```

`lag_cause()` returns the same findings as rows: rank, side, cause, evidence, certainty and detail.

## What it reports

On the primary:

- no active standby (an inactive slot and no walsender);
- network or standby write (the standby has not written or flushed what was sent);
- standby replay (flushed but not yet replayed).

On the standby:

- replay is paused, with the resume statement, but none when a recovery target is set, because
  resuming there ends recovery and promotes the standby;
- replay is fed from the archive (`restore_command`), not streaming;
- replay is deliberately delayed (`recovery_min_apply_delay`);
- replay blocked by a lock, with the session that holds it;
- replay waiting on a recovery conflict with standby queries, or busy applying WAL (a suspect), from
  the startup process's wait event;
- a long query as a suspect, and recovery conflicts that have occurred;
- the WAL receiver not streaming, including a receiver that says `streaming` but has gone quiet;
- replay behind receive.

On PostgreSQL 19 the standby rows also say since when replay has been behind (from
`pg_stat_recovery`), and whether that is longer than `max_standby_streaming_delay`.

When a reading is masked by missing privileges, or the replay state cannot be read, a row says so
instead of reporting the standby as caught up. A command is printed only for the inactive slot and
a paused replay with no recovery target; a suspect or unproved cause gets no command.

## Install

From PGXN:

```bash
pgxn install pg_lag_cause
```

Or from source, on every server that will run it:

```bash
git clone https://github.com/apjapj/pg_lag_cause.git
cd pg_lag_cause
sudo make install
```

Then, on the primary:

```sql
CREATE EXTENSION pg_lag_cause;
GRANT EXECUTE ON FUNCTION lag_cause(), lag_cause_text(), lag_cause_command(),
    lag_cause_lock_tree_state() TO monitoring;
```

`lag_cause()` calls `lag_cause_lock_tree_state()` with your rights, so it needs the grant too. The
grants reach the standby through WAL with the extension. The grants matrix is in
[INSTALL.md](INSTALL.md). The design, with what each side can and cannot see, is in
[docs/design.md](docs/design.md), and the scenarios behind each cause are in
[docs/scenarios.md](docs/scenarios.md).

<!-- BEGIN family section: generated from scripts/family.toml by scripts/family-section.py; edit the list, not this text -->
## The family

pg_lag_cause is one of a family of small, pure-SQL PostgreSQL extensions. Each one answers one question and installs on its own. Any combination can share a database. The family at the time of this release:

| Extension | Question it answers |
|---|---|
| [pg_lock_tree](https://github.com/apjapj/pg_lock_tree) | What is stuck right now? |
| [pg_bloat_cause](https://github.com/apjapj/pg_bloat_cause) | What is keeping dead rows from being cleaned up? |
| [pg_limit_runway](https://github.com/apjapj/pg_limit_runway) | Which hard limit will we hit next, and when? |
| [pg_migration_guard](https://github.com/apjapj/pg_migration_guard) | Will this change lock production? |
| [pg_config_risk](https://github.com/apjapj/pg_config_risk) | Which setting is putting my data at risk? |
| [pg_query_regress](https://github.com/apjapj/pg_query_regress) | What got slower since yesterday? |
| [pg_index_waste](https://github.com/apjapj/pg_index_waste) | Which indexes cost more than they give? |
| [pg_slow_cause](https://github.com/apjapj/pg_slow_cause) | What in this plan is making the query slow? |
| [pg_wal_pressure](https://github.com/apjapj/pg_wal_pressure) | Why is WAL piling up? |
| **pg_lag_cause** (this extension) | Why is the standby behind? |
| [pg_upgrade_ready](https://github.com/apjapj/pg_upgrade_ready) | What will break when I upgrade? |
| [pg_privilege_drift](https://github.com/apjapj/pg_privilege_drift) | Who can do more than they should? |
| [pg_connection_cause](https://github.com/apjapj/pg_connection_cause) | Who is using all the connections? |
| [pg_corruption_scope](https://github.com/apjapj/pg_corruption_scope) | What is damaged, and how far does it go? |

The current list, the shared alert format and the reference listener are in [pg_incident_watch](https://github.com/apjapj/pg_incident_watch). That repository also has the script that installs the extensions together in one database and runs their tests.
<!-- END family section -->

## Development

```bash
make lint              # database-free checks
make prove             # pgTAP, against a database with the extension installed
make scenarios PG=18   # the primary and standby scenarios, in Docker
make check-upgrade     # fresh install and ALTER EXTENSION UPDATE agree
make check-uninstall   # DROP EXTENSION and the script pair leave no objects
```

Each recorded defect in `defects/` is re-applied by `scripts/check-defects.sh` to prove that the test
which caught it still fails.
