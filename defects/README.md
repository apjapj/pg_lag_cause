# defects: re-injecting the bugs the tests already caught

Each pair is one defect: `<id>.patch` reverses the fix against `pg_lag_cause--0.1.0.sql`, and
`<id>.meta` names the test that must fail while the patch is applied. `scripts/check-defects.sh`
runs the named test on the pristine tree (the control, which must pass) and on the patched tree
(which must fail), then reports how many recorded defects are still caught.

```text
scripts/check-defects.sh --container 18
scripts/check-defects.sh --local 18
```

A defect the suite no longer catches is a regression: the command exits non-zero. A defect that
cannot run is reported and never counted as caught.

| id | found | test |
|---|---|---|
| `slot-disconnected` | Stage 2 primary-side review, 2026-11-05 | `test/01_primary.sql` |
| `text-no-finding` | Stage 2 text-rendering review, 2026-11-05 | `test/01_primary.sql` |
| `slot-command-missing` | Stage 3 Act review, 2026-11-05 | `test/02_command.sql` |
| `slot-cost-missing` | Stage 3 Act review, 2026-11-05 | `test/02_command.sql` |
