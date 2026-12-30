#!/usr/bin/env bash
# ci/scenarios.sh <postgres major>: run the v0.1 Diagnose scenarios on a physical standby.
#
# One primary and one asynchronous physical standby per fixture, built with pg_basebackup -X stream
# -R in this job's own container. Each fixture uses its own temporary directories and ports and is
# removed by exact path; nothing is pruned and no object is selected by pattern.
#
# S0 to S6, S11 to S13 and S15 to S18 are proved here. S7 to S10 are measured by the external family fixtures;
# without FAMILY_FIXTURES_DIR this script only points at docs/s7-s10-evidence.md. It does not print a
# pass for those fixtures.
set -euo pipefail

major=${1:?usage: ci/scenarios.sh <postgres major>}
major_num=${major%%rc*}
major_num=${major_num%%beta*}
bindir=$(pg_config --bindir)

if [ "$(id -u)" = 0 ]; then
    exec runuser -u postgres -- "$0" "$@"
fi

base=$(mktemp -d "/tmp/pg_lag_cause-scenarios-${major}.XXXXXX")
socket="$base/socket"
mkdir -p "$socket"
clusters=()
reader_pid=""

cleanup() {
    if [ -n "$reader_pid" ]; then
        kill "$reader_pid" >/dev/null 2>&1 || true
    fi
    for dir in "${clusters[@]}"; do
        "$bindir/pg_ctl" -D "$dir" -m immediate -w -t 20 stop >/dev/null 2>&1 || true
    done
    rm -rf "$base"
}
trap cleanup EXIT

PSQL=("$bindir/psql" -X -q -v ON_ERROR_STOP=1 -U postgres -h "$socket")

q() {
    "${PSQL[@]}" -p "$1" -d postgres -tAc "$2"
}

sql() {
    "${PSQL[@]}" -p "$1" -d postgres -c "$2"
}

pass() {
    echo "PASS  PG $major: $1"
}

fail() {
    echo "FAIL  PG $major: $1" >&2
    exit 1
}

expect_eq() {
    [ "$1" = "$2" ] || fail "$3 (got '$1', expected '$2')"
}

stop_clusters() {
    for dir in "${clusters[@]}"; do
        "$bindir/pg_ctl" -D "$dir" -m fast -w -t 20 stop >/dev/null 2>&1 || true
    done
    clusters=()
}

start_primary() {
    local dir=$1 port=$2
    "$bindir/initdb" -D "$dir" -A trust --no-locale >/dev/null ||
        fail "initdb could not create the primary at $dir"
    cat >> "$dir/postgresql.conf" <<CONF
port = $port
listen_addresses = ''
unix_socket_directories = '$socket'
wal_level = replica
max_wal_senders = 10
max_replication_slots = 4
fsync = off
synchronous_commit = off
CONF
    "$bindir/pg_ctl" -D "$dir" -l "$dir.log" -w -t 60 start >/dev/null ||
        fail "the primary on port $port did not start"
    clusters+=("$dir")
}

start_standby() {
    local pport=$1 sdir=$2 sport=$3 extra=${4:-}
    "$bindir/pg_basebackup" -h "$socket" -p "$pport" -U postgres -D "$sdir" \
        -X stream -R -c fast >/dev/null ||
        fail "pg_basebackup could not build the standby"
    cat >> "$sdir/postgresql.conf" <<CONF
port = $sport
listen_addresses = ''
unix_socket_directories = '$socket'
hot_standby = on
$extra
CONF
    "$bindir/pg_ctl" -D "$sdir" -l "$sdir.log" -w -t 60 start >/dev/null ||
        fail "the standby on port $sport did not start"
    clusters+=("$sdir")
}

wait_in_recovery() {
    local sport=$1
    for _ in $(seq 1 120); do
        [ "$(q "$sport" 'SELECT pg_is_in_recovery()' 2>/dev/null || true)" = "t" ] && return 0
        sleep 0.25
    done
    fail "the standby did not reach recovery"
}

wait_replay() {
    local sport=$1
    for _ in $(seq 1 160); do
        local receive replay
        receive=$(q "$sport" 'SELECT pg_last_wal_receive_lsn()' 2>/dev/null || true)
        replay=$(q "$sport" 'SELECT pg_last_wal_replay_lsn()' 2>/dev/null || true)
        if [ -n "$receive" ] && [ "$receive" = "$replay" ]; then
            return 0
        fi
        sleep 0.25
    done
    fail "the standby did not replay to the received LSN"
}

