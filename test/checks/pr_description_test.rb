# frozen_string_literal: true

require_relative "../test_helper"

class PrDescriptionTest < OfnReviewTest
  # A filled-in version of OFN's .github/PULL_REQUEST_TEMPLATE.md.
  FILLED_BODY = <<~BODY
    ## What? Why?

    - Closes #15055

    Variants were not editable because of a missing owner.

    ## What should we test?
    <!-- List which features should be tested and how. -->

    - Visit /admin/products, edit a variant, save it and check the price persists.

    ## Release notes

    - [x] Technical changes only

    ## Additional info

    - [x] This PR includes code written by AI
  BODY

  # The template with nothing filled in.
  TEMPLATE_BODY = <<~BODY
    ## What? Why?

    - Closes # <!-- Insert issue number here. -->

    ## What should we test?
    <!-- List which features should be tested and how. -->

    - Visit ... page.
    -

    ## Release notes

    - [ ] User facing changes
    - [ ] API changes (V0, V1, DFC or Webhook)
    - [ ] Technical changes only
    - [ ] Feature toggled

    ## Additional info

    - [ ] This PR includes code written by AI
  BODY

  def test_a_complete_body_raises_nothing
    diff = diff_from(modified_file("app/models/spree/variant.rb",
                                   hunk(at: 7, added: ["  belongs_to :owner, optional: true"])))

    assert_empty run_check(OfnReview::Checks::PrDescription, diff, pr_body: FILLED_BODY)
  end

  def test_the_empty_template_is_reported
    findings = run_check(OfnReview::Checks::PrDescription, diff_from(""), pr_body: TEMPLATE_BODY)

    warns = findings.select { |f| f.severity == :warn }
    assert_equal 3, warns.size
    assert_includes warns.map(&:message), "no `Closes #<issue>` line"
    assert_includes warns.map(&:message), "no changelog category ticked"
    assert(warns.any? { |f| f.message.include?("What should we test?") })
  end

  def test_a_toggle_in_the_diff_needs_the_feature_toggled_category
    diff = diff_from(modified_file("app/controllers/admin/products_controller.rb",
                                   hunk(at: 12, added: ["    if FeatureToggle.enabled?(:inventory, user)"])))

    findings = run_check(OfnReview::Checks::PrDescription, diff, pr_body: FILLED_BODY)

    warns = findings.select { |f| f.severity == :warn }
    assert_equal 1, warns.size
    assert_includes warns.first.message, "Feature toggled"
  end

  def test_no_body_means_no_findings
    assert_empty run_check(OfnReview::Checks::PrDescription, diff_from(""))
  end
end
