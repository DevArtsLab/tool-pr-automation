#!/usr/bin/env bash
# Classify a pull request for the dependency-update hold.
# Inputs (env): REPO PR TITLE BODY LABELS HEAD_BRANCH FILES
# Output (stdout): not-dep | dep | dep-major | dep-hold (cannot rule out a major bump)
# Removed files are excluded upstream, so deleting a manifest does not trip the hold.
# dependabot.yml counts as a dep manifest for bot PRs; .github/workflows/ files count
# only on renovate/* or dependabot/* branches, so unlabeled action bumps still hit the
# hold; fleet-sync/* rollout branches are exempt because the lab app ships workflow PRs
# that must not dependency-hold. A manifest diff whose every changed line is the
# package's own `version` field is a self-version bump (release branch), not a
# dependency update; nested version keys (TOML dep tables, hosted pubspec deps) and
# workflow action bumps keep the hold.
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
# package's own `version` field. Every +/- line inside dep-manifest and bot
# workflow files must be an own-version assignment; a single other line (a real
# dependency spec or action bump) keeps the hold. TOML `version` lines count as
# own only inside a package section, resolved against the file's head-ref
# content since dependency tables also carry `version` keys; a `[[package]]`
# lockfile entry counts as own only when it has no `source` field (local/root
# crates), since registry and git entries are real dependencies. For YAML the
# version line must sit at column 0, since a nested `version:` marks a hosted
# dependency. Missing patches or labeled dep PRs stay held.
root_manifest_re='(^|/)(pyproject\.toml|package\.json|Cargo\.toml|pubspec\.yaml)$'
version_line_re='^[+-][[:space:]]*"?(version)"?[[:space:]]*[:=][[:space:]]*"?[^,}]+"?,?[[:space:]]*$'
yaml_own_version_re='^[+-]"?version"?[[:space:]]*:'
# TOML-family manifests (including lockfiles whose `version =` keys describe
# dependency entries, and Pipfile which is TOML); YAML manifests plus
# pubspec.lock, where a nested `version:` marks a hosted dependency.
toml_file() {
  case "$1" in
    *.toml|*Cargo.lock|*poetry.lock|*uv.lock|*Pipfile|*.hcl) return 0 ;;
    *) return 1 ;;
  esac
}
yaml_file() {
  case "$1" in
    *.yaml|*.yml|*pubspec.lock) return 0 ;;
    *) return 1 ;;
  esac
}
# Returns 0 when the line at 1-based position $2 in file content $1 sits inside
# a package-own TOML section: [package]/[project]/[tool.poetry]/
# [workspace.package], or a source-less [[package]] lockfile entry.
toml_own_version_at() {
  printf '%s\n' "$1" | awk -v n="$2" '
    { lines[NR] = $0; last = NR }
    NR <= n && /^[[:space:]]*\[/ { hdr = $0; hln = NR }
    END {
      gsub(/[[:space:]]/, "", hdr)
      if (hdr ~ /^\[(package|project|tool\.poetry|workspace\.package)\]$/) exit 0
      if (hdr != "[[package]]") exit 1
      for (i = hln + 1; i <= last; i++) {
        if (lines[i] ~ /^[[:space:]]*\[/) break
        if (lines[i] ~ /^[[:space:]]*source[[:space:]]*=.*(registry|git|url)/) exit 1
      }
      exit 0
    }'
}
pv_saw_change=0
patch_own_version_only() {
  local file=$1 patch=$2 content=${3-} line rest is_toml=0 is_yaml=0 new_ln=0
  pv_saw_change=0
  toml_file "$file" && is_toml=1
  yaml_file "$file" && is_yaml=1
  while IFS= read -r line; do
    case "$line" in
      @@*)
        [[ "$line" =~ \+([0-9]+) ]] && new_ln=$((BASH_REMATCH[1] - 1)) ;;
      '+++ '*|'--- '*|\\*) ;;
      [+-]*)
        rest=${line:1}
        [[ "$rest" =~ ^[[:space:]]*$ ]] && continue
        pv_saw_change=1
        [[ "$line" == +* ]] && new_ln=$((new_ln + 1))
        if [[ "$is_toml" = 1 ]]; then
          grep -qE "$version_line_re" <<< "$line" \
            && toml_own_version_at "$content" "$new_ln" || return 1
        elif [[ "$is_yaml" = 1 ]]; then
          [[ "$line" =~ $yaml_own_version_re ]] || return 1
        elif [[ "$file" == *.json ]]; then
          # JSON manifests: "version" keys name the package, dep constraints
          # use name->range entries that fail version_line_re anyway.
          grep -qE "$version_line_re" <<< "$line" || return 1
        else
          # Other formats (Terraform version =, gemspec, Gradle) use
          # `version` for dependency constraints; keep the hold.
          return 1
        fi ;;
      *)
        new_ln=$((new_ln + 1)) ;;
    esac
  done <<< "$patch"
  return 0
}
if ! grep -qix 'dependencies' <<< "$LABELS" \
    && grep -qE "$root_manifest_re" <<< "$FILES" \
    && files_json=$(gh api "repos/$REPO/pulls/$PR/files" --paginate \
        --jq '[.[] | {filename, patch: (.patch // ""), contents_url}]' 2>/dev/null | jq -s add) \
    && [[ -n "$files_json" && "$files_json" != "null" ]]; then
  own_version_only=1
  saw_root_version=0
  while IFS= read -r f; do
    grep -qE "($dep_manifest_re|$bot_manifest_re)" <<< "$f" || continue
    patch=$(printf '%s' "$files_json" | jq -r --arg f "$f" \
      '.[] | select(.filename == $f) | .patch')
    if [[ -z "$patch" ]]; then own_version_only=0; break; fi
    content=''
    if toml_file "$f" \
        && grep -qE '^[+-][[:space:]]*"?version"?[[:space:]]*[:=]' <<< "$patch"; then
      contents_url=$(printf '%s' "$files_json" | jq -r --arg f "$f" \
        '.[] | select(.filename == $f) | .contents_url // ""')
      content=$(gh api "$contents_url" \
        -H 'Accept: application/vnd.github.raw' 2>/dev/null || true)
    fi
    if ! patch_own_version_only "$f" "$patch" "$content"; then
      own_version_only=0
      break
    fi
    if [[ "$pv_saw_change" = 1 ]] && grep -qE "$root_manifest_re" <<< "$f"; then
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
