# AGENTS.md — ofnreview

Instructions for anyone (human or coding agent) changing this repository.

## What this is

A command-line tool that makes Open Food Network (OFN) pull requests carry their
own evidence: deterministic checks, measured checks ("does the new spec fail
without the fix?"), scenarios run on base and head, and an evidence pack with a
test sheet for non-developer testers. Plan and rationale: `docs/` and `README.md`.

## Hard rules

- **Ruby standard library only** in `lib/ofnreview/` and `bin/`. No gem, no
  Gemfile. Code that must run inside OFN (`lib/ofnreview/app/`) may use what
  OFN's own bundle provides (RSpec, Capybara, Cuprite, FactoryBot, Rails).
- **Never modify the OFN checkout** (`OFN_DIR`). Build in worktrees under
  `OFNREVIEW_HOME` (`Workspace`).
- **Databases**: create, migrate and drop only through `ThrowawayDb` (names
  start with `ofnreview_`). Never write to, migrate or drop
  `open_food_network_dev`, `open_food_network_test` or `open_food_network_prod`.
  The one exception is reading: `doctor` runs SELECT-only queries on the dev
  database to tell whether it is migrated and seeded.
- **Read-only GitHub**: `gh` for reading only. Never comment, label, push, or
  open/edit PRs or issues. The one exception is `publish`, which writes to a
  public gist of the logged-in user (one per PR) to host a pack's screenshots;
  it still never comments: it prints the `gh pr comment` command for a human.
- **Public repo**: no secrets, no Slack content, no personal data in code,
  fixtures or docs.
- English everywhere (code, comments, docs, commit messages).

## Conventions

- Ruby 4.0 (see `.ruby-version`), `# frozen_string_literal: true`, two-space indent.
- Keep commands thin: `lib/ofnreview/commands/<name>.rb` parses options and
  calls plain classes that can be unit-tested.
- A check is a subclass of `OfnReview::Check` in `lib/ofnreview/checks/`, with
  `describe id:, summary:, source:`. `source` cites where the rule comes from
  (GOAT file, incident, PR number). Report only on lines the branch added.
- Findings: `:error` (will be rejected), `:warn` (probably wrong), `:info`
  (facts the evidence pack needs).
- Before adding or changing a check, run `script/replay-merged 150`: merged
  upstream PRs were accepted by maintainers, so new warnings there are noise
  unless you can explain them.

## Tests

```
ruby -Ilib -Itest -e 'Dir["test/**/*_test.rb"].each { |f| require_relative f }'
```

Minitest (bundled with Ruby). Unit tests use small diff fixtures and must not
need the network, PostgreSQL or an OFN checkout. Integration tests that need
OFN are opt-in via `OFNREVIEW_INTEGRATION=1`.
