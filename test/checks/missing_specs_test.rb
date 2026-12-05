# frozen_string_literal: true

require_relative "../test_helper"

class MissingSpecsTest < OfnReviewTest
  def test_application_code_without_a_spec_change_warns
    diff = diff_from(modified_file("app/models/spree/variant.rb",
                                   hunk(at: 7, added: ["  validates :sku, presence: true"])))

    findings = run_check(OfnReview::Checks::MissingSpecs, diff)

    assert_equal 1, findings.size
    assert_equal :warn, findings.first.severity
    assert_includes findings.first.message, "1 application file(s) changed"
    assert_equal "app/models/spree/variant.rb", findings.first.path
  end

  def test_application_code_with_a_spec_change_is_fine
    diff = diff_from(
      modified_file("app/models/spree/variant.rb", hunk(at: 7, added: ["  validates :sku, presence: true"])) +
      modified_file("spec/models/spree/variant_spec.rb", hunk(at: 20, added: ["  it { is_expected.to validate_presence_of(:sku) }"]))
    )

    assert_empty run_check(OfnReview::Checks::MissingSpecs, diff)
  end

  def test_spec_only_changes_are_fine
    diff = diff_from(modified_file("spec/models/spree/variant_spec.rb",
                                   hunk(at: 20, added: ["  it { is_expected.to be_valid }"])))

    assert_empty run_check(OfnReview::Checks::MissingSpecs, diff)
  end

  def test_deleting_application_code_needs_no_spec
    diff = diff_from(deleted_file("app/models/legacy_thing.rb", ["class LegacyThing", "end"]))

    assert_empty run_check(OfnReview::Checks::MissingSpecs, diff)
  end
end
