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
# own only inside a package section, resolved against head-ref content for `+`
# lines and base-ref content for `-` lines, since dependency tables also carry
# `version` keys; a `[[package]]`
# lockfile entry counts as own only when its source is local or absent
# (root crates, workspace members, path deps), since registry, git, url and
# direct sources are real dependencies. For JSON the `version` key must sit at
# top level or in the lockfile's `packages.""` root entry, since nested keys
# (overrides, feature options, deps literally named "version") are dependency
# fields. For YAML the version line must sit at column 0, since a nested
# `version:` marks a hosted dependency. Missing patches or labeled dep PRs
# stay held.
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
# Returns 0 when the line at 1-based position $3 in file $1 with head content
# $2 sits inside a package-own TOML section: [package]/[project]/[tool.poetry]/
# [workspace.package], or a [[package]] lockfile entry whose source is local
# (absent, or path/directory/editable/virtual/workspace/file). poetry.lock
# entries are always dependencies. Section resolution skips lines inside
# TOML multiline strings, whose contents may lead with '['.
toml_own_version_at() {
  printf '%s\n' "$2" | awk -v n="$3" -v file="$1" '
    BEGIN { ap = sprintf("%c", 39) }
    {
      lines[NR] = $0; last = NR
      if (st == 0 && NR <= n && $0 ~ /^[[:space:]]*\[/) { hdr = $0; hln = NR }
      if (st == 3 || st == 4) strline[NR] = 1
      line = $0; L = length(line); i = 1
      while (i <= L) {
        c = substr(line, i, 1)
        if (st == 0) {
          if (c == "#") break
          if (c == "\"") {
            if (substr(line, i + 1, 2) == "\"\"") { st = 3; i += 3 }
            else { st = 1; i++ }
            continue
          }
          if (c == ap) {
            if (substr(line, i + 1, 2) == ap ap) { st = 4; i += 3 }
            else { st = 2; i++ }
            continue
          }
          i++
          continue
        }
        if (st == 1) {
          if (c == "\\") { i += 2; continue }
          if (c == "\"") st = 0
          i++
          continue
        }
        if (st == 2) {
          if (c == ap) st = 0
          i++
          continue
        }
        if (st == 3) {
          if (substr(line, i, 3) == "\"\"\"") { st = 0; i += 3 } else i++
          continue
        }
        if (substr(line, i, 3) == ap ap ap) { st = 0; i += 3 } else i++
      }
    }
    END {
      gsub(/[[:space:]]/, "", hdr)
      if (hdr ~ /^\[(package|project|tool\.poetry|workspace\.package)\]$/) exit 0
      if (hdr != "[[package]]" || file ~ /(^|\/)poetry\.lock$/) exit 1
      for (i = hln + 1; i <= last; i++) {
        if (strline[i]) continue
        l = lines[i]; gsub(/[[:space:]]/, "", l)
        if (l ~ /^\[\[/) {
          if (l ~ /^\[\[package\./) { srcsub = 0; continue }
          break
        }
        if (l ~ /^\[/) {
          if (l ~ /^\[package\.source\]$/) { saw_srcsub = 1; srcsub = 1 }
          else srcsub = 0
          continue
        }
        if (srcsub) {
          if (l ~ /^type=/) {
            if (l ~ /"(file|directory)"/) src_local = 1; else exit 1
          }
          continue
        }
        if (l ~ /^source=/) {
          if (l ~ /(registry|git|url|direct)=/ \
              || l ~ /(registry|sparse|git)\+/ \
              || l ~ /type="(git|url|legacy|hg|svn)"/) exit 1
          if (l !~ /(path|directory|editable|virtual|workspace)=/ \
              && l !~ /type="(file|directory)"/) exit 1
        }
      }
      if (saw_srcsub && !src_local) exit 1
      exit 0
    }'
}
# Returns 0 when the `version` key at 1-based line $2 of JSON content $1 sits
# at top level or in a lockfile's `packages.""` root entry; deeper paths (vcpkg
# overrides, devcontainer feature options, deps literally named "version")
# describe dependencies. JSONC `//` and `/* */` comments are skipped.
json_own_version_at() {
  [[ -n "$1" ]] || return 1
  printf '%s\n' "$1" | awk -v n="$2" '
    BEGIN { anon = sprintf("%c", 1); depth = 0; pending = anon; blk = 0 }
    NR > n { next }
    {
      line = $0; L = length(line); i = 1
      while (i <= L) {
        c = substr(line, i, 1)
        if (blk) {
          if (c == "*" && substr(line, i + 1, 1) == "/") { blk = 0; i += 2 }
          else i++
          continue
        }
        if (c == "/" && substr(line, i + 1, 1) == "/") break
        if (c == "/" && substr(line, i + 1, 1) == "*") { blk = 1; i += 2; continue }
        if (c == "{" || c == "[") { stk[++depth] = pending; pending = anon; i++; continue }
        if (c == "}" || c == "]") { depth--; i++; continue }
        if (c == "\"") {
          j = i + 1; s = ""
          while (j <= L) {
            ch = substr(line, j, 1)
            if (ch == "\\") { j += 2; continue }
            if (ch == "\"") break
            s = s ch; j++
          }
          k = j + 1
          while (k <= L && substr(line, k, 1) ~ /[ \t]/) k++
          if (substr(line, k, 1) == ":") {
            m = k + 1
            while (m <= L && substr(line, m, 1) ~ /[ \t]/) m++
            t = substr(line, m, 1)
            if (t == "{" || t == "[") pending = s
            else if (NR == n && s == "version") {
              ld = depth
              for (d = 1; d <= depth; d++) lstk[d] = stk[d]
            }
            i = m; continue
          }
          i = j + 1; continue
        }
        i++
      }
    }
    END {
      if (ld == 1 && lstk[1] == anon) exit 0
      if (ld == 3 && lstk[1] == anon && lstk[2] == "packages" && lstk[3] == "") exit 0
      exit 1
    }'
}
pv_saw_change=0
patch_own_version_only() {
  local file=$1 patch=$2 content=${3-} bcontent=${4-} \
    line rest is_toml=0 is_yaml=0 new_ln=0 old_ln=0 ref_content ref_ln
  pv_saw_change=0
  toml_file "$file" && is_toml=1
  yaml_file "$file" && is_yaml=1
  while IFS= read -r line; do
    case "$line" in
      @@*)
        [[ "$line" =~ -([0-9]+) ]] && old_ln=$((BASH_REMATCH[1] - 1))
        [[ "$line" =~ \+([0-9]+) ]] && new_ln=$((BASH_REMATCH[1] - 1)) ;;
      '+++ '*|'--- '*|\\*) ;;
      [+-]*)
        rest=${line:1}
        if [[ "$line" == +* ]]; then
          new_ln=$((new_ln + 1)); ref_content=$content; ref_ln=$new_ln
        else
          old_ln=$((old_ln + 1)); ref_content=$bcontent; ref_ln=$old_ln
        fi
        [[ "$rest" =~ ^[[:space:]]*$ ]] && continue
        pv_saw_change=1
        if [[ "$is_toml" = 1 ]]; then
          grep -qE "$version_line_re" <<< "$line" \
            && toml_own_version_at "$file" "$ref_content" "$ref_ln" || return 1
        elif [[ "$is_yaml" = 1 ]]; then
          [[ "$line" =~ $yaml_own_version_re ]] || return 1
        elif [[ "$file" == *.json ]]; then
          grep -qE "$version_line_re" <<< "$line" \
            && json_own_version_at "$ref_content" "$ref_ln" || return 1
        else
          # Other formats (Terraform version =, gemspec, Gradle) use
          # `version` for dependency constraints; keep the hold.
          return 1
        fi ;;
      *)
        new_ln=$((new_ln + 1)); old_ln=$((old_ln + 1)) ;;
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
    bcontent=''
    if { toml_file "$f" || [[ "$f" == *.json ]]; } \
        && grep -qE '^[+-][[:space:]]*"?version"?[[:space:]]*[:=]' <<< "$patch"; then
      contents_url=$(printf '%s' "$files_json" | jq -r --arg f "$f" \
        '.[] | select(.filename == $f) | .contents_url // ""')
      content=$(gh api "$contents_url" \
        -H 'Accept: application/vnd.github.raw' 2>/dev/null || true)
      if grep -qE '^-[[:space:]]*"?version"?[[:space:]]*[:=]' <<< "$patch"; then
        if [[ -z "${base_sha_seen-}" ]]; then
          base_sha_seen=1
          base_sha=$(gh api "repos/$REPO/pulls/$PR" --jq '.base.sha' 2>/dev/null || true)
        fi
        [[ -n "${base_sha-}" ]] \
          && bcontent=$(gh api "${contents_url%%\?*}?ref=$base_sha" \
            -H 'Accept: application/vnd.github.raw' 2>/dev/null || true)
      fi
    fi
    if ! patch_own_version_only "$f" "$patch" "$content" "$bcontent"; then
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