wait_lag() {
    local sport=$1
    for _ in $(seq 1 120); do
        local receive replay
        receive=$(q "$sport" 'SELECT pg_last_wal_receive_lsn()' 2>/dev/null || true)
        replay=$(q "$sport" 'SELECT pg_last_wal_replay_lsn()' 2>/dev/null || true)
        if [ -n "$receive" ] && [ -n "$replay" ] && [ "$receive" != "$replay" ]; then
            return 0
        fi
        sleep 0.1
    done
    fail "the standby did not show a receive/replay gap"
}

wait_no_finding() {
    local port=$1
    for _ in $(seq 1 80); do
        [ "$(q "$port" 'SELECT count(*) FROM lag_cause()' 2>/dev/null || true)" = "0" ] && return 0
        sleep 0.25
    done
    return 1
}

wait_no_command() {
    local port=$1
    for _ in $(seq 1 80); do
        [ "$(q "$port" 'SELECT count(*) FROM lag_cause_command() WHERE command IS NOT NULL' 2>/dev/null || true)" = "0" ] && return 0
        sleep 0.25
    done
    return 1
}

# ---------------------------------------------------------------- P1: S0, S1, S2, S11, S12, S13
p1=$((57000 + major_num * 10))
s1=$((p1 + 1))
start_primary "$base/p1" "$p1"
sql "$p1" 'CREATE EXTENSION pg_lag_cause' >/dev/null
sql "$p1" 'CREATE EXTENSION pgtap' >/dev/null
sql "$p1" 'CREATE TABLE t (id integer, v integer); INSERT INTO t VALUES (1, 1), (2, 2)' >/dev/null
sql "$p1" 'CREATE ROLE lag_cause_reader; CREATE ROLE lag_cause_reader_stats; CREATE ROLE lag_cause_no_grant' >/dev/null
sql "$p1" "GRANT EXECUTE ON FUNCTION lag_cause(), lag_cause_text(), lag_cause_command(), lag_cause_lock_tree_state() TO lag_cause_reader, lag_cause_reader_stats" >/dev/null
sql "$p1" 'GRANT pg_read_all_stats TO lag_cause_reader_stats' >/dev/null

start_standby "$p1" "$base/s1" "$s1"
wait_in_recovery "$s1"
wait_replay "$s1"

expect_eq "$(q "$p1" "SELECT to_regprocedure('lag_cause()') IS NOT NULL")" "t" \
    "S0 primary has lag_cause()"
expect_eq "$(q "$s1" "SELECT to_regprocedure('lag_cause()') IS NOT NULL")" "t" \
    "S0 standby received lag_cause() through WAL"
if "${PSQL[@]}" -p "$s1" -d postgres -c 'CREATE EXTENSION pg_lag_cause' >/dev/null 2>&1; then
    fail "S0 the standby accepted CREATE EXTENSION"
fi
pass "S0 install and visibility"

wait_no_finding "$p1" || fail "S1 caught-up primary reported a finding"
wait_no_finding "$s1" || fail "S1 caught-up standby reported a finding"
wait_no_command "$p1" || fail "S1 a caught-up primary reported a command"
wait_no_command "$s1" || fail "S1 a caught-up standby reported a command"
expect_eq "$(q "$p1" 'SELECT count(*) FROM lag_cause_command() WHERE command IS NOT NULL')" "0" \
    "S1 a caught-up primary has no command"
expect_eq "$(q "$s1" 'SELECT count(*) FROM lag_cause_command() WHERE command IS NOT NULL')" "0" \
    "S1 a caught-up standby has no command"
pass "S1 caught up"

sleep 2
wait_no_finding "$s1" || fail "S2 an old last-replay timestamp was reported as lag"
pass "S2 idle old timestamp"

wait_no_finding "$p1" || fail "S11 the primary was not caught up before the grant checks"
wait_no_finding "$s1" || fail "S11 the standby was not caught up before the grant checks"
wait_no_command "$p1" || fail "S11 the primary reported a command before the grant checks"
expect_eq "$(q "$p1" 'SET ROLE lag_cause_reader; SELECT count(*) >= 0 FROM lag_cause()')" "t" \
    "S11 a granted reader can call lag_cause()"
