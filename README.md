# ofnreview

Evidence for [Open Food Network](https://github.com/openfoodfoundation/openfoodnetwork)
pull requests.

OFN's review and testing capacity is small: three core developers do most
reviews, and a few volunteers test on shared staging servers. A PR usually
arrives as a diff plus prose, and reviewers and testers then produce the
verification themselves. ofnreview moves that work to the author's side, so a
PR arrives with evidence a reviewer can trust and a tester can follow.

Status: early, used by its authors on their own OFN PRs.

## Commands

| Command | What it does |
|---|---|
| `ofnreview doctor` | Checks that the dev environment tells the truth (Ruby/Node versions, dev DB migrated, seeds, stale `node_modules`, Chrome, disk). |
| `ofnreview check` | Deterministic pre-flight on the branch diff, in seconds: data migrations missing for new constraints, feature toggles a tester must enable, edited migrations, locale files, debug code, swagger deletions, PR description gaps, rubocop/haml-lint on changed lines. |
| `ofnreview prove` | Measured checks: each new spec must fail without the fix. Failures are rerun once; busy ports, browser timeouts and failures that also happen without the PR are reported separately, not as broken specs. |
| `ofnreview scenario` | Runs a scenario (data + browser steps + expectations) on base and head and compares them: fixed, regression, pre-existing. See [docs/scenarios.md](docs/scenarios.md). |
| `ofnreview publish` | Hosts the pack's screenshots in a public gist (one per PR) and writes a copy of the pack whose image links GitHub renders. GitHub only uploads images (`gh pr comment --attach`) for people with write access to the repository; contributors work from forks. Never comments: prints the `gh pr comment` command. Needs the `gist` scope (`gh auth refresh -s gist`). |
| `ofnreview brief` | Builds the evidence pack and a "How to test" sheet for non-developer testers. For PRs that change an API (v0, v1, DFC), adds an API sheet: how to get a token, a curl command per changed endpoint, expected responses and an example body, from the PR's swagger documents. |
| `ofnreview metrics` | Review and testing metrics from GitHub, to measure whether any of this helps. |
| `ofnreview usage` | Records LLM token use and cost per PR. |

## Requirements

A working native OFN development setup (see OFN's `GETTING_STARTED.md`): the
Ruby version OFN pins, PostgreSQL, Redis, Chrome, and `gh` for GitHub data.
ofnreview itself uses only Ruby's standard library.

```
git clone https://github.com/nicolasVr/ofnreview
export PATH="$PWD/ofnreview/bin:$PATH"
cd ~/path/to/openfoodnetwork   # or set OFN_DIR
ofnreview doctor
ofnreview check
```

Environment: `OFN_DIR` (OFN checkout), `OFNREVIEW_HOME` (worktrees, caches,
runs), `OFN_BASE_REF` (default `upstream/master`), and OFN's usual
`OFN_DB_*` variables.

## Safety

- Never modifies your OFN checkout: base and head are built in git worktrees.
- Only creates and drops its own databases (`ofnreview_*`); never writes to
  your development or test databases (`doctor` only reads the dev database).
- When a ref's `yarn.lock` differs from your checkout's, installs that ref's JS
  packages from yarn's offline cache inside its own worktree; otherwise shares
  your `node_modules`.
- Runs OFN commands with the Ruby and Node versions OFN pins, even when it is
  itself launched from a tool that pins other versions (`nodenv exec`, `rbenv`).
- Read-only on GitHub: it never comments, labels or edits anything. The
  evidence pack is a draft for a human to post. The one write is
  `ofnreview publish`, which puts the pack's screenshots in a public gist of
  the user so a comment can show them.

## Where the rules come from

Each check cites its source: the OFN agent-guidance files (GOAT), OFN's
review checklist, or a real incident (for example, the data-migration check
comes from the May 2026 production bug caused by a required association
merged without a data migration). `script/replay-merged` replays the checks on
recently merged upstream PRs to measure noise.

## Licence

[AGPL-3.0](LICENSE), the same licence as Open Food Network.
