---
name: ofnreview
description: Use when working on an Open Food Network (OFN) issue or PR - starting an issue (concept scenario from the issue), checking a change is done (doctor, check, prove, scenario compare), or preparing a PR description or evidence pack (brief), including for a PR that is not checked out. Produces evidence a reviewer can trust and a test sheet non-developer testers can follow.
---

# ofnreview: make the PR carry its own evidence

OFN has three core reviewers and a few volunteer testers who are not
developers. Every minute they spend reproducing, setting up data or guessing
how to turn a feature on is the bottleneck. Your job is to hand them evidence,
not prose.

Tool: `~/ofnreview/ofnreview/bin/ofnreview` (put `~/ofnreview/ofnreview/bin` on
PATH). Run it from the OFN checkout (`~/ofn/openfoodnetwork`) or set `OFN_DIR`.
It never modifies the checkout, never writes to the dev/test databases
(`doctor` only reads the dev DB), and is read-only on GitHub except for
`publish`, which writes to a gist.

## Roles

- **You (the agent)**: run the commands, draft scenarios and the pack.
- **Nicolas (the author)**: approves the scenario's `verify` titles against
  the issue, decides on each warning, edits and posts everything. Product,
  permission and design questions go to him; he takes them to the product team.

## Which PR: never switch branches

Do not `git checkout` or `git switch` in the OFN checkout to look at another
PR: Nicolas may have work in progress there. Use a ref instead:

```
git fetch upstream pull/N/head:refs/ofnreview/pr-N   # repeat after each push
H=refs/ofnreview/pr-N
```

and pass `--head $H` to `check`, `prove`, `scenario compare` and `brief`.
Without `--head`, the commands use the checkout's current branch.

Refs that pin a Ruby not installed here (OFN moved to Ruby 4.0.10 on 23 Nov
2026) fail with a clear message: report it, do not install Ruby.

## Workflow

1. **Environment**: `ofnreview doctor`. Fix or report FAILs first; a stale dev
   DB or `node_modules` produces fake bugs and fake flaky specs.

