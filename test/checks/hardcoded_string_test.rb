# frozen_string_literal: true

require_relative "../test_helper"

class HardcodedStringTest < OfnReviewTest
  def test_haml_text_without_translation_warns
    diff = diff_from(added_file("app/views/home/index.html.haml", ["%h1 Welcome back home"]))

    findings = run_check(OfnReview::Checks::HardcodedString, diff)

    assert_equal 1, findings.size
    assert_equal :warn, findings.first.severity
    assert_includes findings.first.message, "Welcome back home"
    assert_equal 1, findings.first.line
  end

  def test_erb_text_without_translation_warns
    diff = diff_from(added_file("app/views/home/index.html.erb", ["<p>Please choose a shop below</p>"]))

    findings = run_check(OfnReview::Checks::HardcodedString, diff)

    assert_equal 1, findings.size
    assert_includes findings.first.message, "Please choose a shop below"
  end

  def test_translated_haml_text_is_fine
    diff = diff_from(added_file("app/views/home/index.html.haml", ['%h1= t(".title")']))

    assert_empty run_check(OfnReview::Checks::HardcodedString, diff)
  end

  def test_text_outside_a_view_is_ignored
    diff = diff_from(added_file("app/models/product.rb", ['  DESCRIPTION = "A long enough text here"']))

    assert_empty run_check(OfnReview::Checks::HardcodedString, diff)
  end
end
