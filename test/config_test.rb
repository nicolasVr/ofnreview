# frozen_string_literal: true

require_relative "test_helper"

class ConfigTest < OfnReviewTest
  def test_defaults
    config = OfnReview::Config.new({})

    assert_equal File.expand_path("~/ofn/openfoodnetwork"), config.ofn_dir
    assert_equal File.expand_path("~/ofnreview/work"), config.home
    assert_equal "upstream/master", config.base_ref
    assert_equal({ host: "localhost", port: "5432", username: "ofn", password: "f00d" }, config.db)
  end

  def test_environment_overrides
    config = OfnReview::Config.new(
      "OFN_DIR" => "/srv/ofn", "OFNREVIEW_HOME" => "/srv/ofnreview", "OFN_BASE_REF" => "origin/main",
      "OFN_DB_HOST" => "db.example", "OFN_DB_PORT" => "6543",
      "OFN_DB_USERNAME" => "someone", "OFN_DB_PASSWORD" => "secret"
    )

    assert_equal "/srv/ofn", config.ofn_dir
    assert_equal "/srv/ofnreview", config.home
    assert_equal "origin/main", config.base_ref
    assert_equal({ host: "db.example", port: "6543", username: "someone", password: "secret" }, config.db)
  end

  def test_paths_are_expanded
    config = OfnReview::Config.new("OFN_DIR" => "~/checkout", "OFNREVIEW_HOME" => "~/work")

    assert_equal File.expand_path("~/checkout"), config.ofn_dir
    assert_equal File.expand_path("~/work"), config.home
  end

  def test_database_safety_constants
    assert_equal %w[open_food_network_dev open_food_network_test open_food_network_prod],
                 OfnReview::Config::PROTECTED_DATABASES
    assert_equal "ofnreview_", OfnReview::Config::DB_PREFIX
  end
end