2. **Concept scenario, before code** — for user-visible changes, permissions
   or money. Skip it for refactors, dependency bumps, CI changes and API-only
   PRs (the pack's API sheet covers those).
   - Write `~/ofnreview/ofnreview/scenarios/<issue>-<slug>.rb` (DSL:
     `~/ofnreview/ofnreview/docs/scenarios.md`; example:
     `scenarios/examples/shopfront_open_order_cycle.rb`).
   - `setup`: only the data the issue describes, with FactoryBot; a realistic
     topology when it matters (hub, producer, permissions); a record created
     the old way if the PR adds a migration. Never copy logic from the fix.
   - `step` and `verify` titles in the user's words: they become the tester's
     sheet. 3–8 events per scenario; one scenario per need in the issue.
   - **`verify` expectations come from the issue's acceptance criteria or bug
     report, never from the fix.**
   - Show Nicolas `ofnreview scenario list FILE` and wait for his OK on the
     verify titles.
   - Run it on master: `ofnreview scenario run FILE --ref upstream/master`.
     A bug's verify should fail there. If data or permissions behave
     differently from what the issue assumes, stop and tell Nicolas.
   - Do not commit or push scenario files to the ofnreview repo (public)
     unless Nicolas asks.

3. **Implement**, with specs as usual (`~/ofn/AGENTS.md`, GOAT files). Never
   edit a `verify` to match the code: a changed expectation is a scope change;
   tell Nicolas.

4. **Before saying "done"** (commit first: `prove` uses committed code):
   - `ofnreview check [--head $H] [--pr N]`: fix errors; for each warning,
     fix it or say why it is fine.
   - `ofnreview prove [--head $H] --format json > /tmp/prove-N.json`
     (~10 min the first time; system specs compile assets). Failures are rerun
     once before being judged. Every new example must `bite`.
     - `broken`: fails with the fix. Read the exception before blaming the PR.
     - `no-bite`: passes without the fix, so it does not test the change:
       rewrite or drop it. If it deliberately checks that something stays the
       same, ask Nicolas, then rerun with `--accept-no-bite file:line` and say
       why in the PR.
     - Not against the PR: `environment` (busy port, browser timeout, service
       down: the report names the process holding a port), `pre-existing`
       (an old example failing the same way without the PR), "passed only on
       rerun" (cold start or flaky). Mention them; do not change the PR for them.
     - Raw reports: `~/ofnreview/work/runs/prove-<sha>/` (`base-listing.json`
       is a dry run: names only, no results).
   - With a scenario: `ofnreview scenario compare FILE [--head $H]`. Expect
     `fixed` for the issue's verifies and no `regression`. `pre-existing`
     failures are not caused by the PR: mention them, do not fix them here.
     Note the output directory it prints.

5. **Evidence pack**:
   ```
   ofnreview brief [--head $H] --pr N --prove /tmp/prove-N.json \
     [--scenario FILE --compare DIR] --out ~/pidev/ofn/ofnreview/N-evidence-pack.md
   ```
   Then commit and push it in `~/pidev` (allowed by the global rules).
   - The pack holds a browser "How to test" sheet, an API sheet when the PR
     changes swagger-documented endpoints (v0, v1, DFC), pre-flight results,
     spec bites, scenario results, files without a dedicated spec, questions
     for people, and unresolved review threads.
   - Tell Nicolas what to look at first: `no-bite` and `broken` examples,
     regressions, unanswered review threads, product questions.
   - Not covered: webhooks and external integrations (Taler, DFC partners).
     Say so; their test instructions are written by hand.
   - Screenshots: `brief` only points to the run directory. Copy the useful
     ones next to the pack (`N-screenshots/`, cropped with ImageMagick
     `convert -crop`) and link them relatively (`![](N-screenshots/x.png)`).

5b. **Publish on the PR** (only when Nicolas asks for it):
   ```
   ofnreview publish ~/pidev/ofn/ofnreview/N-evidence-pack.md --pr N --dry-run
   ofnreview publish ~/pidev/ofn/ofnreview/N-evidence-pack.md --pr N
   ```
   - `--dry-run` lists the images and refuses a pack that still shows paths of
     this machine (`/home/...`): remove those lines first.
   - The real run puts the screenshots in a public gist (one per PR, file
     names prefixed with the head commit, so an earlier comment keeps its
     images), checks they load, and writes `N-evidence-pack.github.md`.
   - Why a gist: `gh pr comment --attach` needs write access to the repo,
     which contributors working from a fork do not have.
   - Then show Nicolas the first lines of the `.github.md` copy and post it
     only after his OK, with the command `publish` prints
     (`gh pr comment N -R openfoodfoundation/openfoodnetwork --body-file ...`).
     For a pack already posted, `gh pr comment N --edit-last` replaces it.
   - The gist is public: screenshots of test data only.

6. **Usage** (when Nicolas asks): pi sessions are
   `~/.pi/agent/sessions/<project-dir-slug>/*.jsonl` (subagent runs are
   counted automatically).
   `ofnreview usage record --pr N --session FILE [--since ISO --until ISO]`;
   `ofnreview usage report`.

7. **Tidy up**: `ofnreview cleanup` drops leftover throwaway databases; keep
   worktrees and templates (they make the next run fast) unless disk is short.

## Rules

- Never post anything (GitHub, Slack, forum) without Nicolas's explicit OK:
  the pack is a draft for him. `publish` creates a public gist: ask first too.
- Never push to the OFN repos; never open or update a PR.
- Do not answer product, permission or design questions in code: list them.
- Say what was measured and what you wrote. A model-written expectation is
  not a measured fact.
- If a check is wrong (noise), note it for the ofnreview repo; do not
  silence or work around it.
