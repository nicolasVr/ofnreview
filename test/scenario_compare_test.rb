# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"

require_relative "../lib/ofnreview"
require_relative "../lib/ofnreview/scenario_compare"

# The comparison reads two evidence files and says what changed. Synthetic
# evidence keeps the table of docs/scenarios.md visible and testable without
# running OFN.
class ScenarioCompareTest < Minitest::Test
  def evidence(ref, events, title: "A shopfront")
    {
      "ref" => ref,
      "sha" => "#{ref}-sha",
      "file" => "shopfront.rb",
      "scenarios" => [{ "title" => title, "issue" => 14201, "events" => events }],
    }
  end

  def step(index, status, queries: 10, errors: {}, screenshot: nil)
    {
      "type" => "step",
      "index" => index,
      "title" => "Step #{index}",
      "status" => status,
      "path" => "/shop",
      "http_status" => 200,
      "queries" => queries,
      "js_errors" => errors.fetch(:js, []),
      "server_errors" => errors.fetch(:server, []),
      "message" => nil,
      "error" => errors[:step],
      "screenshot" => screenshot,
      "ms" => 100,
    }
  end

  def verify(index, status, message: nil)
    {
      "type" => "verify",
      "index" => index,
      "title" => "Verify #{index}",
      "status" => status,
      "message" => message,
      "error" => nil,
      "screenshot" => nil,
      "ms" => 10,
    }
  end

  def compare(base, head, base_dir: Dir.tmpdir, head_dir: Dir.tmpdir)
    OfnReview::ScenarioCompare.new(base, head, base_dir: base_dir, head_dir: head_dir)
  end

  def results(report)
    report["scenarios"].first["events"].to_h { |event| [event["index"], event["result"]] }
  end

  def test_the_table_of_the_contract
    base = evidence("base", [verify(1, "fail"), verify(2, "pass"), verify(3, "fail"), verify(4, "pass")])
    head = evidence("head", [verify(1, "pass"), verify(2, "fail"), verify(3, "fail"), verify(4, "pass")])

    report = compare(base, head).call

    assert_equal({ 1 => "fixed", 2 => "regression", 3 => "pre_existing", 4 => "unchanged" }, results(report))
    assert_equal 1, report["summary"]["regression"]
    assert_equal 1, report["summary"]["fixed"]
    assert_equal 1, report["summary"]["pre_existing"]
    assert_equal 1, report["summary"]["unchanged"]
  end

  def test_a_step_that_started_raising_is_a_regression
    base = evidence("base", [step(1, "ok")])
    head = evidence("head", [step(1, "error", errors: {
                               step: { "class" => "Capybara::ElementNotFound", "message" => "no button", "backtrace" => nil }
                             })])

    report = compare(base, head).call

    assert_equal({ 1 => "regression" }, results(report))
    assert_equal 1, report["summary"]["regression"]
  end

  def test_reports_new_errors_only
    base = evidence("base", [step(1, "ok", errors: { js: ["old js error"] })])
    head = evidence("head", [step(1, "ok", errors: {
                               js: ["old js error", "new js error"],
                               server: [{ "class" => "NoMethodError", "message" => "undefined method", "backtrace" => nil }]
                             })])

    errors = compare(base, head).call["scenarios"].first["new_errors"]

    assert_equal %w[javascript server], errors.map { |e| e["kind"] }
    assert_equal ["new js error"], errors.select { |e| e["kind"] == "javascript" }.map { |e| e["message"] }
  end

  def test_reports_query_counts_base_to_head
    base = evidence("base", [step(1, "ok", queries: 80), step(2, "ok", queries: 0)])
    head = evidence("head", [step(1, "ok", queries: 120), step(2, "ok", queries: 0)])

    queries = compare(base, head).call["scenarios"].first["queries"]

    assert_equal({ "index" => 1, "title" => "Step 1", "base" => 80, "head" => 120,
                   "change" => 40, "percent" => 50.0 }, queries.first)
    assert_equal 0, queries.last["change"]
    assert_nil queries.last["percent"] # no percentage from zero
  end

  def test_an_event_whose_title_changed_is_not_silently_compared
    base = evidence("base", [verify(1, "fail")])
    head = evidence("head", [verify(1, "pass").merge("title" => "Something else")])

    report = compare(base, head).call

    assert_equal({ 1 => "unmatched" }, results(report))
    assert_equal 1, report["summary"]["unmatched"]
    assert_equal 0, report["summary"]["fixed"]
  end

  def test_an_event_only_head_has_is_reported
    report = compare(evidence("base", [verify(1, "pass")]),
                     evidence("head", [verify(1, "pass"), verify(2, "fail")])).call

    assert_equal({ 1 => "unchanged", 2 => "unmatched" }, results(report))
  end

  def test_a_scenario_only_one_side_has_is_reported
    report = compare(evidence("base", [verify(1, "pass")]),
                     evidence("head", [verify(1, "pass")], title: "Another shopfront")).call

    assert_equal %w[base head], report["scenarios"].map { |s| s["only_in"] }
    assert_equal 2, report["summary"]["scenarios_only_one_side"]
  end

  def test_markdown_shows_the_table_queries_and_the_report
    base = evidence("base", [step(1, "ok", queries: 80), verify(2, "fail", message: "expected Apple")])
    head = evidence("head", [step(1, "ok", queries: 120), verify(2, "pass")])

    markdown = compare(base, head).markdown

    assert_includes markdown, "1 fixed, 0 regression(s), 0 pre-existing, 1 unchanged"
    assert_includes markdown, "| 2 | verify Verify 2 | fail | pass | fixed |"
    assert_includes markdown, "| 1 Step 1 | 80 | 120 | +40 (+50.0%) |"
    assert_includes markdown, "Base: `base` (base-sha)"
  end

  def test_screenshots_without_a_pair_are_marked_missing
    report = compare(evidence("base", [step(1, "ok", screenshot: "s1-step-1.png")]),
                     evidence("head", [step(1, "ok")])).call

    assert_equal({ "result" => "missing" }, report["scenarios"].first["screenshots"].first["diff"])
  end

  def test_screenshots_of_different_sizes_are_reported_as_a_size_change
    skip "needs ImageMagick" unless OfnReview::ImageCompare.available?

    Dir.mktmpdir do |base_dir|
      Dir.mktmpdir do |head_dir|
        OfnReview::Shell.run!("convert", "-size", "4x4", "xc:white", File.join(base_dir, "a.png"))
        OfnReview::Shell.run!("convert", "-size", "4x5", "xc:white", File.join(head_dir, "b.png"))
        diff = screenshot_diff(base_dir, head_dir)

        assert_equal "size_changed", diff["result"]
        assert_equal "4x4", diff["base_size"]
        assert_equal "4x5", diff["head_size"]
      end
    end
  end

  def test_screenshots_of_the_same_size_report_the_differing_pixel_ratio
    skip "needs ImageMagick" unless OfnReview::ImageCompare.available?

    Dir.mktmpdir do |base_dir|
      Dir.mktmpdir do |head_dir|
        OfnReview::Shell.run!("convert", "-size", "4x4", "xc:white", File.join(base_dir, "a.png"))
        OfnReview::Shell.run!("convert", "-size", "4x4", "xc:white", File.join(head_dir, "b.png"))
        assert_equal "identical", screenshot_diff(base_dir, head_dir)["result"]

        OfnReview::Shell.run!("convert", "-size", "4x4", "xc:black", File.join(head_dir, "b.png"))
        diff = screenshot_diff(base_dir, head_dir)
        assert_equal "different", diff["result"]
        assert_equal 16, diff["pixels"]
        assert_equal 1.0, diff["ratio"]
      end
    end
  end

  def screenshot_diff(base_dir, head_dir)
    base = evidence("base", [step(1, "ok", screenshot: "a.png")])
    head = evidence("head", [step(1, "ok", screenshot: "b.png")])
    compare(base, head, base_dir:, head_dir:).call["scenarios"].first["screenshots"].first["diff"]
  end

  # PR #15095: the first page load of a freshly compiled worktree timed out.
  COLD = { "class" => "Ferrum::PendingConnectionsError", "message" => "pending connections" }.freeze

  def test_environment_error_is_not_a_regression
    base = evidence("base", [step(1, "ok")])
    head = evidence("head", [step(1, "error", errors: { step: COLD })])
    report = OfnReview::ScenarioCompare.new(base, head, base_dir: Dir.tmpdir, head_dir: Dir.tmpdir)
    assert_equal "environment", report.call["scenarios"][0]["events"][0]["result"]
    assert_equal 0, report.regressions
    assert_match(/1 could not run on this machine/, report.markdown)
  end

  def test_real_error_is_still_a_regression
    base = evidence("base", [step(1, "ok")])
    head = evidence("head", [step(1, "error", errors: { step: { "class" => "NoMethodError", "message" => "x" } })])
    report = OfnReview::ScenarioCompare.new(base, head, base_dir: Dir.tmpdir, head_dir: Dir.tmpdir)
    assert_equal 1, report.regressions
  end

  def test_environment_errors_are_listed_for_a_rerun
    ev = evidence("head", [step(1, "error", errors: { step: COLD }), step(2, "ok")])
    assert_equal ["step 1: Ferrum::PendingConnectionsError"], OfnReview::ScenarioCompare.environment_errors(ev)
    assert_empty OfnReview::ScenarioCompare.environment_errors(nil)
  end

  def test_a_rerun_side_is_announced
    base = evidence("base", [step(1, "ok")])
    head = evidence("head", [step(1, "ok")]).merge("rerun" => { "reason" => ["step 1: Ferrum::PendingConnectionsError"] })
    md = OfnReview::ScenarioCompare.new(base, head, base_dir: Dir.tmpdir, head_dir: Dir.tmpdir).markdown
    assert_match(/Head was run twice: the first run hit step 1: Ferrum::PendingConnectionsError/, md)
  end
end
