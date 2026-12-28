-- 05_split.sql: run on the primary while WAL is sent but not flushed, with replay at flush.
-- The primary must name network/write, not standby replay; plain DO assertions.
DO $$
DECLARE
    got_network text;
    got_replay  bigint;
    got_commands bigint;
BEGIN
    SELECT cause INTO got_network
      FROM lag_cause() WHERE cause = 'network or standby write';
    IF got_network IS DISTINCT FROM 'network or standby write' THEN
        RAISE EXCEPTION 'the write/flush fault is not named (got %)', coalesce(got_network, 'no row');
    END IF;

    SELECT count(*) INTO got_replay
      FROM lag_cause() WHERE cause = 'standby replay';
    IF got_replay <> 0 THEN
        RAISE EXCEPTION 'the write/flush fault was also reported as standby replay';
    END IF;

    SELECT count(*) INTO got_commands
      FROM lag_cause_command()
     WHERE cause = 'network or standby write' AND command IS NOT NULL;
    IF got_commands <> 0 THEN
        RAISE EXCEPTION 'a command was offered for the write/flush fault';
    END IF;

    RAISE NOTICE 'S10 split test passed: network/write only, no standby replay, no command';
END
$$;
