-- 07_masked_standby.sql: run on the standby with a reader that has EXECUTE but not
-- pg_read_all_stats. A null receiver status is masked, not a certain stopped receiver.
SET ROLE lag_cause_masked;
DO $$
DECLARE
    got_cause     text;
    got_certainty text;
    got_text      text;
BEGIN
    SELECT cause, certainty INTO got_cause, got_certainty
      FROM lag_cause() WHERE cause = 'stats are masked' LIMIT 1;
    IF got_cause IS DISTINCT FROM 'stats are masked' THEN
        RAISE EXCEPTION 'masked standby stats are not named; text=%', lag_cause_text();
    END IF;
    IF got_certainty IS DISTINCT FROM 'not measured' THEN
        RAISE EXCEPTION 'masked standby certainty is %, expected not measured', coalesce(got_certainty, 'no row');
    END IF;
    got_text := lag_cause_text();
    IF got_text LIKE '%WAL receiver not streaming%' OR got_text LIKE '%caught up%' THEN
        RAISE EXCEPTION 'masked standby text makes a confident claim: %', got_text;
    END IF;
    RAISE NOTICE 'masked standby stats test passed';
END
$$;
RESET ROLE;
