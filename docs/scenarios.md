# Scenarios

A scenario is a short Ruby file that describes one situation in OFN: the data
it needs, who is logged in, what a person does, and what should be true. The
same file is used to:

1. **produce evidence**: run headless, record screenshots, statuses, errors and
   SQL query counts per step;
2. **compare base and head**: run on `upstream/master` and on the PR, report
   what changed and what was already broken;
3. **render a test sheet** for a person (URL, account, toggle, steps, expected
   result).

## How it runs

`ofnreview scenario run FILE --ref REF` runs one scenario on one ref:

1. a git worktree of the OFN checkout at REF (`Workspace`);
2. a throwaway database for that run (`ThrowawayDb`), loaded from the
   worktree's `db/schema.rb` (cached per commit as a template database);
3. `bundle exec rspec /path/to/ofnreview/lib/ofnreview/app/scenario_spec.rb`
   run **with the worktree as working directory** (so OFN's bundle, `.rspec`
   and `spec/system_helper.rb` apply), `DATABASE_URL` pointing at the throwaway
   database, and `OFNREVIEW_SCENARIO` / `OFNREVIEW_OUT` in the environment.

Worktrees are kept after a run, as a cache: a worktree holds compiled test
assets (minutes to build) and is reused by the next run on the same commit.
`ofnreview cleanup --all` removes them and the template databases.

Toggles a tree does not define are recorded in `evidence.json`
(`unknown_toggles`), not fatal: on base that is expected for a toggle the PR
adds. `compare` warns when a toggle is unknown on head (likely a typo).

The scenario therefore runs as an OFN system spec: OFN's own Capybara and
Cuprite configuration, factories, `login_as` and feature-toggle handling.
Nothing is added to the OFN repo, and no gem is installed.

`ofnreview scenario compare FILE [--base REF] [--head REF]` runs both sides and
writes a comparison. The default base is the commit head left
`upstream/master` from, so the comparison shows the PR only.

A side whose steps hit an environment error (a browser timeout on a cold
start, a busy port, a service down) is run once more on a fresh database;
`compare.md` says so. An event that still has an environment error on either
side is reported as `environment`, with no verdict: neither fixed nor
regression.

## The DSL

```ruby
# frozen_string_literal: true

scenario "Hub 2 can add the variant linked by hub 1 to its order cycle" do
  issue 14201 # where the expectations come from (issue or bug report)
  toggle :linked_variants # Flipper feature, enabled for everyone
  toggle :product_grid_view, for: :manager # ... or only for a remembered actor

  setup do
    # Plain Ruby, run inside the example: FactoryBot `create`, OFN models.
    producer = create(:supplier_enterprise, name: "Fred's Farm")
    hub1 = create(:distributor_enterprise, name: "Hub 1")
    manager = create(:user, enterprises: [hub1])
    remember producer:, hub1:, manager: # named records for later steps
  end

  login_as :manager # a remembered user; omit for a guest

  step "Open the order cycles page" do
    visit admin_order_cycles_path
  end

  verify "the linked variant is offered" do
    expect(page).to have_content "Apple"
  end
end
```

Rules:

- `setup`, `step` and `verify` blocks run in the RSpec example, so Capybara
  (`visit`, `click_on`, `page`), route helpers, FactoryBot and RSpec matchers
  are available. `remembered(:name)` returns a remembered record.
- A **step** records, after its block: current path, HTTP status (when Cuprite
  knows it), a full-page screenshot, JS errors, Rails exceptions raised in the
  server, and the number of SQL queries executed during the block.
- A **verify** records pass/fail with the failure message and a screenshot.
  A failing verify does **not** stop the scenario: later steps still run, so
  base and head produce comparable evidence.
- A step that raises is recorded as `error` with the exception; the scenario
  continues with the next step.
- Expectations come from the issue, never from reading the fix.
- Several `scenario` blocks may live in one file; each runs as its own example.

## Evidence format

`OFNREVIEW_OUT/evidence.json`:

```json
{
  "ref": "upstream/master", "sha": "…", "file": "…",
  "scenarios": [
    {
      "title": "…", "issue": 14201, "toggles": [{"name": "linked_variants", "for": null}],
      "login": "manager",
      "events": [
        {"type": "step", "index": 1, "title": "Open the order cycles page", "status": "ok",
         "path": "/admin/order_cycles", "http_status": 200, "queries": 87,
         "screenshot": "s1-step-1.png", "js_errors": [], "server_errors": [], "error": null, "ms": 840},
        {"type": "verify", "index": 2, "title": "the linked variant is offered", "status": "fail",
         "message": "expected to find text \"Apple\"…", "screenshot": "s1-verify-2.png"}
      ]
    }
  ]
}
```

Statuses: `ok`, `error` (step raised), `pass`, `fail` (verify).

A step's query count covers the SQL its block caused, including the queries of
OFN's requests while the block runs. A request that is still in flight when the
block returns is not counted: a step that clicks "Add to cart" has to wait for
the cart to be saved if its count is to mean anything (the example scenario
does that by waiting for the shopfront's saved state).

When `setup`, a toggle or `login_as` raises, the scenario has no steps to
compare: the evidence holds one `setup` event with index 0 and the exception,
and no other event.

## Comparison

For each scenario, events are matched by index and title:

| base | head | meaning |
|---|---|---|
| fail | pass | **fixed** by the PR |
| pass | fail | **regression** |
| fail | fail | **pre-existing**: not caused by the PR |
| pass | pass | unchanged |

Steps also report query count base → head, new JS or server errors, and a
screenshot pair with a pixel-difference ratio (ImageMagick `compare`).
