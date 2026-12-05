# frozen_string_literal: true

require_relative "../test_helper"

class ApiSurfaceTest < OfnReviewTest
  API_CONTROLLER = "app/controllers/api/v0/orders_controller.rb"

  def test_rswag_block_changed_without_regenerating_swagger_warns
    diff = diff_from(
      modified_file(API_CONTROLLER,
                    hunk(at: 10, added: ["    render json: orders, each_serializer: Api::V0::OrderSerializer"])) +
      modified_file("spec/requests/api/v0/orders_spec.rb", hunk(at: 30, added: ["      response 200, 'ok'"]))
    )

    findings = run_check(OfnReview::Checks::ApiSurface, diff)

    warns = findings.select { |f| f.severity == :warn }
    assert_equal 1, warns.size
    assert_includes warns.first.message, "no swagger/*.yaml regenerated"
    assert_includes findings.map(&:severity), :info
  end

  def test_plain_example_added_to_a_request_spec_does_not_warn
    diff = diff_from(
      modified_file(API_CONTROLLER, hunk(at: 10, added: ["    head :ok"])) +
      modified_file("spec/requests/api/v0/orders_spec.rb", hunk(at: 30, added: ['      it "returns orders" do']))
    )

    findings = run_check(OfnReview::Checks::ApiSurface, diff)

    assert_equal [:info], findings.map(&:severity)
  end

  def test_swagger_with_many_net_deletions_warns
    diff = diff_from(
      modified_file(API_CONTROLLER, hunk(at: 10, added: ["    head :ok"])) +
      modified_file("swagger/api.yaml", hunk(at: 100, removed: Array.new(20) { |i| "  - endpoint_#{i}" }))
    )

    findings = run_check(OfnReview::Checks::ApiSurface, diff)

    warns = findings.select { |f| f.severity == :warn }
    assert_equal 1, warns.size
    assert_includes warns.first.message, "net deletions (0+ / 20-)"
    assert_equal "swagger/api.yaml", warns.first.path
  end

  def test_swagger_with_a_few_net_deletions_does_not_warn
    diff = diff_from(
      modified_file(API_CONTROLLER, hunk(at: 10, added: ["    head :ok"])) +
      modified_file("swagger/api.yaml", hunk(at: 100, removed: Array.new(3) { |i| "  - endpoint_#{i}" }))
    )

    findings = run_check(OfnReview::Checks::ApiSurface, diff)

    assert_equal [:info], findings.map(&:severity)
  end

  def test_non_api_code_is_ignored
    diff = diff_from(modified_file("app/models/product.rb", hunk(at: 10, added: ["  scope :active, -> { all }"])))

    assert_empty run_check(OfnReview::Checks::ApiSurface, diff)
  end
end
