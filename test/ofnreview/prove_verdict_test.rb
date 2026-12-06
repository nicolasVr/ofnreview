# frozen_string_literal: true

require_relative "../test_helper"
require "ofnreview/prove"

# Cases taken from the first real run on PR #15097, where environment
# problems were reported as broken specs.
class ProveVerdictTest < OfnReviewTest
  Prove = OfnReview::Prove
  Example = Prove::Run::Example

  def ex(status, exception = nil, error = nil, retried: nil)
    Example.new(status: status, exception: exception, error: error, retried: retried,
                path: "spec/x_spec.rb", full_description: "X", line: 1)
  end

  PORT = ["Errno::EADDRINUSE", "Address already in use - bind(2) for nil port 3001"].freeze
  COLD = ["Ferrum::PendingConnectionsError", "Request to http://127.0.0.1:43659/account reached server"].freeze

  # PR #15097: the port is busy for both trees (specs are kept in the reverted tree).
  def test_busy_port_in_both_trees_is_environment_not_broken
    assert_equal :environment, Prove.verdict(head: ex("failed", *PORT), reverted: ex("failed", *PORT), new: false)
  end

  # Fails only with the fix, even with a machine-looking error: may be the change.
  def test_environment_error_only_with_the_fix_is_broken
    timeout = ["Ferrum::TimeoutError", "Timed out waiting for response"]
    assert_equal :broken, Prove.verdict(head: ex("failed", *timeout), reverted: ex("passed"), new: true)
  end

  def test_cold_start_timeout_on_both_sides_is_environment
    assert_equal :environment, Prove.verdict(head: ex("failed", *COLD), reverted: ex("failed", *COLD), new: false)
  end

  def test_real_failure_of_a_new_example_is_broken
    head = ex("failed", "RSpec::Expectations::ExpectationNotMetError", "expected 2, got 1")
    assert_equal :broken, Prove.verdict(head: head, reverted: ex("failed", head.exception), new: true)
  end

  def test_old_example_failing_the_same_way_without_the_pr_is_pre_existing
    head = ex("failed", "NoMethodError", "undefined method")
    assert_equal :pre_existing, Prove.verdict(head: head, reverted: ex("failed", "NoMethodError"), new: false)
  end

  def test_same_class_but_different_message_is_broken
    head = ex("failed", "NoMethodError", "undefined method 'total' for nil")
    reverted = ex("failed", "NoMethodError", "undefined method 'owner' for an instance of Spree::Variant")
    assert_equal :broken, Prove.verdict(head: head, reverted: reverted, new: false)
  end

  def test_messages_that_differ_only_by_numbers_are_the_same_failure
    head = ex("failed", "ActiveRecord::RecordNotFound", "Couldn't find Spree::Order with 'id'=1042")
    reverted = ex("failed", "ActiveRecord::RecordNotFound", "Couldn't find Spree::Order with 'id'=977")
    assert_equal :pre_existing, Prove.verdict(head: head, reverted: reverted, new: false)
  end

  def test_old_example_that_only_fails_with_the_pr_is_broken
    head = ex("failed", "NoMethodError", "undefined method")
    assert_equal :broken, Prove.verdict(head: head, reverted: ex("passed"), new: false)
  end

  def test_environment_failure_without_the_fix_proves_nothing
    assert_equal :unproven, Prove.verdict(head: ex("passed"), reverted: ex("failed", *COLD), new: true)
  end

  def test_real_failure_without_the_fix_bites
    assert_equal :bites, Prove.verdict(head: ex("passed"),
                                       reverted: ex("failed", "RSpec::Expectations::ExpectationNotMetError"), new: true)
  end

  def test_accepted_guard
    assert_equal :accepted, Prove.verdict(head: ex("passed"), reverted: ex("passed"), new: true, accepted: true)
    assert_equal :no_bite, Prove.verdict(head: ex("passed"), reverted: ex("passed"), new: true)
  end

  def test_missing_assets_message_is_environment
    head = ex("failed", "Shakapacker::Manifest::MissingEntryError", "Shakapacker manifest file not found")
    assert Prove.environmental?(head)
  end

  def test_rerun_replaces_failures_and_keeps_the_first_error
    first = Prove::Run.parse(JSON.generate(
      "examples" => [{ "id" => "./spec/x_spec.rb[1:1]", "full_description" => "X", "status" => "failed",
                       "file_path" => "./spec/x_spec.rb", "line_number" => 4,
                       "exception" => { "class" => COLD[0], "message" => COLD[1] } },
                     { "id" => "./spec/x_spec.rb[1:2]", "full_description" => "Y", "status" => "passed",
                       "file_path" => "./spec/x_spec.rb", "line_number" => 9 }],
      "summary" => {}
    ))
    rerun = Prove::Run.parse(JSON.generate(
      "examples" => [{ "id" => "./spec/x_spec.rb[1:1]", "full_description" => "X", "status" => "passed",
                       "file_path" => "./spec/x_spec.rb", "line_number" => 4 }],
      "summary" => {}
    ))
    first.apply_rerun(rerun)
    x = first.examples.find { |e| e.full_description == "X" }
    assert_equal "passed", x.status
    assert x.retried
    assert_match(/PendingConnectionsError/, x.first_error)
    assert_equal "./spec/x_spec.rb[1:1]", x.id
  end

  # Two loop iterations with the same description: each keeps its own rerun result.
  def test_rerun_matches_by_id_before_description
    first = Prove::Run.new(examples: [
      Example.new(id: "./spec/x_spec.rb[1:1]", full_description: "X works", status: "failed", path: "spec/x_spec.rb",
                  exception: "RuntimeError", error: "boom"),
      Example.new(id: "./spec/x_spec.rb[1:2]", full_description: "X works", status: "failed", path: "spec/x_spec.rb",
                  exception: "RuntimeError", error: "boom"),
    ])
    rerun = Prove::Run.new(examples: [
      Example.new(id: "./spec/x_spec.rb[1:1]", full_description: "X works", status: "failed", path: "spec/x_spec.rb",
                  exception: "RuntimeError", error: "boom"),
      Example.new(id: "./spec/x_spec.rb[1:2]", full_description: "X works", status: "passed", path: "spec/x_spec.rb"),
    ])
    first.apply_rerun(rerun)
    assert_equal %w[failed passed], first.examples.map(&:status)
  end

  def test_rerun_that_did_not_start_changes_nothing
    first = Prove::Run.new(examples: [ex("failed", *COLD)])
    first.apply_rerun(Prove::Run.failed(output: "bundler: command not found"))
    assert_equal "failed", first.examples.first.status
    refute first.examples.first.retried
  end

  def test_example_missing_from_the_rerun_keeps_its_first_result
    first = Prove::Run.new(examples: [ex("failed", *COLD)])
    first.apply_rerun(Prove::Run.new(examples: []))
    assert_equal "failed", first.examples.first.status
  end

  def test_dirty_files_ignore_leftovers
    dir = Dir.mktmpdir
    run = ->(*args) { system("git", "-c", "user.email=t@t", "-c", "user.name=t", *args, chdir: dir, out: File::NULL) }
    run.call("init", "-q")
    File.write(File.join(dir, "a.rb"), "1")
    run.call("add", "a.rb")
    run.call("commit", "-q", "-m", "a")
    File.write(File.join(dir, "a.rb.orig"), "x")
    assert_empty OfnReview::Git.new(dir).dirty_files
    File.write(File.join(dir, "a.rb"), "2")
    assert_equal ["a.rb"], OfnReview::Git.new(dir).dirty_files
  ensure
    FileUtils.rm_rf(dir)
  end

  def test_leftover_files_are_not_part_of_the_change
    assert_match OfnReview::Git::LEFTOVER, "config/environments/development.rb.orig"
    assert_match OfnReview::Git::LEFTOVER, "app/models/.#order.rb"
    refute_match OfnReview::Git::LEFTOVER, "app/models/origin.rb"
  end
end
