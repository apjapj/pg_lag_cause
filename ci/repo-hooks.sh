#!/usr/bin/env bash
# ci/repo-hooks.sh setup|checks: pg_lag_cause's repository-owned CI steps.
#
# checks runs the database-free close-out regressions on the docs and the repository's own CI
# contract for the replication workflow. Where the job has a database (container and host mode) it
# also proves every upgrade path to the default version (scripts/check-upgrade.sh). The standby
# scenarios run in the replication workflow, not here.
set -uo pipefail
cd "$(dirname "$0")/.."
phase=${1:?usage: repo-hooks.sh setup|checks}
mode=${PGREG_MODE:-container}
case "$phase" in
    setup)
        # Host mode: ci/job.sh copied only the default version script. The upgrade check needs the
        # 0.1.0 script (in previous/) and the update script too.
        if [ "$mode" = host ]; then
            c=${PGREG_CONTAINER:?host mode needs PGREG_CONTAINER}
            extdir="$(docker exec "$c" pg_config --sharedir)/extension"
            for f in pg_lag_cause--*.sql previous/pg_lag_cause--*.sql; do
                [ -f "$f" ] || continue
                docker cp "$f" "$c:$extdir/${f##*/}" >/dev/null || exit 1
            done
        fi
        exit 0 ;;
    checks) ;;
    *) echo "repo-hooks: unknown phase $phase" >&2; exit 2 ;;
esac

fail=0
./scripts/check-docs.sh || fail=1
# The replication-workflow contract is internal (pgxn.toml leave_out), like the workflow.
if [ -f scripts/check-ci-contract.sh ]; then ./scripts/check-ci-contract.sh || fail=1; fi
case "$mode" in
    container)
        ./scripts/check-upgrade.sh || { echo "the upgrade check failed" >&2; fail=1; } ;;
    host)
        c=${PGREG_CONTAINER:?host mode needs PGREG_CONTAINER}
        docker cp . "$c:/tmp/plc-stage" >/dev/null
        docker exec "$c" chown -R postgres:postgres /tmp/plc-stage
        docker exec -u postgres -e PGDATABASE=postgres "$c" sh -c "cd /tmp/plc-stage && ./scripts/check-upgrade.sh" \
            || { echo "the upgrade check failed" >&2; fail=1; } ;;
    runner) echo "repo-hooks: the upgrade check runs in the container matrix" ;;
    *) echo "repo-hooks: unknown PGREG_MODE $mode" >&2; exit 2 ;;
esac
exit "$fail"