expect_eq "$(q "$s1" 'SET ROLE lag_cause_reader_stats; SELECT count(*) >= 0 FROM lag_cause()')" "t" \
    "S11 a reader with pg_read_all_stats can call lag_cause() on the standby"
expect_eq "$(q "$p1" 'SET ROLE lag_cause_reader; SELECT count(*) >= 0 FROM lag_cause_command()')" "t" \
    "S11 a granted reader can call lag_cause_command()"
if "${PSQL[@]}" -p "$p1" -d postgres -c \
        'SET ROLE lag_cause_no_grant; SELECT count(*) FROM lag_cause()' >/dev/null 2>&1; then
    fail "S11 a role with no grant called lag_cause()"
fi
if "${PSQL[@]}" -p "$p1" -d postgres -c \
        'SET ROLE lag_cause_no_grant; SELECT count(*) FROM lag_cause_command()' >/dev/null 2>&1; then
    fail "S11 a role with no grant called lag_cause_command()"
fi
pass "S11 grants"

case "$(q "$p1" 'SELECT state FROM lag_cause_lock_tree_state()')" in
    'not installed'|'not supported'|'measured') ;;
    *) fail "S12 the lock_tree state is not a documented state" ;;
esac
pass "S12 lock_tree state (absent/older/current is reported, never guessed)"
stop_clusters

# ---------------------------------------------------------------- P5: S3, S4
p5=$((57000 + major_num * 10 + 2))
s5=$((p5 + 1))
start_primary "$base/p5" "$p5"
sql "$p5" 'CREATE EXTENSION pg_lag_cause' >/dev/null
sql "$p5" 'CREATE TABLE t (id integer, v integer)' >/dev/null
sql "$p5" 'CREATE ROLE lag_cause_masked; GRANT EXECUTE ON FUNCTION lag_cause(), lag_cause_text(), lag_cause_command(), lag_cause_lock_tree_state() TO lag_cause_masked' >/dev/null
start_standby "$p5" "$base/s5" "$s5" "recovery_min_apply_delay = '5s'"
wait_in_recovery "$s5"
sql "$p5" 'INSERT INTO t VALUES (1, 1)' >/dev/null
wait_lag "$s5"

for _ in $(seq 1 120); do
    primary_cause=$(q "$p5" "SELECT cause FROM lag_cause() WHERE side = 'primary' AND certainty = 'not established' AND cause IN ('standby replay', 'network or standby write') LIMIT 1" 2>/dev/null || true)
    [ -n "$primary_cause" ] && break
    sleep 0.25
done
[ -n "${primary_cause:-}" ] || fail "S3 the primary did not report an unexplained primary-side row"
expect_eq "$(q "$p5" "SELECT certainty FROM lag_cause_command() WHERE cause = 'standby replay' LIMIT 1")" \
    "not established" "S3 a primary replay has no command"
expect_eq "$(q "$p5" "SELECT count(*) FROM lag_cause_command() WHERE cause = 'standby replay' AND command IS NOT NULL")" \
    "0" "S3 the primary replay command is null"
pass "S3 primary replay is not established"

expect_eq "$(q "$s5" "SELECT certainty FROM lag_cause() WHERE cause = 'replay is deliberately delayed' LIMIT 1")" \
    "measured configuration" "S4 the configured delay is measured configuration"
expect_eq "$(q "$s5" "SELECT lag_cause_text() LIKE '%deliberately delayed%'")" "t" \
    "S4 the text renderer names the configured delay"
expect_eq "$(q "$s5" "SELECT certainty FROM lag_cause_command() WHERE cause = 'replay is deliberately delayed' LIMIT 1")" \
    "measured configuration" "S4 a configured delay has measured configuration certainty"
expect_eq "$(q "$s5" "SELECT count(*) FROM lag_cause_command() WHERE cause = 'replay is deliberately delayed' AND command IS NOT NULL")" \
    "0" "S4 a configured delay has no command"
