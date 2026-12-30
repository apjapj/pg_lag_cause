-- pg_lag_cause 0.1.0: Diagnose only.
--
-- It reads the local node's view: the primary sees sending and slot state; the standby sees
-- replay, receiver, conflict, activity and lock state. It never connects to the other node, never
-- writes a table and never runs a statement. Act, Detect, Review and history are later stages.

CREATE FUNCTION @extschema@.lag_cause_lock_tree_state()
RETURNS TABLE (
    state  text,
    detail text
)
LANGUAGE plpgsql
STABLE
AS $fn$
DECLARE
    version_text text;
    schema_name  text;
    parsed       integer[];
BEGIN
    SELECT e.extversion, n.nspname
      INTO version_text, schema_name
      FROM pg_extension e
      JOIN pg_namespace n ON n.oid = e.extnamespace
     WHERE e.extname = 'pg_lock_tree';

    IF NOT FOUND THEN
        RETURN QUERY
        SELECT 'not installed'::text, 'pg_lock_tree is not installed'::text;
        RETURN;
    END IF;

    parsed := string_to_array(regexp_replace(version_text, '[^0-9.].*$', ''), '.')::integer[];
    IF parsed IS NULL OR parsed < ARRAY[1, 3, 0] THEN
        RETURN QUERY
        SELECT 'not supported'::text,
               format('pg_lock_tree %s is older than 1.3.0', version_text);
        RETURN;
    END IF;

    RETURN QUERY
    SELECT 'measured'::text,
           format('pg_lock_tree %s in schema %s; the basic report is complete without it',
                  version_text, schema_name);
END
$fn$;

CREATE FUNCTION @extschema@.lag_cause()
RETURNS TABLE (
    rank           integer,
    side           text,
    cause          text,
    evidence       text,
    certainty      text,
    detail         text,
    sibling_state  text,
    sibling_detail text
)
LANGUAGE plpgsql
STABLE
AS $fn$
DECLARE
    lock_tree_state  text;
    lock_tree_detail text;

    received_lsn   pg_lsn;
    applied_lsn    pg_lsn;
    lag_bytes      numeric;
    delay          interval;
    receiver_state text;
    receiver_last  timestamptz;
    receiver_age   interval;
    status_interval interval;
    stale_after    interval;
    startup_pid    integer;
    blockers       integer[];
    conflict_count bigint;
    evidence_text  text;
    has_stats      boolean;
