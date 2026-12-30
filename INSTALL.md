# Installing pg_lag_cause

**For: whoever installs it and whoever grants a reader access to it.**

## Requirements

| | |
|---|---|
| PostgreSQL | **14 or later.** |
| Preloaded libraries | None. Pure SQL, no restart. |
| Privileges to install | A superuser, for `CREATE EXTENSION` on the primary. |
| Reads | `pg_stat_replication`, `pg_replication_slots`, `pg_stat_wal_receiver`, `pg_stat_database_conflicts`, `pg_stat_activity`, `pg_locks`, `pg_settings` and the recovery LSN functions. `pg_read_all_stats` is optional for other sessions' details. |

## Install

```bash
pgxn install pg_lag_cause
```

Or from source:

```bash
git clone https://github.com/apjapj/pg_lag_cause.git
cd pg_lag_cause
sudo make install
```

On the **primary**:

```sql
CREATE EXTENSION pg_lag_cause;
```

The standby is read-only: it cannot run `CREATE EXTENSION`, and it receives the extension's catalog
rows and function bodies through WAL. Until replay reaches the install transaction, the standby
reports the extension as not installed. The extension is per database; another database on the same
server is not seen.

The extension files must be on every server that will run the readers. Managed services that do not
allow this are not promised.

## Alternative script pair

After `make install`, the same extension can be created or removed with:

```bash
psql -f scripts/sql/install.sql
psql -f scripts/sql/uninstall.sql
```

## Grants matrix

0.2.0 creates two readers, a command function and an internal pg_lock_tree state probe that the
readers call. The command function prints a statement; it never runs one.

| Object | Grant | Why | Without it |
|---|---|---|---|
| `CREATE EXTENSION` | superuser, primary only | installs the extension files and catalog rows | refused |
| `lag_cause()`, `lag_cause_text()` | `EXECUTE` to the reader role | the ranked diagnosis and rendered text | refused |
| `lag_cause_lock_tree_state()` | `EXECUTE` to the reader role; internal | the documented sibling state that the reader rows carry | the sibling state cannot be read |
| `lag_cause_command()` | `EXECUTE` to the reader role | the least destructive proved statement and its cost; it never runs | refused |
| the same functions on the standby | the same `EXECUTE` grant, arriving through WAL | the standby must be queried directly | refused |
| `pg_read_all_stats` | reader role, optional | other sessions' details and the replication details the report needs | masked rows say `not measured` with the reason; the function does not claim caught up or a stopped receiver |
| tables and write grants | none | there is no table, sampler or alert state; nothing is written | not applicable |

No extension-owned table or function may be readable or writable by `PUBLIC`. The grant test creates
a reader role, proves an explicit `EXECUTE` grant works, proves the default `PUBLIC` grant is revoked,
proves a role with no grant is refused, and proves nothing is `SECURITY DEFINER`. Everything runs with
the caller's rights. Every function pins `search_path = pg_catalog, pg_temp`, so the caller's path
cannot redirect its catalog calls. The tool never writes a table and never runs a statement.

## Upgrade

```sql
ALTER EXTENSION pg_lag_cause UPDATE;
```

Run it on the primary; the standby receives it through WAL. The update keeps every grant. Update
from 0.1.0 soon: its functions run with the caller's `search_path` (see the CHANGELOG).

## Uninstall

```sql
DROP EXTENSION pg_lag_cause;
```

There is no history to lose.

## What it never does

It never runs a command, stores a statement, changes a setting, or connects to the other node. It
prints advice; the operator decides.
