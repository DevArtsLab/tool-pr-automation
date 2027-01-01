# Agent Guide

tool-pr-automation - DevArts Lab project. Central reusable workflows for lab PR automation.

## Project map

- `.github/workflows/{auto-pr,auto-merge-on-approve,conflict-watch}.yml`: reusable workflows consumed by fleet caller stubs via `uses: DevArtsLab/tool-pr-automation/...@<tag>`.
- `.github/actions/ci/action.yml`: composite action consumed by the ci caller stub via `uses: DevArtsLab/tool-pr-automation/.github/actions/ci@<tag>`; preserves the required `test` check name.
- `.github/workflows/hub-ci.yml`: this repo's own check; emits the required `test` check.
- `.github/scripts/classify-dep-pr.sh`: dependency-PR classifier; the merge path fetches it from the caller-pinned hub repo (parsed out of `job.workflow_ref`, org-agnostic) with a blob-sha integrity check.
- `.github/scripts/check-declared-secrets.py`: gate failing when a reusable file references `secrets.<NAME>` not declared under `on.workflow_call.secrets`.
- `.github/scripts/check-stub-schema-bump.sh`: gate failing when a hub payload changes without an added `# stub-schema:` line in `stubs/`.
- `.github/scripts/audit-allow-sentinels.sh`: fleet audit flagging `.github/*allow-*` sentinels that are UNKNOWN to the ci action or STALE against the repo tree.
- `stubs/`: reference caller stubs installed into fleet repos by the seeder; `stub-schema` version comment gates rewrites.
- `.github/workflows/stub-seeder.yml`: fleet control plane (workflow_dispatch + weekly schedule); installs missing stubs, upgrades stubs on schema bump, replaces legacy full-copy workflows, deletes `fleet-sync.yml` and per-repo `classify-dep-pr.sh`, provisions CODEOWNERS/sentinels, audits shadowing vars; skips ciphertext files.
- `.github/fleet-exclude.txt`: repos out of seeder scope.
- `.github/canary-repos.txt`: the canary cohort allowed to pin `@v1-canary`; other repos pinning anything but `@v1` audit as DRIFT.

## Verification

- `python3 .github/scripts/check-declared-secrets.py .github/workflows/*.yml .github/actions/*/action.yml` must pass before any workflow or action edit ships.
- A change to a reusable file is a fleet-wide behavior change; release via `v1-canary` first, promote `v1` only after the bake gate.

## Documentation style

- One sentence per line in prose.
- Multi-fact statements become unordered lists; sub-bullets for items that enumerate parts of a parent.
- No paragraph blobs in any markdown file.
- Command blocks carry no `#` comments; explanation goes in prose around the block.
- Documents state current truth only; removed or replaced behavior is omitted unless needed for migration, incident analysis, or audit.
