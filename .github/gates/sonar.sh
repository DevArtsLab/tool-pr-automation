# Merge gate: SonarCloud Code Analysis. Env: REPO, SHA; GH_TOKEN = job token.
# exit 0 = pass, 1 = hold. An absent run passes: required-status-checks
# bound repos; repos without Sonar must not be held forever.
set -euo pipefail

CHECK_NAME="SonarCloud Code Analysis"

check_runs=$(gh api "repos/$REPO/commits/$SHA/check-runs" --paginate 2>/dev/null) || {
  echo "check-runs lookup failed; holding merge"
  exit 1
}
sonar_run=$(printf '%s' "$check_runs" | jq -s \
  --arg name "$CHECK_NAME" \
  '[.[].check_runs[] | select(.name == $name)] | sort_by(.id) | last // empty')
[ -z "$sonar_run" ] && exit 0

sonar_status=$(printf '%s' "$sonar_run" | jq -r .status)
if [ "$sonar_status" != "completed" ]; then
  echo "$CHECK_NAME still $sonar_status; holding merge until it completes"
  exit 1
fi
new_issues=$(printf '%s' "$sonar_run" | jq -r '.output.summary // ""' \
  | grep -oE '\[[0-9]+ New issues?\]' | grep -oE '[0-9]+' | head -1 || true)
if [ -z "$new_issues" ]; then
  echo "$CHECK_NAME summary carries no new-issue count; holding merge"
  exit 1
fi
if [ "$new_issues" -gt 0 ]; then
  echo "$CHECK_NAME reports $new_issues new issue(s); holding merge until zero"
  exit 1
fi
exit 0
