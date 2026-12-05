---
name: ofnreview
description: Use when working on an Open Food Network (OFN) issue or PR in an OFN checkout - before coding (concept scenario from the issue), before saying a change is done (doctor, check, prove), and before drafting a PR description (brief). Produces evidence a reviewer can trust and a test sheet non-developer testers can follow.
---

# ofnreview: make the PR carry its own evidence

OFN has three core reviewers and a few volunteer testers who are not
developers. Every minute they spend reproducing, setting up data or guessing
how to turn a feature on is the bottleneck. Your job is to hand them evidence,
not prose.

Tool: `ofnreview` (`~/ofnreview/ofnreview/bin/ofnreview`, run from the OFN
checkout or with `OFN_DIR`). Read-only on GitHub; never modifies the checkout;
never writes to the dev/test databases (`doctor` only reads the dev DB).

## Workflow

1. **Environment first**: `ofnreview doctor`. Fix FAILs before anything else;
   a stale dev DB or `node_modules` produces fake bugs and fake flaky specs.

2. **Concept scenario before code** (when the change is user-visible or
   touches permissions or money). Write `scenarios/<issue>-<slug>.rb` in the
   ofnreview repo (`docs/scenarios.md` for the DSL):
   - the data the issue describes (`setup`, FactoryBot), the user (`login_as`),
     the toggle (`toggle`), the steps a person would take;
   - **expectations (`verify`) from the issue's acceptance criteria or bug
     report, never from your fix.** Write them before the fix.
   - Run it on master: `ofnreview scenario run FILE --ref upstream/master`.
     A bug report's verify should fail there. If the permission chain or data
     shape behaves differently from what the issue assumes, stop and tell the
     human: that is a product question, cheaper now than after the code.

3. **Implement**, with specs as usual (OFN AGENTS.md / GOAT files).

4. **Before saying "done"**:
   - `ofnreview check` — fix errors; for each warning, fix it or be ready to
     say why it is fine.
   - `ofnreview prove --format json > /tmp/prove.json` (commit first: prove uses
     committed code) — every new example must `bite` (fail without the fix).
     A `no-bite` example does not test the change: rewrite it.
   - `ofnreview scenario compare FILE` — expect `fixed` for the issue's verifies,
     no `regression`. `pre-existing` failures are not yours: mention, don't fix.

5. **Evidence pack**: `ofnreview brief --prove /tmp/prove.json --compare <dir> --scenario FILE [--pr N] --out <path>`.
   Use its "How to test" section as the PR's "What should we test?" (edit the
   one-sentence summary), and its evidence sections in the PR body or a comment
   draft. Screenshots from the compare directory are for the human to attach.

6. **Record usage**: `ofnreview usage record --pr N --session <pi session file>`.

## Rules

- Never post anything: the pack is a draft for the human (global hard stop).
- Product, permission and design questions in the pack are for humans; do not
  answer them yourself in code.
- Say what was measured and what you wrote. Do not present a model-written
  expectation as a measured fact.
- If a check is wrong (noise), note it for the ofnreview repo; do not silence it.
