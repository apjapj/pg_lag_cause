-- 02_command.sql: the Act reader on the primary, and the no-execution canary.
--
-- The only command proved on this scaffold is the drop for an inactive physical slot. The test
-- checks the statement, the rebuild cost and the certainty, then proves the slot still exists after
-- the call: lag_cause_command() prints, it does not run. No cancel command is offered here.
CREATE EXTENSION IF NOT EXISTS pgtap;

BEGIN;

SELECT plan(8);

SELECT is(
    (SELECT count(*) FROM lag_cause_command() WHERE command IS NOT NULL),
    0::bigint,
    'a caught-up primary has no command'
);

SELECT pg_create_physical_replication_slot('lag_cause_command_test');

SELECT is(
    (SELECT count(*) FROM lag_cause_command() WHERE command IS NOT NULL),
    1::bigint,
    'the inactive slot produces one command row'
);

SELECT ok(
    (SELECT command FROM lag_cause_command() WHERE cause = 'no active standby')
        LIKE '%pg_drop_replication_slot%',
    'the command is the drop statement'
);

SELECT ok(
    (SELECT cost FROM lag_cause_command() WHERE cause = 'no active standby')
        LIKE '%rebuilt from a fresh base backup%',
    'the cost states the rebuild'
);

SELECT is(
    (SELECT certainty FROM lag_cause_command() WHERE cause = 'no active standby'),
    'certain',
    'the disconnected slot is certain'
);

SELECT ok(
    (SELECT command FROM lag_cause_command() WHERE cause = 'no active standby')
        NOT LIKE '%pg_cancel_backend%',
    'the disconnected-slot command is not a cancel command'
);

SELECT is(
    (SELECT count(*) FROM pg_replication_slots WHERE slot_name = 'lag_cause_command_test'),
    1::bigint,
    'the command was printed, not run: the slot still exists'
);

SELECT pg_drop_replication_slot('lag_cause_command_test');

SELECT is(
    (SELECT count(*) FROM lag_cause_command() WHERE command IS NOT NULL),
    0::bigint,
    'the command disappears after the slot is gone'
);

SELECT * FROM finish();
ROLLBACK;