delay_before=$(q "$s5" "SELECT setting FROM pg_settings WHERE name = 'recovery_min_apply_delay'")
"${PSQL[@]}" -p "$s5" -d postgres -c 'SELECT * FROM lag_cause_command()' >/dev/null
delay_after=$(q "$s5" "SELECT setting FROM pg_settings WHERE name = 'recovery_min_apply_delay'")
expect_eq "$delay_after" "$delay_before" "S4 the command call did not change the delay setting"
"${PSQL[@]}" -p "$p5" -d postgres -v ON_ERROR_STOP=1 -f test/replication/06_masked_primary.sql >/dev/null
"${PSQL[@]}" -p "$s5" -d postgres -v ON_ERROR_STOP=1 -f test/replication/07_masked_standby.sql >/dev/null
pass "S14 masked stats are not measured"
stop_clusters

# ---------------------------------------------------------------- P8: S5
p8=$((57000 + major_num * 10 + 4))
s8=$((p8 + 1))
start_primary "$base/p8" "$p8"
sql "$p8" 'CREATE EXTENSION pg_lag_cause' >/dev/null
"$bindir/pg_basebackup" -h "$socket" -p "$p8" -U postgres -D "$base/s8" \
    -X stream -R -c fast -C -S lag_cause_slot >/dev/null ||
    fail "S5 pg_basebackup with a slot failed"
cat >> "$base/s8/postgresql.conf" <<CONF
port = $s8
listen_addresses = ''
unix_socket_directories = '$socket'
hot_standby = on
primary_slot_name = 'lag_cause_slot'
CONF
"$bindir/pg_ctl" -D "$base/s8" -l "$base/s8.log" -w -t 60 start >/dev/null ||
    fail "S5 the slotted standby did not start"
clusters+=("$base/s8")
wait_in_recovery "$s8"
wait_replay "$s8"
"$bindir/pg_ctl" -D "$base/s8" -m fast -w -t 20 stop >/dev/null
for _ in $(seq 1 60); do
    [ "$(q "$p8" 'SELECT count(*) FROM pg_stat_replication')" = "0" ] && break
    sleep 0.25
done
expect_eq "$(q "$p8" "SELECT certainty FROM lag_cause() WHERE cause = 'no active standby' LIMIT 1")" \
    "certain" "S5 an inactive slot with no walsender is certain"
expect_eq "$(q "$p8" "SELECT count(*) FROM lag_cause_command() WHERE cause = 'no active standby' AND command LIKE '%pg_drop_replication_slot%'")" \
    "1" "S5 the disconnected slot has the drop statement"
expect_eq "$(q "$p8" "SELECT count(*) FROM lag_cause_command() WHERE cause = 'no active standby' AND cost LIKE '%rebuilt from a fresh base backup%'")" \
    "1" "S5 the drop statement carries the rebuild cost"
"${PSQL[@]}" -p "$p8" -d postgres -c 'SELECT * FROM lag_cause_command()' >/dev/null
expect_eq "$(q "$p8" "SELECT count(*) FROM pg_replication_slots WHERE slot_name = 'lag_cause_slot'")" \
    "1" "S5 the command was printed, not run: the slot still exists"
pass "S5 disconnected standby"
stop_clusters

# ---------------------------------------------------------------- P4: S6
p4=$((57000 + major_num * 10 + 6))
s4=$((p4 + 1))
start_primary "$base/p4" "$p4"
sql "$p4" 'CREATE EXTENSION pg_lag_cause' >/dev/null
sql "$p4" 'CREATE TABLE t (id integer, v integer); INSERT INTO t VALUES (1, 1), (2, 2)' >/dev/null
start_standby "$p4" "$base/s4" "$s4" "max_standby_streaming_delay = '1s'
max_standby_archive_delay = '1s'
hot_standby_feedback = off"
wait_in_recovery "$s4"
wait_replay "$s4"

"${PSQL[@]}" -p "$s4" -d postgres -c \
    'BEGIN; SELECT count(*) FROM t; SELECT pg_sleep(10);' >"$base/reader.out" 2>"$base/reader.err" &
reader_pid=$!
sleep 1
sql "$p4" 'ALTER TABLE t ADD COLUMN c integer' >/dev/null ||
    fail "S6 the primary refused the table DDL"
for _ in $(seq 1 120); do
    conflicts=$(q "$s4" 'SELECT coalesce(sum(confl_tablespace + confl_lock + confl_snapshot + confl_bufferpin + confl_deadlock), 0) FROM pg_stat_database_conflicts WHERE datname = current_database()' 2>/dev/null || true)
    [ "${conflicts:-0}" -gt 0 ] 2>/dev/null && break
    sleep 0.25
