# frozen_string_literal: true

require "ofnreview/github"
require "ofnreview/commands/metrics"
require_relative "test_helper"

# The arithmetic behind `ofnreview metrics`; no GitHub call is made.
class MetricsCommandTest < OfnReviewTest
  def metrics
    OfnReview::Commands::MetricsCommand.new(OfnReview::Config.new("OFNREVIEW_HOME" => tmpdir), { limit: 10 })
  end

  def rows
    [
      { days_open_to_merge: 2.0, days_to_first_review: 1.0, reviews: 2, changes_requested: 1,
        staging_cycles: 2, force_pushes: 0, ai: true },
      { days_open_to_merge: 4.0, days_to_first_review: nil, reviews: 1, changes_requested: 0,
        staging_cycles: 0, force_pushes: 1, ai: false },
      { days_open_to_merge: 6.0, days_to_first_review: 3.0, reviews: 3, changes_requested: 0,
        staging_cycles: 1, force_pushes: 0, ai: false },
    ]
  end

  def test_median_of_an_odd_number_of_values
    assert_equal 2.0, metrics.send(:median, [3, 1, 2])
  end

  def test_median_of_an_even_number_of_values
    assert_equal 2.5, metrics.send(:median, [4, 1, 3, 2])
  end

  def test_median_of_no_values_is_nil
    assert_nil metrics.send(:median, [])
  end

  def test_percentile_interpolates_between_values
    assert_equal 2.0, metrics.send(:percentile, [1, 2, 3], 50)
    assert_equal 3.25, metrics.send(:percentile, [1, 2, 3, 4], 75)
    assert_equal 5.0, metrics.send(:percentile, [5], 75)
    assert_nil metrics.send(:percentile, [], 75)
  end

  def test_summarize_computes_medians_means_and_shares
    summary = metrics.send(:summarize, rows)

    assert_equal 3, summary[:prs]
    assert_equal 4.0, summary[:median_days_open_to_merge]
    assert_equal 5.0, summary[:p75_days_open_to_merge]
    assert_equal 2.0, summary[:median_days_to_first_review]
    assert_equal 2.0, summary[:mean_reviews]
    assert_equal 0.33, summary[:share_with_changes_requested]
    assert_equal 0.67, summary[:share_staged]
    assert_equal 0.5, summary[:share_of_staged_with_2plus_cycles]
    assert_equal 0.33, summary[:share_force_pushed]
    assert_equal({ prs: 1, median_days_open_to_merge: 2.0 }, summary[:ai])
    assert_equal({ prs: 2, median_days_open_to_merge: 5.0 }, summary[:non_ai])
  end

  def test_summarize_of_no_rows_is_empty
    assert_empty metrics.send(:summarize, [])
  end

  def test_markdown_without_rows_says_so
    assert_equal "No merged PRs matched.", OfnReview::Commands::MetricsCommand.markdown({ summary: {} })
  end
end
