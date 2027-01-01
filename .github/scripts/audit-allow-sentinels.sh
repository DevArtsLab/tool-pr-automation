#!/usr/bin/env bash
# Audits .github/*allow-* sentinel files across the fleet.
# UNKNOWN: name not consumed by the composite ci action. STALE: sentinel no longer
# needed given the repo tree (lockfile present, no manifest of that kind, etc.).
# Env: ORG (default DevArtsLab), HUB repo name skipped (default tool-pr-automation).
set -euo pipefail

ORG=${ORG:-DevArtsLab}
HUB=${HUB:-tool-pr-automation}
KNOWN=" ci-allow-install-scripts ci-allow-unlocked-pyproject ci-allow-source-builds ci-allow-no-ecosystem "

repos=$(gh repo list "$ORG" --limit 200 --json name,isFork,isArchived \
  --jq '.[] | select(.isFork | not) | select(.isArchived | not) | .name')
if [ -f .github/fleet-exclude.txt ]; then
  repos=$(printf '%s\n' "$repos" \
    | grep -vxF -f <(grep -vE '^[[:space:]]*(#|$)' .github/fleet-exclude.txt) || true)
fi

for repo in $repos; do
  [ "$repo" = "$HUB" ] && continue
  def=$(gh api "repos/$ORG/$repo" --jq .default_branch 2>/dev/null || true)
  [ -n "$def" ] || { echo "WARN  $repo: default branch unreadable"; continue; }
  tree=$(gh api "repos/$ORG/$repo/git/trees/$def?recursive=1" --jq '.tree[].path' 2>/dev/null || true)
  [ -n "$tree" ] || { echo "WARN  $repo: tree unreadable"; continue; }

  sentinels=$(printf '%s\n' "$tree" | grep -E '(^|/)\.github/[^/{}%]*allow-' || true)
  [ -n "$sentinels" ] || continue

  while IFS= read -r p; do
    name=${p##*/}
    dir=${p%/.github/"$name"}
    [ "$dir" = "$p" ] && dir=.
    case "$KNOWN" in
      *" $name "*) ;;
      *) echo "UNKNOWN $repo: $p (not consumed by ci)"; continue ;;
    esac
    case "$name" in
      ci-allow-no-ecosystem)
        if printf '%s\n' "$tree" | grep -qE '(^|/)(package\.json|pyproject\.toml|requirements[^/]*\.txt|test_[^/]*\.py|[^/]*_test\.py|go\.mod|Cargo\.toml|Gemfile|composer\.json|pom\.xml|[^/]*\.gradle(\.kts)?|Pipfile|[^/]*\.csproj|[^/]*\.sln|mix\.exs|deno\.jsonc?|pubspec\.yaml|Package\.swift)$'; then
          echo "STALE   $repo: $p (repo has a manifest or test suite)"
        fi
        ;;
      ci-allow-unlocked-pyproject)
        if [ "$dir" = "." ]; then lp="uv.lock"; else lp="$dir/uv.lock"; fi
        if printf '%s\n' "$tree" | grep -qx "$lp"; then
          echo "STALE   $repo: $p ($lp exists)"
        elif ! printf '%s\n' "$tree" | grep -qE "(^|/)pyproject\.toml$"; then
          echo "STALE   $repo: $p (no pyproject.toml)"
        fi
        ;;
      ci-allow-install-scripts)
        if ! printf '%s\n' "$tree" | grep -qE '(^|/)package\.json$'; then
          echo "STALE   $repo: $p (no package.json)"
        fi
        ;;
      ci-allow-source-builds)
        if ! printf '%s\n' "$tree" | grep -qE '(^|/)pyproject\.toml$'; then
          echo "STALE   $repo: $p (no pyproject.toml)"
        fi
        ;;
    esac
  done <<< "$sentinels"
done