done
wait "$reader_pid" 2>/dev/null || true
reader_pid=""
expect_eq "$(q "$s4" "SELECT certainty FROM lag_cause() WHERE cause = 'replay conflicts have occurred' LIMIT 1")" \
    "past event" "S6 a replay conflict is a past event, not the current cause"
expect_eq "$(q "$s4" "SELECT count(*) FROM lag_cause_command() WHERE cause = 'replay conflicts have occurred' AND command IS NOT NULL")" \
    "0" "S6 a past event has no command"
pass "S6 replay conflict"
stop_clusters

# ---------------------------------------------------------------- P9: S15 paused replay (0.2.0)
p9=$((57000 + major_num * 10 + 8))
s9=$((p9 + 1))
start_primary "$base/p9" "$p9"
sql "$p9" 'CREATE EXTENSION pg_lag_cause' >/dev/null
sql "$p9" 'CREATE TABLE t (id integer, v integer)' >/dev/null
start_standby "$p9" "$base/s9" "$s9"
wait_in_recovery "$s9"
# Stream and replay one transaction first: PG 19's current_chunk_start_time is set only when replay
# has caught up with streamed WAL, and stays NULL on a standby that has streamed nothing yet.
sql "$p9" 'INSERT INTO t VALUES (0, 0)' >/dev/null
for _ in $(seq 1 120); do
    [ "$(q "$s9" 'SELECT count(*) FROM t' 2>/dev/null || true)" = "1" ] && break
    sleep 0.25
done
expect_eq "$(q "$s9" 'SELECT count(*) FROM t')" "1" "S15 the standby replayed the first row"
if [ "$major_num" -ge 19 ]; then
    for _ in $(seq 1 40); do
        [ "$(q "$s9" 'SELECT current_chunk_start_time IS NOT NULL FROM pg_stat_recovery')" = "t" ] && break
        sleep 0.25
    done
fi
sql "$s9" 'SELECT pg_wal_replay_pause()' >/dev/null
for _ in $(seq 1 80); do
    [ "$(q "$s9" 'SELECT pg_get_wal_replay_pause_state()')" = "paused" ] && break
    sleep 0.25
done
sql "$p9" 'INSERT INTO t SELECT g, g FROM generate_series(1, 1000) g' >/dev/null
wait_lag "$s9"
expect_eq "$(q "$s9" "SELECT certainty FROM lag_cause() WHERE cause = 'replay is paused'")" \
    "certain" "S15 a paused replay is certain"
expect_eq "$(q "$s9" "SELECT count(*) FROM lag_cause() WHERE cause IN ('replay behind receive', 'replay is busy applying WAL')")" \
    "0" "S15 the pause explains the gap: no unexplained replay row"
expect_eq "$(q "$s9" "SELECT command FROM lag_cause_command() WHERE cause = 'replay is paused'")" \
    "SELECT pg_catalog.pg_wal_replay_resume();" "S15 the resume statement is printed"
expect_eq "$(q "$s9" "SELECT pg_get_wal_replay_pause_state()")" "paused" \
    "S15 the command was printed, not run: replay is still paused"
if [ "$major_num" -ge 19 ]; then
    expect_eq "$(q "$s9" "SELECT evidence LIKE '%replay has been behind since%' FROM lag_cause() WHERE cause = 'replay is paused'")" \
        "t" "S15 PG 19 says since when replay has been behind"
else
    expect_eq "$(q "$s9" "SELECT evidence LIKE '%behind since%' FROM lag_cause() WHERE cause = 'replay is paused'")" \
        "f" "S15 before PG 19 no behind-since time is invented"
fi
sql "$s9" 'SELECT pg_wal_replay_resume()' >/dev/null
wait_replay "$s9"
wait_no_finding "$s9" || fail "S15 the resumed standby still reported a finding"
pass "S15 paused replay"
stop_clusters

# ---------------------------------------------------------------- P10: S16 paused at a recovery target
p10=$((57100 + major_num * 10))
s10=$((p10 + 1))
start_primary "$base/p10" "$p10"
sql "$p10" 'CREATE EXTENSION pg_lag_cause' >/dev/null
sql "$p10" 'CREATE TABLE t (id integer, v integer)' >/dev/null
"$bindir/pg_basebackup" -h "$socket" -p "$p10" -U postgres -D "$base/s10" -X stream -R -c fast >/dev/null ||
    fail "S16 pg_basebackup failed"
