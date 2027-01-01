#!/usr/bin/env bash
# Fails when a hub payload changes without a '# stub-schema:' bump in stubs/.
# Usage: check-stub-schema-bump.sh <base-ref> (merge-base diff, e.g. origin/main or github.event.before)
set -euo pipefail

base_ref=${1:?base ref required}
if ! git rev-parse --verify --quiet "$base_ref^{commit}" >/dev/null; then
  echo "NOTE  base ref $base_ref unavailable; skipping schema check"
  exit 0
fi

fail=0
for pair in \
  .github/workflows/auto-pr.yml:stubs/auto-pr.yml \
  .github/workflows/auto-merge-on-approve.yml:stubs/auto-merge-on-approve.yml \
  .github/workflows/conflict-watch.yml:stubs/conflict-watch.yml \
  .github/actions/ci/action.yml:stubs/ci.yml; do
  hub_file=${pair%%:*}
  stub=${pair##*:}
  git diff --quiet "$base_ref"...HEAD -- "$hub_file" 2>/dev/null && continue
  if git diff "$base_ref"...HEAD -- "$stub" \
      | grep -qE '^[+-][[:space:]]*#[[:space:]]*stub-schema:'; then
    echo "PASS  $hub_file changed; $stub schema bumped"
  else
    echo "ERROR $hub_file changed but $stub carries no '# stub-schema:' bump in this range"
    fail=1
  fi
done
exit "$fail"
