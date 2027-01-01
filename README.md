# tool-pr-automation

> Central reusable workflows for the DevArts Lab PR automation chain.

DevArts Lab project. Agent conventions: [AGENTS.md](AGENTS.md).

## What this repo is

- Hosts the lab PR automation workflows as reusable workflows (`on: workflow_call`).
- Logic changes land here once; consumer repos hold thin caller stubs only.
- Caller stubs live in `stubs/`; the seeder installs them into fleet repos.
- `classify-dep-pr.sh` is fetched by the merge path from the repo the caller pinned, resolved via `job.workflow_ref`; no org literal, so the hub ports to any org unchanged.

## Workflows

| File                        | Caller triggers                                            | Consumed secret            |
| --------------------------- | ---------------------------------------------------------- | -------------------------- |
| `actions/ci` (composite)    | push, pull_request, workflow_dispatch                      | none                       |
| `auto-pr.yml`               | push                                                       | LAB_AUTOMATION_PRIVATE_KEY |
| `auto-merge-on-approve.yml` | pull_request_review, check_run, workflow_run (workflow ci) | LAB_AUTOMATION_PRIVATE_KEY |
| `conflict-watch.yml`        | push, pull_request, cron, workflow_dispatch                | none (mapping optional)    |

## Consuming

- Pin `@v1` in caller stubs; the canary cohort pins `@v1-canary`.
- Pass `LAB_AUTOMATION_PRIVATE_KEY` by name; `vars`, `secrets`, `github` resolve in the caller context.
- `ci` is a composite action (keeps the required `test` check name); the other three are reusable workflows.
- `auto-pr` bounds the default token at workflow level to read-only contents and pull-requests; `auto-merge-on-approve` sets `permissions: {}`.
- `conflict-watch` and `ci` declare no workflow-level permissions; each scopes its own jobs.

## Releases

- `v1-canary` moves on every merge to `main`; canary cohort repos absorb each release first.
- `v1` promotes only after the canary bake: one green end-to-end cycle per canary repo or 7 days clean.
- Rollback: repoint `v1` to the previous sha; no per-repo PRs needed.
- Promotion checklist for a payload change:
  - bump `# stub-schema: N` in the touched `stubs/` file (hub CI job `stub-schema` fails without it)
  - land the change on `main`; move `v1-canary` to the merge sha
  - confirm the bake: one green auto-pr -> review -> auto-merge cycle per `canary-repos.txt` entry, or 7 days with no seeder DRIFT lines
  - fast-forward `v1` to the same sha; caller stubs on `@v1` pick it up without PRs
  - rollback: repoint `v1` to the previous sha; the seeder flags schema mismatches as UPD only when the remote is behind, so a `v1` rollback does not trigger stub rewrites

## Support

[Open an issue](https://github.com/DevArtsLab/tool-pr-automation/issues).

## License

MIT. See [LICENSE](LICENSE).

## Credits

Built by [DevArts Lab](https://devartslab.com).
