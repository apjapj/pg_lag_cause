#!/usr/bin/env bash
# ci/repo-hooks.sh setup|checks: pg_lag_cause's repository-owned CI steps.
#
# checks runs the database-free close-out regressions on the docs and the repository's own CI
# contract for the replication workflow. The standby scenarios run in that workflow, not here.
set -uo pipefail
cd "$(dirname "$0")/.."
phase=${1:?usage: repo-hooks.sh setup|checks}
case "$phase" in
    setup) exit 0 ;;
    checks)
        fail=0
        ./scripts/check-docs.sh || fail=1
        # The replication-workflow contract is internal (pgxn.toml leave_out), like the workflow.
        if [ -f scripts/check-ci-contract.sh ]; then ./scripts/check-ci-contract.sh || fail=1; fi
        exit "$fail"
        ;;
    *) echo "repo-hooks: unknown phase $phase" >&2; exit 2 ;;
esac
