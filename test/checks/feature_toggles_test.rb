# frozen_string_literal: true

require_relative "../test_helper"

class FeatureTogglesTest < OfnReviewTest
  def test_finds_a_toggle_checked_in_application_code
    diff = diff_from(modified_file("app/controllers/admin/products_controller.rb",
                                   hunk(at: 12,
                                        added: ["    if FeatureToggle.enabled?(:inventory, spree_current_user)"])))

    toggles = OfnReview::Checks::FeatureToggles.toggles_in(diff)

    assert_equal ["inventory"], toggles.keys
    assert_equal ["app/controllers/admin/products_controller.rb", 12], toggles["inventory"]
  end

  def test_finds_a_flipper_call
    diff = diff_from(modified_file("app/services/order_webhook.rb",
                                   hunk(at: 4, added: ['    Flipper.enable("dragon_mode")'])))

    assert_equal ["dragon_mode"], OfnReview::Checks::FeatureToggles.toggles_in(diff).keys
  end

  def test_ignores_toggles_in_specs
    diff = diff_from(modified_file("spec/system/admin/products_spec.rb",
                                   hunk(at: 5, added: ["      feature: :inventory"])))

    assert_empty OfnReview::Checks::FeatureToggles.toggles_in(diff)
  end

  def test_finds_a_new_key_in_the_toggle_file
    diff = diff_from(modified_file("lib/open_food_network/feature_toggle.rb",
                                   hunk(at: 40, added: [
                                          '      "dragon_mode" => <<~DESC,',
                                          "        Lets admins hatch dragons.",
                                          "      DESC",
                                        ])))

    toggles = OfnReview::Checks::FeatureToggles.toggles_in(diff)

    assert_equal ["dragon_mode"], toggles.keys
    assert_equal ["lib/open_food_network/feature_toggle.rb", 40], toggles["dragon_mode"]
  end

  def test_a_diff_without_toggles_yields_nothing
    diff = diff_from(modified_file("app/models/product.rb", hunk(at: 3, added: ["  scope :active, -> { all }"])))

    assert_empty OfnReview::Checks::FeatureToggles.toggles_in(diff)
  end

  def test_reports_each_toggle_as_a_note_with_enabling_instructions
    diff = diff_from(modified_file("app/controllers/admin/products_controller.rb",
                                   hunk(at: 12, added: ["    if FeatureToggle.enabled?(:inventory, user)"])))

    findings = run_check(OfnReview::Checks::FeatureToggles, diff)

    assert_equal 1, findings.size
    assert_equal :info, findings.first.severity
    assert_includes findings.first.message, "`inventory`"
    assert_includes findings.first.hint, "Spree::User;<id>"
  end
end
