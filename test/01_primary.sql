-- 01_primary.sql: the primary-side Diagnose rows that need no standby.
--
-- A primary with no slot and no walsender has no finding. A physical slot that is present and
-- inactive, with no walsender, is a certain disconnected standby. The last-replay timestamp is not
-- used here at all. The test runs in a transaction and drops the slot it creates.
CREATE EXTENSION IF NOT EXISTS pgtap;

BEGIN;

SELECT plan(5);

SELECT is(
    (SELECT count(*) FROM lag_cause()),
    0::bigint,
    'a primary with no slot and no walsender has no finding'
);

SELECT is(
    lag_cause_text(),
    'no finding: this node is caught up',
    'the text renderer says no finding on a caught-up primary'
);

SELECT pg_create_physical_replication_slot('lag_cause_primary_test');

SELECT is(
    (SELECT certainty FROM lag_cause() WHERE cause = 'no active standby'),
    'certain',
    'an inactive physical slot with no walsender is certain'
);

SELECT ok(
    lag_cause_text() LIKE '%no active standby%',
    'the text renderer names the disconnected standby'
);

SELECT ok(
    (SELECT sibling_state FROM lag_cause() WHERE cause = 'no active standby')
        IN ('not installed', 'not supported', 'measured'),
    'the lock_tree state is one of the documented states'
);

SELECT pg_drop_replication_slot('lag_cause_primary_test');

SELECT * FROM finish();
ROLLBACK;
