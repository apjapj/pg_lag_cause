-- 03_startup_lock.sql: run on the standby while the startup process waits for a lock.
--
-- The S7 fixture holds ACCESS SHARE on t from one standby session and queues ALTER TABLE on the
-- primary. This test asserts that Diagnose reads the blocker from pg_locks and does not fall back to
-- a "replay behind receive" row. It must not run as part of the ordinary install suite, where there
-- is no standby startup lock. Plain DO assertions are used because pgtap's plan() creates temporary
-- objects and the standby is read-only.
DO $$
DECLARE
    got_cause     text;
    got_certainty text;
    got_evidence  text;
    got_replay    bigint;
    got_commands  bigint;
BEGIN
    SELECT cause INTO got_cause
      FROM lag_cause() WHERE cause = 'replay blocked by a lock';
    IF got_cause IS DISTINCT FROM 'replay blocked by a lock' THEN
        RAISE EXCEPTION 'the startup lock wait is not named (got %)', coalesce(got_cause, 'no row');
    END IF;

    SELECT certainty INTO got_certainty
      FROM lag_cause() WHERE cause = 'replay blocked by a lock';
    IF got_certainty IS DISTINCT FROM 'certain' THEN
        RAISE EXCEPTION 'the startup lock wait certainty is %', coalesce(got_certainty, 'no row');
    END IF;

    SELECT evidence INTO got_evidence
      FROM lag_cause() WHERE cause = 'replay blocked by a lock';
    IF got_evidence IS NULL OR got_evidence NOT LIKE 'startup pid % blocked by {%' THEN
        RAISE EXCEPTION 'the evidence does not name the startup pid and blockers: %', coalesce(got_evidence, 'null');
    END IF;

    SELECT count(*) INTO got_replay FROM lag_cause() WHERE cause = 'replay behind receive';
    IF got_replay <> 0 THEN
        RAISE EXCEPTION 'the lock wait is also reported as an unexplained replay gap';
    END IF;

    SELECT count(*) INTO got_commands
      FROM lag_cause_command()
     WHERE cause = 'replay blocked by a lock' AND command IS NOT NULL;
    IF got_commands <> 0 THEN
        RAISE EXCEPTION 'a cancel command was offered while S7 is unproved';
    END IF;

    RAISE NOTICE 'S7 SQL test passed: startup lock is certain and no command is offered';
END
$$;