BEGIN
    SELECT s.state, s.detail
      INTO lock_tree_state, lock_tree_detail
      FROM @extschema@.lag_cause_lock_tree_state() s;
    sibling_state := lock_tree_state;
    sibling_detail := lock_tree_detail;

    has_stats := pg_has_role(current_user, 'pg_read_all_stats', 'MEMBER')
                 OR current_setting('is_superuser') = 'on';

    IF NOT pg_is_in_recovery() THEN
        -- Primary side. A physical slot with no sender is the only certain disconnected signal;
        -- no slot and no sender may simply mean this primary never had a standby.
        IF NOT EXISTS (SELECT 1 FROM pg_stat_replication)
           AND EXISTS (SELECT 1 FROM pg_replication_slots
                        WHERE slot_type = 'physical' AND NOT active) THEN
            SELECT string_agg(slot_name, ', ' ORDER BY slot_name)
              INTO evidence_text
              FROM pg_replication_slots
             WHERE slot_type = 'physical' AND NOT active;
            rank := 1;
            side := 'primary';
            cause := 'no active standby';
            evidence := format('inactive physical slot(s): %s; no walsender row', evidence_text);
            certainty := 'certain';
            detail := 'the slot is inactive and no walsender is connected; whether the standby will return is not established';
            RETURN NEXT;
            RETURN;
        END IF;

        IF NOT EXISTS (SELECT 1 FROM pg_stat_replication) THEN
            IF NOT has_stats
               AND EXISTS (SELECT 1 FROM pg_replication_slots WHERE active) THEN
                rank := 1;
                side := 'primary';
                cause := 'stats are masked';
                evidence := 'pg_read_all_stats is required to read pg_stat_replication LSNs';
                certainty := 'not measured';
                detail := 'the active slot is visible but the walsender LSNs are masked; grant pg_read_all_stats or use a role with it';
                RETURN NEXT;
                RETURN;
            END IF;
            RETURN;
        END IF;

        IF NOT has_stats THEN
            rank := 1;
            side := 'primary';
            cause := 'stats are masked';
            evidence := 'pg_read_all_stats is required to read pg_stat_replication LSNs';
            certainty := 'not measured';
            detail := 'the walsender row is visible but its LSNs are masked; a clean result is not established; grant pg_read_all_stats or use a role with it';
            RETURN NEXT;
            RETURN;
        END IF;

        IF EXISTS (
            SELECT 1 FROM pg_stat_replication
             WHERE pg_wal_lsn_diff(sent_lsn, write_lsn) > 0
                OR pg_wal_lsn_diff(sent_lsn, flush_lsn) > 0
        ) THEN
            SELECT string_agg(
                       format('%s: write_lag=%s flush_lag=%s replay_lag=%s',
                              coalesce(application_name, 'unnamed'),
                              coalesce(write_lag::text, 'null'),
                              coalesce(flush_lag::text, 'null'),
                              coalesce(replay_lag::text, 'null')),
                       '; ' ORDER BY application_name)
              INTO evidence_text
              FROM pg_stat_replication
             WHERE pg_wal_lsn_diff(sent_lsn, write_lsn) > 0
                OR pg_wal_lsn_diff(sent_lsn, flush_lsn) > 0;
            rank := 2;
            side := 'primary';
            cause := 'network or standby write';
            evidence := evidence_text;
            certainty := 'not established';
            detail := 'WAL is sent but not fully written or flushed; the primary cannot say whether the network, the standby disk or its CPU is the cause';
            RETURN NEXT;
        END IF;

        IF EXISTS (
            SELECT 1 FROM pg_stat_replication
             WHERE pg_wal_lsn_diff(flush_lsn, replay_lsn) > 0
        ) THEN
            SELECT string_agg(
                       format('%s: flush=%s replay=%s replay_lag=%s',
                              coalesce(application_name, 'unnamed'),
                              flush_lsn::text, replay_lsn::text,
                              coalesce(replay_lag::text, 'null')),
                       '; ' ORDER BY application_name)
              INTO evidence_text
              FROM pg_stat_replication
             WHERE pg_wal_lsn_diff(flush_lsn, replay_lsn) > 0;
            rank := 3;
            side := 'primary';
            cause := 'standby replay';
            evidence := evidence_text;
            certainty := 'not established';
            detail := 'WAL is written but not replayed; run lag_cause() on the standby for the standby-side cause';
            RETURN NEXT;
        END IF;

        RETURN;
    END IF;

    -- Standby side. The LSNs decide lag; the last-replay timestamp is never used alone.
    received_lsn := pg_last_wal_receive_lsn();
    applied_lsn := pg_last_wal_replay_lsn();

    IF received_lsn IS NULL OR applied_lsn IS NULL THEN
        rank := 1;
        side := 'standby';
        cause := 'replay state not established';
        evidence := 'receive or replay LSN is null';
        certainty := 'not established';
        detail := 'the standby cannot report both LSNs yet; no lag value is invented';
        RETURN NEXT;
        RETURN;
    END IF;

    lag_bytes := pg_wal_lsn_diff(received_lsn, applied_lsn);

    SELECT a.pid INTO startup_pid
      FROM pg_stat_activity a
     WHERE a.backend_type = 'startup'
     LIMIT 1;

    IF startup_pid IS NOT NULL THEN
        -- pg_blocking_pids() returns an empty array for the startup process. Read the granted
        -- conflicting lock from pg_locks instead: same lock identity, another backend, granted.
        SELECT array_agg(DISTINCT l2.pid)
          INTO blockers
          FROM pg_locks l1
          JOIN pg_locks l2
            ON l1.locktype = l2.locktype
           AND l1.database IS NOT DISTINCT FROM l2.database
           AND l1.relation IS NOT DISTINCT FROM l2.relation
           AND l1.page IS NOT DISTINCT FROM l2.page
           AND l1.tuple IS NOT DISTINCT FROM l2.tuple
           AND l1.virtualxid IS NOT DISTINCT FROM l2.virtualxid
           AND l1.transactionid IS NOT DISTINCT FROM l2.transactionid
           AND l1.classid IS NOT DISTINCT FROM l2.classid
           AND l1.objid IS NOT DISTINCT FROM l2.objid
           AND l1.objsubid IS NOT DISTINCT FROM l2.objsubid
         WHERE l1.pid = startup_pid
           AND NOT l1.granted
           AND l2.granted
           AND l2.pid IS NOT NULL
           AND l2.pid <> startup_pid;
        IF coalesce(array_length(blockers, 1), 0) > 0 THEN
            rank := 1;
            side := 'standby';
            cause := 'replay blocked by a lock';
            evidence := format('startup pid %s blocked by %s', startup_pid, blockers::text);
            certainty := 'certain';
            detail := 'the startup process is waiting for a lock held by a standby session';
            RETURN NEXT;
            RETURN;
        END IF;
    END IF;

    IF NOT has_stats THEN
        rank := 2;
        side := 'standby';
        cause := 'stats are masked';
        evidence := 'pg_read_all_stats is required to read pg_stat_wal_receiver state';
        certainty := 'not measured';
        detail := 'the receiver fields are masked; a stopped receiver is not established; grant pg_read_all_stats or use a role with it';
        RETURN NEXT;
        RETURN;
    END IF;

    SELECT w.status, w.last_msg_receipt_time
      INTO receiver_state, receiver_last
      FROM pg_stat_wal_receiver w
     LIMIT 1;

    IF receiver_state IS DISTINCT FROM 'streaming' THEN
        rank := 2;
        side := 'standby';
        cause := 'WAL receiver not streaming';
        evidence := format('pg_stat_wal_receiver.status = %s', coalesce(receiver_state, 'no row'));
        certainty := 'certain';
        detail := 'no SQL fixes the receiver; the note names the state and points at the connection or the primary';
        RETURN NEXT;
    END IF;

    IF receiver_last IS NOT NULL THEN
        BEGIN
            status_interval := current_setting('wal_receiver_status_interval')::interval;
        EXCEPTION WHEN others THEN
            status_interval := interval '10 seconds';
        END;
        stale_after := 2 * status_interval + interval '1 second';
        receiver_age := now() - receiver_last;
        IF receiver_age > stale_after THEN
            rank := 2;
            side := 'standby';
            cause := 'WAL receiver not streaming';
            evidence := format('status = streaming but last_msg_receipt_time is %s old (threshold %s)',
                               receiver_age, stale_after);
            certainty := 'certain';
            detail := 'the receiver reports streaming but has not received a message inside the bounded status interval; the connection or primary is not delivering';
            RETURN NEXT;
            RETURN;
        END IF;
    END IF;

    BEGIN
        delay := current_setting('recovery_min_apply_delay')::interval;
    EXCEPTION WHEN others THEN
        delay := NULL;
    END;

    IF delay IS NOT NULL AND delay > interval '0' AND lag_bytes > 0 THEN
        rank := 3;
        side := 'standby';
        cause := 'replay is deliberately delayed';
        evidence := format('recovery_min_apply_delay=%s; receive-replay=%s bytes',
                           delay, lag_bytes);
        certainty := 'measured configuration';
        detail := 'the delay is a configured setting, not a fault; removing it is a configuration change, not a fix';
        RETURN NEXT;
    END IF;

    IF lag_bytes > 0 THEN
        rank := 4;
        side := 'standby';
        cause := 'replay behind receive';
        evidence := format('receive-replay=%s bytes', lag_bytes);
        certainty := 'not established';
        detail := 'WAL has arrived and has not replayed; the lock wait, receiver state, conflicts and delay setting did not explain it';
        RETURN NEXT;
    END IF;

    SELECT coalesce(sum(c.confl_tablespace + c.confl_lock + c.confl_snapshot
                        + c.confl_bufferpin + c.confl_deadlock), 0)
      INTO conflict_count
      FROM pg_stat_database_conflicts c
     WHERE c.datname = current_database();

    IF conflict_count > 0 THEN
        rank := 5;
        side := 'standby';
        cause := 'replay conflicts have occurred';
        evidence := format('%s conflict(s) in this database', conflict_count);
        certainty := 'past event';
        detail := 'the counters record past cancellations; they are not proof of the current cause without a series, and v0.1 keeps no series';
        RETURN NEXT;
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_stat_activity a
         WHERE a.backend_type = 'client backend'
           AND a.state IN ('active', 'idle in transaction')
           AND a.xact_start IS NOT NULL
           AND now() - a.xact_start > interval '30 seconds'
    ) THEN
        rank := 6;
        side := 'standby';
        cause := 'long query is a suspect';
        evidence := 'a client backend has held a transaction for more than 30 seconds';
        certainty := 'suspect';
        detail := 'a long read can hold replay back, but only the server log would prove a conflict; this tool does not read the log';
        RETURN NEXT;
    END IF;

    RETURN;
