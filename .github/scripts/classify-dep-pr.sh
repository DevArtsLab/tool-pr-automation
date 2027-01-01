#!/usr/bin/env bash
# Classify a pull request for the dependency-update hold.
# Inputs (env): REPO PR TITLE BODY LABELS HEAD_BRANCH FILES
# Output (stdout): not-dep | dep | dep-major | dep-hold (cannot rule out a major bump)
# Removed files are excluded upstream, so deleting a manifest does not trip the hold.
# dependabot.yml counts as a dep manifest for bot PRs; .github/workflows/ files count
# only on renovate/* or dependabot/* branches, so unlabeled action bumps still hit the
# hold; fleet-sync/* rollout branches are exempt because the lab app ships workflow PRs
# that must not dependency-hold. A manifest diff whose every changed line is a bare
# `version` field is a self-version bump (release branch), not a dependency update.
set -euo pipefail

dep_pr=0
if grep -qix 'dependencies' <<< "$LABELS"; then
  dep_pr=1
else
  if ! author_type=$(gh api "repos/$REPO/pulls/$PR" --jq '.user.type' 2>/dev/null); then
    author_type=unknown
  fi
  dep_manifest_re='(^|/)(package\.json|package-lock\.json|npm-shrinkwrap\.json|pnpm-lock\.yaml|pnpm-workspace\.yaml|yarn\.lock|bun\.lockb?|pyproject\.toml|uv\.lock|requirements[^/]*\.txt|requirements/[^/]*\.txt|setup\.(py|cfg)|Pipfile|Pipfile\.lock|poetry\.lock|go\.(mod|sum|work(\.sum)?)|Cargo\.(toml|lock)|Gemfile|Gemfile\.lock|[^/]*\.gemspec|composer\.(json|lock)|pom\.xml|[^/]*\.gradle(\.kts)?|libs\.versions\.toml|gradle-wrapper\.properties|[^/]*\.(csproj|fsproj|vbproj|nuspec)|packages\.(config|lock\.json)|nuget\.config|Directory\.(Packages|Build)\.props|Podfile|Podfile\.lock|pubspec\.(yaml|lock)|mix\.(exs|lock)|elm\.json|Package\.(swift|resolved)|Chart\.(yaml|lock)|[^/]*Dockerfile[^/]*|docker-compose[^/]*\.ya?ml|compose\.ya?ml|[^/]*\.tf|[^/]*\.sbt|vcpkg\.json|\.gitmodules|devcontainer\.json|\.terraform\.lock\.hcl|renovate\.json5?|\.renovaterc[^/]*|\.github/dependabot\.ya?ml)$'
  bot_manifest_re='\.github/workflows/[^/]*\.ya?ml$'
  if [[ "$author_type" != "User" ]] && [[ -n "$FILES" ]] \
      && [[ "$HEAD_BRANCH" != fleet-sync/* ]] \
      && grep -qE "$dep_manifest_re" <<< "$FILES"; then
    dep_pr=1
  fi
  if [[ "$dep_pr" = 0 ]] && [[ -n "$FILES" ]] \
      && [[ "$HEAD_BRANCH" == renovate/* || "$HEAD_BRANCH" == dependabot/* ]] \
      && grep -qE "$bot_manifest_re" <<< "$FILES"; then
    dep_pr=1
  fi
fi

if [[ "$dep_pr" = 0 ]]; then
  echo not-dep
  exit 0
fi

# Self-version-bump exemption: release PRs touch manifests only to raise the
# package's own `version` field. Every +/- line inside dep-manifest files must
# be a bare version assignment; a single non-version line (a real dependency
# spec change) keeps the hold. Missing patches or labeled dep PRs stay held.
root_manifest_re='(^|/)(pyproject\.toml|package\.json|Cargo\.toml|pubspec\.yaml)$'
version_line_re='^[+-][[:space:]]*"?(version)"?[[:space:]]*[:=][[:space:]]*"?[^,}]+"?,?[[:space:]]*$'
if ! grep -qix 'dependencies' <<< "$LABELS" \
    && grep -qE "$root_manifest_re" <<< "$FILES" \
    && files_json=$(gh api "repos/$REPO/pulls/$PR/files" --paginate \
        --jq '[.[] | {filename, patch: (.patch // "")}]' 2>/dev/null | jq -s add) \
    && [[ -n "$files_json" && "$files_json" != "null" ]]; then
  own_version_only=1
  saw_root_version=0
  while IFS= read -r f; do
    grep -qE "$dep_manifest_re" <<< "$f" || continue
    patch=$(printf '%s' "$files_json" | jq -r --arg f "$f" \
      '.[] | select(.filename == $f) | .patch')
    if [[ -z "$patch" ]]; then own_version_only=0; break; fi
    changed=$(grep -E '^[+-]' <<< "$patch" \
      | grep -vE '^(\+\+\+|---)' | grep -vE '^[+-][[:space:]]*$' || true)
    non_version=$(grep -vE "$version_line_re" <<< "$changed" || true)
    if [[ -n "$non_version" ]]; then own_version_only=0; break; fi
    if [[ -n "$changed" ]] && grep -qE "$root_manifest_re" <<< "$f"; then
      saw_root_version=1
    fi
  done <<< "$FILES"
  if [[ "$own_version_only" = 1 && "$saw_root_version" = 1 ]]; then
    echo not-dep
    exit 0
  fi
fi

if grep -qiE '(^|[^a-z])major([^a-z]|$)' <<< "$LABELS" \
    || grep -qiE 'version-update:[[:space:]]*semver-major|update-type:[[:space:]]*major' <<< "$BODY" \
    || grep -qiE '\bmajor\b' <<< "$TITLE"; then
  echo dep-major
  exit 0
fi
case "$HEAD_BRANCH" in renovate/major*) echo dep-major; exit 0 ;; esac

non_major=0
if grep -qiE 'version-update:[[:space:]]*semver-(minor|patch)|update-type:[[:space:]]*(minor|patch)' <<< "$BODY"; then
  non_major=1
fi
versions=$(grep -oE '\bv?[0-9]+(\.[0-9]+)*\b' <<< "$TITLE" | sed 's/^v//' | sort -u || true)
if [[ -n "$versions" ]]; then
  major_count=$(printf '%s\n' "$versions" | cut -d. -f1 | sort -u | grep -c .)
  version_count=$(printf '%s\n' "$versions" | grep -c .)
else
  major_count=0
  version_count=0
fi
if [[ "$major_count" -ge 2 ]]; then
  echo dep-major
  exit 0
fi
if [[ "$version_count" -ge 2 ]]; then
  minor_count=$(printf '%s\n' "$versions" | cut -d. -f2 | sort -u | grep -c .)
  sole_major=$(printf '%s\n' "$versions" | cut -d. -f1 | sort -u)
  # 0.x minor bumps are semver-breaking, so same-major clears the hold only at >=1.
  if [[ "$sole_major" != "0" || "$minor_count" -lt 2 ]]; then
    non_major=1
  fi
fi

if [[ "$non_major" = 0 ]]; then
  echo dep-hold
  exit 0
fi
echo dep
