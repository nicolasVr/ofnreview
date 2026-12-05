# frozen_string_literal: true

require_relative "../test_helper"

class SpecPitfallsTest < OfnReviewTest
  def test_a_top_level_constant_in_a_spec_is_an_error
    diff = diff_from(added_file("spec/models/product_spec.rb", ["PRODUCT_ATTRIBUTES = { name: 'x' }"]))

    findings = run_check(OfnReview::Checks::SpecPitfalls, diff)

    assert_equal 1, findings.size
    assert_equal :error, findings.first.severity
    assert_includes findings.first.message, "top-level constant"
  end

  def test_group_level_pending_warns
    diff = diff_from(added_file("spec/models/product_spec.rb", ['  pending "flaky until the fix lands" do']))

    findings = run_check(OfnReview::Checks::SpecPitfalls, diff)

    assert_equal 1, findings.size
    assert_equal :warn, findings.first.severity
    assert_includes findings.first.message, "skips the whole block"
  end

  def test_a_focused_spec_is_an_error
    diff = diff_from(added_file("spec/models/product_spec.rb", ['  fit "works" do']))

    findings = run_check(OfnReview::Checks::SpecPitfalls, diff)

    assert_equal 1, findings.size
    assert_equal :error, findings.first.severity
    assert_includes findings.first.message, "focused spec"
  end

  def test_ordinary_spec_lines_are_fine
    diff = diff_from(added_file("spec/models/product_spec.rb", [
                                  "  let(:product) { create(:product) }",
                                  '  it "is valid" do',
                                  "    expect(product).to be_valid",
                                  "  end",
                                ]))

    assert_empty run_check(OfnReview::Checks::SpecPitfalls, diff)
  end

  def test_application_files_are_ignored
    diff = diff_from(added_file("app/models/product.rb", ["PRODUCT_ATTRIBUTES = { name: 'x' }"]))

    assert_empty run_check(OfnReview::Checks::SpecPitfalls, diff)
  end
end