sql "$p10" 'INSERT INTO t VALUES (1, 1)' >/dev/null
target=$(q "$p10" 'SELECT pg_current_wal_insert_lsn()')
sql "$p10" 'INSERT INTO t SELECT g, g FROM generate_series(2, 1000) g' >/dev/null
sql "$p10" 'SELECT pg_switch_wal()' >/dev/null
cat >> "$base/s10/postgresql.conf" <<CONF
port = $s10
listen_addresses = ''
unix_socket_directories = '$socket'
hot_standby = on
recovery_target_lsn = '$target'
recovery_target_action = 'pause'
CONF
"$bindir/pg_ctl" -D "$base/s10" -l "$base/s10.log" -w -t 60 start >/dev/null ||
    fail "S16 the targeted standby did not start"
clusters+=("$base/s10")
wait_in_recovery "$s10"
for _ in $(seq 1 120); do
    [ "$(q "$s10" 'SELECT pg_get_wal_replay_pause_state()' 2>/dev/null || true)" = "paused" ] && break
    sleep 0.25
done
expect_eq "$(q "$s10" 'SELECT pg_get_wal_replay_pause_state()')" "paused" \
    "S16 the fixture paused at its recovery target"
expect_eq "$(q "$s10" "SELECT certainty FROM lag_cause() WHERE cause = 'replay is paused'")" \
    "certain" "S16 the pause at a target is certain"
expect_eq "$(q "$s10" "SELECT evidence LIKE '%recovery target set: recovery_target_lsn=%' FROM lag_cause() WHERE cause = 'replay is paused'")" \
    "t" "S16 the evidence names the recovery target"
expect_eq "$(q "$s10" "SELECT count(*) FROM lag_cause_command() WHERE cause = 'replay is paused' AND command IS NULL AND cost LIKE '%promotes this standby%'")" \
    "1" "S16 no resume statement at a recovery target; the cost names the promotion"
expect_eq "$(q "$s10" 'SELECT pg_is_in_recovery()')" "t" "S16 the node is still a standby"
pass "S16 paused at a recovery target"
stop_clusters

# ---------------------------------------------------------------- P11: S17 archive-only standby
p11=$((57100 + major_num * 10 + 2))
s11=$((p11 + 1))
mkdir -p "$base/archive"
start_primary "$base/p11" "$p11"
cat >> "$base/p11/postgresql.conf" <<CONF
archive_mode = on
archive_command = 'cp %p $base/archive/%f'
CONF
"$bindir/pg_ctl" -D "$base/p11" -l "$base/p11.log" -w -t 60 restart >/dev/null ||
    fail "S17 the archiving primary did not restart"
sql "$p11" 'CREATE EXTENSION pg_lag_cause' >/dev/null
"$bindir/pg_basebackup" -h "$socket" -p "$p11" -U postgres -D "$base/s11" -X stream -c fast >/dev/null ||
    fail "S17 pg_basebackup failed"
touch "$base/s11/standby.signal"
cat >> "$base/s11/postgresql.conf" <<CONF
port = $s11
listen_addresses = ''
unix_socket_directories = '$socket'
hot_standby = on
primary_conninfo = ''
restore_command = 'cp $base/archive/%f %p'
CONF
"$bindir/pg_ctl" -D "$base/s11" -l "$base/s11.log" -w -t 60 start >/dev/null ||
    fail "S17 the archive-only standby did not start"
clusters+=("$base/s11")
wait_in_recovery "$s11"
sql "$p11" 'SELECT pg_switch_wal()' >/dev/null
for _ in $(seq 1 120); do
    got=$(q "$s11" "SELECT certainty FROM lag_cause() WHERE cause = 'replay is fed from the archive'" 2>/dev/null || true)
    [ "$got" = "certain" ] && break
    sleep 0.25
done
expect_eq "${got:-}" "certain" "S17 an archive-only standby is named, certain"
expect_eq "$(q "$s11" "SELECT evidence LIKE '%primary_conninfo is empty%' FROM lag_cause() WHERE cause = 'replay is fed from the archive'")" \
    "t" "S17 the evidence says primary_conninfo is empty, not its value"
