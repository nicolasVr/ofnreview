# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "json"
require "tmpdir"
require_relative "../lib/ofnreview"
require_relative "../lib/ofnreview/usage"
require_relative "../lib/ofnreview/commands/usage"

# Session files here are synthetic: small JSONL fixtures with the same shape
# as pi's logs (message lines with role and usage), so the tests need no real
# session and no network.
class UsageTest < Minitest::Test
  MAIN = "2026-01-01T00-00-00-000Z_test.jsonl"
  CHILD = "2026-01-01T00-00-00-001Z_child.jsonl"

  def setup
    @dir = Dir.mktmpdir("ofnreview-usage-test")
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def test_totals_cover_subagent_runs_and_skip_unusable_lines
    main = write_session(MAIN, [
      JSON.generate({ "type" => "session", "timestamp" => "2026-01-01T00:00:00.000Z" }),
      message_line(role: "user", at: "2026-01-01T00:00:01Z"),
      assistant_line(at: "2026-01-01T00:00:02Z", usage: usage_hash(input: 10, output: 20, cache_read: 30, cache_write: 40, cost: 0.5)),
      "{ this line was cut mid-write",
      assistant_line(at: "2026-01-01T00:00:03Z", usage: usage_hash(input: 1, output: 2, cache_read: 3, cache_write: 4, cost: 0.25)),
    ])
    write_session(File.join(MAIN.delete_suffix(".jsonl"), "child", "run-0", "session.jsonl"), [
      assistant_line(at: "2026-01-01T00:00:04Z", model: "model-b", provider: "provider-b",
                     usage: usage_hash(input: 100, output: 200, cache_read: 300, cache_write: 400, cost: 2.0)),
    ])

    session = OfnReview::Usage::Session.new(main)
    totals = session.totals

    assert_equal 1, session.subagent_paths.size
    assert_equal 3, totals.messages
    assert_equal 111, totals.input
    assert_equal 222, totals.output
    assert_equal 333, totals.cache_read
    assert_equal 444, totals.cache_write
    assert_equal 1110, totals.total_tokens
    assert_in_delta 2.75, totals.cost, 1e-9
    assert_equal Time.utc(2026, 1, 1, 0, 0, 2), totals.first_at
    assert_equal Time.utc(2026, 1, 1, 0, 0, 4), totals.last_at
    assert_equal 2, totals.by_model["provider-a/model-a"].messages
    assert_equal 1, totals.by_model["provider-b/model-b"].messages
  end

  def test_totals_keep_only_the_requested_window
    main = write_session(MAIN, [
      assistant_line(at: "2026-01-01T00:00:01Z", usage: usage_hash(input: 1)),
      assistant_line(at: "2026-01-01T00:00:02Z", usage: usage_hash(input: 2)),
      assistant_line(at: "2026-01-01T00:00:03Z", usage: usage_hash(input: 4)),
    ])

    totals = OfnReview::Usage::Session.new(main)
                                .totals(since: Time.utc(2026, 1, 1, 0, 0, 2), until_time: Time.utc(2026, 1, 1, 0, 0, 3))

    assert_equal 2, totals.messages
    assert_equal 6, totals.input
  end

  def test_missing_session_file_is_an_error
    error = assert_raises(OfnReview::Error) { OfnReview::Usage::Session.new(File.join(@dir, "nope.jsonl")) }
    assert_includes error.message, "session file not found"
  end

  def test_ledger_replaces_the_record_of_the_same_session_and_pr
    ledger = OfnReview::Usage::Ledger.new(File.join(@dir, "usage.jsonl"))
    ledger.replace!(record(pr: 150, session: "/session-a.jsonl", input: 10))
    ledger.replace!(record(pr: 151, session: "/session-a.jsonl", input: 20))
    ledger.replace!(record(pr: 150, session: "/session-a.jsonl", input: 40))

    assert_equal 2, ledger.records.size
    assert_equal 40, ledger.records.find { |r| r["pr"] == 150 }["totals"]["input"]
  end

  def test_report_sums_records_per_pr_and_in_the_grand_total
    ledger = OfnReview::Usage::Ledger.new(File.join(@dir, "usage.jsonl"))
    ledger.replace!(record(pr: 150, session: "/session-a.jsonl", input: 10, cost: 0.5))
    ledger.replace!(record(pr: 150, session: "/session-b.jsonl", input: 20, cost: 0.25))
    ledger.replace!(record(pr: 151, session: "/session-c.jsonl", input: 100, cost: 2.0))

    summary = ledger.summary

    assert_equal [150, 151], summary[:prs].map { |row| row[:pr] }
    assert_equal 2, summary[:prs].first[:sessions]
    assert_equal 30, summary[:prs].first[:totals][:total_tokens]
    assert_equal 3, summary[:records]
    assert_equal 3, summary[:total][:sessions]
    assert_equal 130, summary[:total][:total_tokens]
    assert_in_delta 2.75, summary[:total][:cost], 1e-9
    assert_equal 1, ledger.summary(pr: 151)[:prs].size
  end

  def test_markdown_report_shows_per_pr_rows_and_the_grand_total
    ledger = OfnReview::Usage::Ledger.new(File.join(@dir, "usage.jsonl"))
    ledger.replace!(record(pr: 150, session: "/session-a.jsonl", input: 10, cost: 0.5))
    ledger.replace!(record(pr: 151, session: "/session-c.jsonl", input: 100, cost: 2.0))

    markdown = OfnReview::Commands::UsageCommand.markdown(ledger.summary)

    assert_includes markdown, "| #150 | 1 | 1 | 10 | 0 | 0 | 0 | 10 | $0.500000 |"
    assert_includes markdown, "| **All PRs** | 2 | 2 | 110 | 0 | 0 | 0 | 110 | $2.500000 |"
    assert_includes markdown, "2 record(s) from"
  end

  def test_markdown_report_says_when_nothing_is_recorded
    ledger = OfnReview::Usage::Ledger.new(File.join(@dir, "usage.jsonl"))

    assert_equal "No usage recorded in #{ledger.path}.",
                 OfnReview::Commands::UsageCommand.markdown(ledger.summary)
  end

  private

  def write_session(relative_path, lines)
    path = File.join(@dir, relative_path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, lines.join("\n") + "\n")
    path
  end

  def message_line(role:, at:, usage: nil)
    message = { "role" => role, "content" => "fixture" }
    message["usage"] = usage if usage
    JSON.generate({ "type" => "message", "timestamp" => at, "message" => message })
  end

  def assistant_line(at:, usage:, model: "model-a", provider: "provider-a")
    message = { "role" => "assistant", "content" => "fixture", "model" => model, "provider" => provider,
                "usage" => usage }
    JSON.generate({ "type" => "message", "timestamp" => at, "message" => message })
  end

  def usage_hash(input: 0, output: 0, cache_read: 0, cache_write: 0, cost: 0.0)
    { "input" => input, "output" => output, "cacheRead" => cache_read, "cacheWrite" => cache_write,
      "totalTokens" => input + output + cache_read + cache_write,
      "cost" => { "input" => 0, "output" => 0, "cacheRead" => 0, "cacheWrite" => 0, "total" => cost } }
  end

  def record(pr:, session:, input:, cost: 0.0)
    totals = OfnReview::Usage::Totals.new
    totals.add(usage: usage_hash(input: input, cost: cost), model: "provider-a/model-a",
               at: Time.utc(2026, 1, 1, 0, 0, 1))
    { "session" => session, "pr" => pr, "totals" => totals.to_h, "recorded_at" => "2026-01-01T00:00:05Z" }
  end
end
