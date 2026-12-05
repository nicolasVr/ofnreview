# frozen_string_literal: true

require "json"
require_relative "test_helper"

class ReportTest < OfnReviewTest
  TITLE = "ofnreview check (HEAD vs upstream/master)"

  def make_finding(check:, severity:, message:, path: nil, line: nil, hint: nil, source: nil)
    OfnReview::Finding.new(check: check, severity: severity, message: message, path: path, line: line,
                           hint: hint, source: source)
  end

  def findings
    [
      make_finding(check: "feature-toggle", severity: :info, message: "behind feature toggle `inventory`"),
      make_finding(check: "api-surface", severity: :error, message: "boom", path: "app/x.rb", line: 3,
                   hint: "fix it", source: "AP-001"),
      make_finding(check: "missing-specs", severity: :warn, message: "careful", path: "app/a.rb", line: 9),
      make_finding(check: "api-surface", severity: :error, message: "boom first", path: "app/a.rb", line: 12),
    ]
  end

  def report = OfnReview::Report.new(findings, title: TITLE)

  def test_orders_by_severity_then_location
    messages = JSON.parse(report.json)["findings"].map { |f| f["message"] }

    assert_equal ["boom first", "boom", "careful", "behind feature toggle `inventory`"], messages
  end

  def test_counts_and_summary
    assert_equal({ error: 2, warn: 1, info: 1 }, report.counts)
    assert_equal "2 error(s), 1 warning(s), 1 note(s)", report.summary
  end

  def test_empty_report
    empty = OfnReview::Report.new([], title: TITLE)

    assert_equal "nothing to report", empty.summary
    assert_equal "#{TITLE}: nothing to report", empty.text
    assert_equal({ error: 0, warn: 0, info: 0 }, empty.counts)
    assert_includes empty.markdown, "nothing to report"
  end

  def test_text
    text = report.text

    assert_equal "#{TITLE}: 2 error(s), 1 warning(s), 1 note(s)", text.lines.first.chomp
    assert_includes text, "  ✗ [api-surface] app/a.rb:12: boom first"
    assert_includes text, "  ! [missing-specs] app/a.rb:9: careful"
    assert_includes text, "  i [feature-toggle] behind feature toggle `inventory`"
    assert_includes text, "      → fix it"
    assert_includes text, "      source: AP-001"
  end

  def test_markdown
    markdown = report.markdown

    assert_includes markdown, "### #{TITLE}"
    assert_includes markdown, "2 error(s), 1 warning(s), 1 note(s)"
    assert_includes markdown, "- [api-surface] `app/a.rb:12`: boom first"
    assert_includes markdown, "  - fix it"
    assert_includes markdown, "- [feature-toggle]: behind feature toggle `inventory`"
    assert_operator markdown.index("**Error**"), :<, markdown.index("**Warn**")
    assert_operator markdown.index("**Warn**"), :<, markdown.index("**Info**")
  end

  def test_json_round_trips
    data = JSON.parse(report.json)

    assert_equal TITLE, data["title"]
    assert_equal({ "error" => 2, "warn" => 1, "info" => 1 }, data["counts"])
    assert_equal 4, data["findings"].size

    first = data["findings"].first
    assert_equal "api-surface", first["check"]
    assert_equal "error", first["severity"]
    assert_equal "boom first", first["message"]
    assert_equal "app/a.rb", first["path"]
    assert_equal 12, first["line"]

    assert_equal %w[check hint line message path severity source], data["findings"][1].keys.sort
    assert_equal %w[check message severity], data["findings"].last.keys.sort
  end

  def test_finding_location
    assert_equal "app/x.rb:3", findings[1].location
    assert_nil findings[0].location
  end
end
