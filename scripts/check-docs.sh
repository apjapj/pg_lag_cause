#!/usr/bin/env bash
# check-docs.sh: database-free regression checks for the 2026-11-16 close-out fixes.
set -euo pipefail
cd "$(dirname "$0")/.."
fail=0
bad() { printf '  FAIL  %s\n' "$1"; fail=1; }
ok()  { printf '  ok    %s\n' "$1"; }

if grep -q 'pg_cancel_backend' docs/design.md; then
    bad "docs/design.md still promises a cancel command"
else
    ok "docs/design.md does not promise a cancel command"
fi
if grep -q 'not in 0.1.0' docs/design.md; then
    ok "docs/design.md says the cancel command is not in 0.1.0"
else
    bad "docs/design.md does not say the cancel command is not in 0.1.0"
fi
if grep -q 'accepted v0.1 partial' docs/design.md \
   && ! grep -q 'suite runs with `pg_lock_tree` installed and absent' docs/design.md; then
    ok "S12 is stated as an accepted v0.1 partial, absent only"
else
    bad "S12 design text is not the accepted absent-only partial"
fi
if grep -q 'S7 remains not measured\|S9 stays not measured\|NOT MEASURED' docs/stage2-scenarios.md ci/scenarios.sh; then
    bad "stale not-measured S7/S9 or scenario text remains"
else
    ok "no stale not-measured S7/S9 scenario text"
fi
if grep -q 'S8' docs/stage2-scenarios.md \
   && grep -q 'externally measured only' docs/stage2-scenarios.md \
   && grep -q 'S8 is externally measured only' CHANGELOG.md; then
    ok "S8 is recorded as externally measured only"
else
    bad "S8 external-only status is missing"
fi
if grep -RIn '19rc1\|19 RC' README.md docs/design.md docs/scenarios.md docs/stage2-scenarios.md docs/s7-s10-evidence.md .forgejo/workflows >/dev/null 2>&1; then
    bad "stale 19rc1 or 19 RC text remains"
else
    ok "19.0 wording is used"
fi
if [ "$fail" -eq 0 ]; then echo "docs checks passed"; else echo "docs checks failed"; fi
exit "$fail"
