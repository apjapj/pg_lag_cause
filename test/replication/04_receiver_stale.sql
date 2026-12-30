-- 04_receiver_stale.sql: run on the standby while the primary is paused and the receiver receipt is stale.
-- Plain DO assertions; pgtap's plan() cannot run on the read-only standby.
DO $$
DECLARE
    got_status    text;
    got_cause     text;
    got_certainty text;
    got_evidence  text;
    got_commands  bigint;
BEGIN
    SELECT status INTO got_status FROM pg_stat_wal_receiver LIMIT 1;
    IF got_status IS DISTINCT FROM 'streaming' THEN
        RAISE EXCEPTION 'the fixture expected status streaming, got %', coalesce(got_status, 'no row');
    END IF;

    SELECT cause INTO got_cause
      FROM lag_cause() WHERE cause = 'WAL receiver not streaming';
    IF got_cause IS DISTINCT FROM 'WAL receiver not streaming' THEN
        RAISE EXCEPTION 'the stale receiver is not named (got %)', coalesce(got_cause, 'no row');
    END IF;

    SELECT certainty INTO got_certainty
      FROM lag_cause() WHERE cause = 'WAL receiver not streaming';
    IF got_certainty IS DISTINCT FROM 'certain' THEN
        RAISE EXCEPTION 'the stale receiver certainty is %', coalesce(got_certainty, 'no row');
    END IF;

    SELECT evidence INTO got_evidence
      FROM lag_cause() WHERE cause = 'WAL receiver not streaming';
    IF got_evidence IS NULL OR got_evidence NOT LIKE 'status = streaming but last_msg_receipt_time%' THEN
        RAISE EXCEPTION 'the evidence does not name the stale receipt: %', coalesce(got_evidence, 'null');
    END IF;

    SELECT count(*) INTO got_commands
      FROM lag_cause_command()
     WHERE cause = 'WAL receiver not streaming' AND command IS NOT NULL;
    IF got_commands <> 0 THEN
        RAISE EXCEPTION 'a command was offered for the stale receiver';
    END IF;

    RAISE NOTICE 'S9 stale-receiver test passed: status streaming, stale receipt is certain, no command';
END
$$;
