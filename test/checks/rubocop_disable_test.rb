# frozen_string_literal: true

require_relative "../test_helper"

class RubocopDisableTest < OfnReviewTest
  def test_a_new_disable_comment_warns_with_the_cop_name
    diff = diff_from(added_file("app/models/product.rb", ["# rubocop:disable Metrics/ClassLength"]))

    findings = run_check(OfnReview::Checks::RubocopDisable, diff)

    assert_equal 1, findings.size
    assert_equal :warn, findings.first.severity
    assert_includes findings.first.message, "Metrics/ClassLength"
    assert_equal 1, findings.first.line
  end

  def test_enable_comments_and_plain_comments_are_fine
    diff = diff_from(added_file("app/models/product.rb", [
                                  "# rubocop:enable Metrics/ClassLength",
                                  "# this class is long on purpose",
                                ]))

    assert_empty run_check(OfnReview::Checks::RubocopDisable, diff)
  end
end