END
$fn$;

CREATE FUNCTION @extschema@.lag_cause_text()
RETURNS text
LANGUAGE sql
STABLE
AS $fn$
    SELECT coalesce(
        (SELECT string_agg(
                    format('%s. %s [%s, %s]: %s',
                           r.rank, r.cause, r.side, r.certainty, r.detail),
                    E'\n' ORDER BY r.rank)
           FROM @extschema@.lag_cause() r),
        'no finding: this node is caught up');
$fn$;

CREATE FUNCTION @extschema@.lag_cause_command()
RETURNS TABLE (
    rank      integer,
    side      text,
    cause     text,
    command   text,
    cost      text,
    certainty text,
    detail    text
)
LANGUAGE plpgsql
STABLE
AS $fn$
DECLARE
    r            record;
    slot_command text;
BEGIN
    FOR r IN
        SELECT c.* FROM @extschema@.lag_cause() c ORDER BY c.rank
    LOOP
        rank := r.rank;
        side := r.side;
        cause := r.cause;
        command := NULL;
        cost := 'none';
        certainty := r.certainty;
        detail := r.detail;

        IF r.cause = 'no active standby' THEN
            SELECT string_agg(
                       format('SELECT pg_drop_replication_slot(%L);', slot_name),
                       E'\n' ORDER BY slot_name)
              INTO slot_command
              FROM pg_replication_slots
             WHERE slot_type = 'physical' AND NOT active;
            command := slot_command;
            cost := 'dropping the slot is safe only if the standby will not return; the standby must be rebuilt from a fresh base backup, and its retained WAL is released';
            certainty := 'certain';
            detail := 'the slot is inactive and no walsender is connected; restart the standby, or use this statement only if it is gone for good';
        ELSIF r.cause = 'network or standby write' THEN
            certainty := 'not established';
            detail := 'no statement: the primary cannot establish whether the cause is the network, the standby disk or its CPU; run lag_cause() on the standby';
        ELSIF r.cause = 'standby replay' THEN
            certainty := 'not established';
            detail := 'no statement from the primary: run lag_cause() on the standby for the standby-side cause';
        ELSIF r.cause = 'replay state not established' THEN
            certainty := 'not established';
            detail := 'no statement: the standby cannot report both LSNs yet';
        ELSIF r.cause = 'replay blocked by a lock' THEN
            certainty := 'not established';
            cost := 'not measured';
            detail := 'the lock wait is certain, but no cancel command is offered in 0.1.0; a bounded cancel fixture and an Act decision are later work';
        ELSIF r.cause = 'stats are masked' THEN
            certainty := 'not measured';
            cost := 'none';
            detail := 'no statement: grant pg_read_all_stats or use a role with it; the masked fields are not a diagnosis';
        ELSIF r.cause = 'WAL receiver not streaming' THEN
            cost := 'no SQL; the fix is on the connection or the primary';
            certainty := 'certain';
            detail := 'no statement: the receiver state is named, and the fix is on the connection or the primary';
        ELSIF r.cause = 'replay is deliberately delayed' THEN
            cost := 'none; this is a setting, not a fault';
            certainty := 'measured configuration';
            detail := 'no statement: recovery_min_apply_delay is a configuration choice; removing it is a configuration change, not a fix';
        ELSIF r.cause = 'replay behind receive' THEN
            certainty := 'not established';
            detail := 'no statement: the cause is not established, so neither is a fix';
        ELSIF r.cause = 'replay conflicts have occurred' THEN
            certainty := 'past event';
            detail := 'no statement: the counters are past events, not proof of the current cause';
        ELSIF r.cause = 'long query is a suspect' THEN
            certainty := 'suspect';
            detail := 'no statement: a long query is only a suspect; cancelling it is not established as a fix';
        ELSE
            certainty := 'not established';
            detail := 'no statement: no command is proved for this cause';
        END IF;

        RETURN NEXT;
    END LOOP;
END
$fn$;

REVOKE ALL ON FUNCTION @extschema@.lag_cause_lock_tree_state() FROM PUBLIC;
REVOKE ALL ON FUNCTION @extschema@.lag_cause() FROM PUBLIC;
REVOKE ALL ON FUNCTION @extschema@.lag_cause_command() FROM PUBLIC;
REVOKE ALL ON FUNCTION @extschema@.lag_cause_text() FROM PUBLIC;
