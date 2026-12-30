-- 03_search_path.sql: every function pins search_path, and a caller's path cannot redirect them.
--
-- 0.1.0 ran with the caller's search_path (FAM-4). Here a scratch schema plants
-- pg_is_in_recovery() returning true and is put ahead of pg_catalog in the caller's path. An
-- unpinned lag_cause() on this primary would take the standby branch and report a standby row; the
-- pinned one reads the catalog and reports none. The test runs in a transaction and rolls back.
CREATE EXTENSION IF NOT EXISTS pgtap;

BEGIN;

SELECT plan(6);

SELECT is(
    (SELECT p.proconfig
       FROM pg_catalog.pg_proc p
       JOIN pg_catalog.pg_depend d ON d.classid = 'pg_catalog.pg_proc'::regclass AND d.objid = p.oid
       JOIN pg_catalog.pg_extension e ON e.oid = d.refobjid AND d.deptype = 'e'
      WHERE e.extname = 'pg_lag_cause' AND p.proname = f),
    ARRAY['search_path=pg_catalog, pg_temp']::text[],
    f || '() pins search_path = pg_catalog, pg_temp'
)
FROM unnest(ARRAY['lag_cause', 'lag_cause_text', 'lag_cause_command',
                  'lag_cause_lock_tree_state']) AS f;

SELECT is(
    (SELECT count(*)
       FROM pg_catalog.pg_proc p
       JOIN pg_catalog.pg_depend d ON d.classid = 'pg_catalog.pg_proc'::regclass AND d.objid = p.oid
       JOIN pg_catalog.pg_extension e ON e.oid = d.refobjid AND d.deptype = 'e'
      WHERE e.extname = 'pg_lag_cause'
        AND (p.proconfig IS NULL
             OR NOT 'search_path=pg_catalog, pg_temp' = ANY (p.proconfig))),
    0::bigint,
    'no extension function runs with the caller''s search_path'
);

CREATE SCHEMA lag_cause_planted;
CREATE FUNCTION lag_cause_planted.pg_is_in_recovery() RETURNS boolean
    LANGUAGE sql AS 'SELECT true';
SET LOCAL search_path = lag_cause_planted, pg_catalog, public;

SELECT is(
    (SELECT count(*) FROM lag_cause() WHERE side = 'standby'),
    0::bigint,
    'a planted pg_is_in_recovery() ahead of pg_catalog does not redirect lag_cause()'
);

SELECT * FROM finish();
ROLLBACK;
