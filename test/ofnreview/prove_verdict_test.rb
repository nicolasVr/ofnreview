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

  def test_busy_port_is_environment_not_broken
    assert_equal :environment, Prove.verdict(head: ex("failed", *PORT), reverted: ex("passed"), new: true)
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

  def test_leftover_files_are_not_part_of_the_change
    assert_match OfnReview::Git::LEFTOVER, "config/environments/development.rb.orig"
    assert_match OfnReview::Git::LEFTOVER, "app/models/.#order.rb"
    refute_match OfnReview::Git::LEFTOVER, "app/models/origin.rb"
  end
end
