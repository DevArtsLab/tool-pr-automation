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
if [[ -f .github/fleet-exclude.txt ]]; then
  repos=$(printf '%s\n' "$repos" \
    | grep -vxF -f <(grep -vE '^[[:space:]]*(#|$)' .github/fleet-exclude.txt) || true)
fi

for repo in $repos; do
  [[ "$repo" = "$HUB" ]] && continue
  def=$(gh api "repos/$ORG/$repo" --jq .default_branch 2>/dev/null || true)
  [[ -n "$def" ]] || { echo "WARN  $repo: default branch unreadable"; continue; }
  tree_json=$(gh api "repos/$ORG/$repo/git/trees/$def?recursive=1" 2>/dev/null || true)
  [[ -n "$tree_json" ]] || { echo "WARN  $repo: tree unreadable"; continue; }
  if [[ $(printf '%s' "$tree_json" | jq -r .truncated 2>/dev/null) = "true" ]]; then
    echo "WARN  $repo: tree truncated; sentinel audit skipped"
    continue
  fi
  tree=$(printf '%s' "$tree_json" | jq -r '.tree[].path' \
    | grep -vE '(^|/)(node_modules|\.venv)/' || true)
  [[ -n "$tree" ]] || { echo "WARN  $repo: tree unreadable"; continue; }

  sentinels=$(printf '%s' "$tree_json" | jq -r '.tree[] | select(.type == "blob") | .path' \
    | grep -vE '(^|/)(node_modules|\.venv)/' \
    | grep -E '(^|/)\.github/[^/{}%]*allow-[^/{}%]*$' || true)
  [[ -n "$sentinels" ]] || continue

  while IFS= read -r p; do
    name=${p##*/}
    dir=${p%/.github/"$name"}
    [[ "$dir" = "$p" ]] && dir=.
    case "$KNOWN" in
      *" $name "*) ;;
      *) echo "UNKNOWN $repo: $p (not consumed by ci)"; continue ;;
    esac
    case "$name" in
      ci-allow-no-ecosystem)
        if [[ "$dir" != "." ]]; then
          echo "STALE   $repo: $p (ci only reads the root .github/ci-allow-no-ecosystem)"
        elif printf '%s\n' "$tree" | grep -qE '(^|/)(package\.json|pyproject\.toml|requirements[^/]*\.txt|test_[^/]*\.py|[^/]*_test\.py)$'; then
          echo "STALE   $repo: $p (repo has a manifest or test suite)"
        fi
        ;;
      ci-allow-unlocked-pyproject)
        if [[ "$dir" = "." ]]; then
          up_stale=1
          while IFS= read -r pf; do
            [[ -n "$pf" ]] || continue
            pd=$(dirname "$pf")
            if [[ "$pd" = "." ]]; then lp="uv.lock"; else lp="$pd/uv.lock"; fi
            printf '%s\n' "$tree" | grep -qxF "$lp" && continue
            if [[ "$pd" != "." ]] \
                && printf '%s\n' "$tree" | grep -qxF "$pd/.github/ci-allow-unlocked-pyproject"; then
              continue
            fi
            up_stale=0
            break
          done < <(printf '%s\n' "$tree" | grep -E '(^|/)pyproject\.toml$')
          [[ "$up_stale" = 0 ]] \
            || echo "STALE   $repo: $p (every pyproject dir has uv.lock or its own sentinel)"
        elif printf '%s\n' "$tree" | grep -qxF "$dir/uv.lock"; then
          echo "STALE   $repo: $p ($dir/uv.lock exists)"
        elif ! printf '%s\n' "$tree" | grep -qxF "$dir/pyproject.toml"; then
          echo "STALE   $repo: $p (no $dir/pyproject.toml)"
        fi
        ;;
      ci-allow-install-scripts)
        if [[ "$dir" = "." ]]; then
          if ! printf '%s\n' "$tree" | grep -qE '(^|/)package\.json$'; then
            echo "STALE   $repo: $p (no package.json)"
          fi
        elif ! printf '%s\n' "$tree" | grep -qxF "$dir/package.json"; then
          echo "STALE   $repo: $p (no $dir/package.json)"
        fi
        ;;
      ci-allow-source-builds)
        if [[ "$dir" = "." ]]; then
          if ! printf '%s\n' "$tree" | grep -qE '(^|/)(pyproject\.toml|requirements[^/]*\.txt|requirements/[^/]*\.txt)$'; then
            echo "STALE   $repo: $p (no pyproject.toml or requirements files)"
          fi
        else
          dir_re=$(printf '%s' "$dir" | sed 's/[^a-zA-Z0-9_/]/\\&/g')
          if ! printf '%s\n' "$tree" | grep -qE "^$dir_re/(pyproject\.toml|requirements[^/]*\.txt|requirements/[^/]*\.txt)$"; then
            echo "STALE   $repo: $p (no $dir pyproject.toml or requirements files)"
          fi
        fi
        ;;
    esac
  done <<< "$sentinels"
done