expect_eq "$(q "$s11" "SELECT count(*) FROM lag_cause() WHERE cause IN ('WAL receiver not streaming', 'replay state not established')")" \
    "0" "S17 no receiver or missing-state row for a standby that is archive-only by design"
expect_eq "$(q "$s11" "SELECT count(*) FROM lag_cause_command() WHERE cause = 'replay is fed from the archive' AND command IS NULL")" \
    "1" "S17 no statement for an archive-fed standby"
pass "S17 archive-only standby"
stop_clusters

# ---------------------------------------------------------------- P12: S18 replay waits on a snapshot conflict
p12=$((57100 + major_num * 10 + 4))
s12=$((p12 + 1))
start_primary "$base/p12" "$p12"
sql "$p12" 'CREATE EXTENSION pg_lag_cause' >/dev/null
sql "$p12" 'CREATE TABLE t (id integer, v integer) WITH (autovacuum_enabled = off); INSERT INTO t SELECT g, g FROM generate_series(1, 1000) g' >/dev/null
start_standby "$p12" "$base/s12" "$s12" "max_standby_streaming_delay = '60s'
hot_standby_feedback = off"
wait_in_recovery "$s12"
wait_replay "$s12"
"${PSQL[@]}" -p "$s12" -d postgres -c \
    'BEGIN ISOLATION LEVEL REPEATABLE READ; SELECT count(*) FROM t; SELECT pg_sleep(30);' \
    >"$base/reader12.out" 2>"$base/reader12.err" &
reader_pid=$!
sleep 1
sql "$p12" 'DELETE FROM t' >/dev/null
sql "$p12" 'VACUUM (TRUNCATE false) t' >/dev/null
sql "$p12" 'INSERT INTO t SELECT g, g FROM generate_series(1, 1000) g' >/dev/null
got=""
for _ in $(seq 1 120); do
    got=$(q "$s12" "SELECT certainty FROM lag_cause() WHERE cause = 'replay waits on a recovery conflict'" 2>/dev/null || true)
    [ "$got" = "certain" ] && break
    sleep 0.25
done
expect_eq "$got" "certain" "S18 replay waiting on a snapshot conflict is certain"
expect_eq "$(q "$s12" "SELECT evidence LIKE '%RecoveryConflictSnapshot%' FROM lag_cause() WHERE cause = 'replay waits on a recovery conflict'")" \
    "t" "S18 the evidence names the startup wait event"
expect_eq "$(q "$s12" "SELECT count(*) FROM lag_cause() WHERE cause = 'replay behind receive'")" \
    "0" "S18 the conflict explains the gap: no unexplained replay row"
expect_eq "$(q "$s12" "SELECT count(*) FROM lag_cause_command() WHERE cause = 'replay waits on a recovery conflict' AND command IS NULL")" \
    "1" "S18 no statement for a conflict wait"
if [ "$major_num" -ge 19 ]; then
    expect_eq "$(q "$s12" "SELECT evidence LIKE '%replay has been behind since%' FROM lag_cause() WHERE cause = 'replay waits on a recovery conflict'")" \
        "t" "S18 PG 19 says since when replay has been behind"
fi
kill "$reader_pid" >/dev/null 2>&1 || true
wait "$reader_pid" 2>/dev/null || true
reader_pid=""
pass "S18 replay waits on a recovery conflict"
stop_clusters

# ---------------------------------------------------------------- S7 to S10: family fixtures
# These four need Docker fixtures for a second peer and, for S10, a proxy. When the shared fixture
# checkout is available, run them for this major. Otherwise point at the committed evidence; do not
# print a pass for a fixture that was not run here.
fixtures=${FAMILY_FIXTURES_DIR:-}
if [ -n "$fixtures" ] && [ -d "$fixtures/scripts/replication-fixtures" ]; then
    for fixture in s7 s8 s9 s10; do
        RUN_ID="scenarios-${major}-${fixture}-$$" PG_MAJOR="$major" PG_LAG_CAUSE_DIR="${PWD}"             "$fixtures/scripts/replication-fixtures/${fixture}.sh" || fail "S${fixture#s} fixture failed on PG $major"
    done
else
    echo "S7-S10 PG $major: external family-fixture evidence, not rerun here; see docs/s7-s10-evidence.md (set FAMILY_FIXTURES_DIR to rerun)"
fi
echo "PASS  PG $major: S13 matrix cell completed"
