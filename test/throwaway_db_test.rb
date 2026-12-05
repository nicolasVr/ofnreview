# frozen_string_literal: true

require "ofnreview/throwaway_db"
require_relative "test_helper"

# No database is created here: only the naming rules that keep ofnreview away
# from the developer's databases.
class ThrowawayDbTest < OfnReviewTest
  def config(env = {})
    OfnReview::Config.new(env)
  end

  def test_protected_databases_are_unsafe
    OfnReview::Config::PROTECTED_DATABASES.each do |name|
      assert OfnReview::ThrowawayDb.unsafe?(name), "#{name} must be unsafe"
    end
  end

  def test_names_without_the_prefix_are_unsafe
    assert OfnReview::ThrowawayDb.unsafe?("open_food_network_dev_backup")
    assert OfnReview::ThrowawayDb.unsafe?("ofnreview")
    assert OfnReview::ThrowawayDb.unsafe?("postgres")
  end

  def test_generated_names_are_safe_and_prefixed
    db = OfnReview::ThrowawayDb.new(config, label: "S1 Test!!")

    assert_match(/\Aofnreview_s1_test_+\h{6}\z/, db.name)
    refute OfnReview::ThrowawayDb.unsafe?(db.name)
  end

  def test_an_explicit_safe_name_is_kept
    db = OfnReview::ThrowawayDb.new(config, label: "prove", name: "ofnreview_prove_abc123")

    assert_equal "ofnreview_prove_abc123", db.name
  end

  def test_new_with_a_protected_name_raises
    error = assert_raises(OfnReview::Error) do
      OfnReview::ThrowawayDb.new(config, label: "x", name: "open_food_network_dev")
    end

    assert_includes error.message, "refusing unsafe database name"
  end

  def test_new_with_an_unprefixed_name_raises
    assert_raises(OfnReview::Error) do
      OfnReview::ThrowawayDb.new(config, label: "x", name: "open_food_network_scratch")
    end
  end

  def test_url_and_env_use_the_configured_credentials
    db = OfnReview::ThrowawayDb.new(
      config("OFN_DB_HOST" => "db.example", "OFN_DB_PORT" => "6543",
             "OFN_DB_USERNAME" => "someone", "OFN_DB_PASSWORD" => "secret"),
      label: "prove", name: "ofnreview_prove_abc123"
    )

    assert_equal "postgres://someone:secret@db.example:6543/ofnreview_prove_abc123", db.url
    assert_equal({ "DATABASE_URL" => db.url }, db.env)
  end
end
