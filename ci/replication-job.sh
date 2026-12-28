#!/usr/bin/env bash
# ci/replication-job.sh host|container: install the checkout and run the Diagnose scenarios.
#
# Host mode expects pg-start to have run already. Container mode installs into the image's sharedir
# and starts its own temporary clusters in ci/scenarios.sh. Neither mode uses a Docker socket.
set -euo pipefail
mode=${1:?usage: replication-job.sh host|container}
cd "$(dirname "$0")/.."

case "$mode" in
    host)
        pg-start
        make install
        ;;
    container)
        make install
        ;;
    *)
        echo "replication-job.sh: mode must be host or container, not '$mode'" >&2
        exit 2
        ;;
esac

major=$(pg_config --version | sed -n 's/^PostgreSQL \([0-9][0-9]*\).*/\1/p')
[ -n "$major" ] || { echo "replication-job.sh: cannot read the server major" >&2; exit 2; }
./ci/scenarios.sh "$major"
