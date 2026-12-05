# frozen_string_literal: true

require_relative "../test_helper"

class DebugStatementTest < OfnReviewTest
  def test_binding_pry_in_application_code_is_an_error
    diff = diff_from(added_file("app/models/product.rb", ["    binding.pry"]))

    findings = run_check(OfnReview::Checks::DebugStatement, diff)

    assert_equal 1, findings.size
    assert_equal :error, findings.first.severity
    assert_includes findings.first.message, "binding.pry"
  end

  def test_console_log_in_javascript_is_an_error
    diff = diff_from(added_file("app/webpacker/scripts/products.js", ["console.log('here')"]))

    findings = run_check(OfnReview::Checks::DebugStatement, diff)

    assert_equal 1, findings.size
    assert_equal :error, findings.first.severity
  end

  def test_puts_outside_application_code_is_ignored
    diff = diff_from(added_file("lib/tasks/products.rb", ["  puts 'seeding'"]))

    assert_empty run_check(OfnReview::Checks::DebugStatement, diff)
  end

  def test_a_commented_out_debugger_is_ignored
    diff = diff_from(added_file("app/models/product.rb", ["# binding.pry"]))

    assert_empty run_check(OfnReview::Checks::DebugStatement, diff)
  end

  def test_ordinary_code_is_fine
    diff = diff_from(added_file("app/models/product.rb", ["  scope :active, -> { all }"]))

    assert_empty run_check(OfnReview::Checks::DebugStatement, diff)
  end
end

class SpreeDecoratorTest < OfnReviewTest
  def test_a_new_decorator_file_is_an_error
    diff = diff_from(added_file("app/models/spree/variant_decorator.rb", ["module Spree", "end"]))

    findings = run_check(OfnReview::Checks::SpreeDecorator, diff)

    assert_equal 1, findings.size
    assert_equal :error, findings.first.severity
    assert_includes findings.first.message, "new decorator file"
  end

  def test_monkey_patching_a_spree_class_is_an_error
    diff = diff_from(added_file("lib/spree_extensions.rb", ["Spree::Variant.class_eval do", "end"]))

    findings = run_check(OfnReview::Checks::SpreeDecorator, diff)

    assert_equal 1, findings.size
    assert_equal :error, findings.first.severity
    assert_includes findings.first.message, "monkey-patching a Spree class"
  end

  def test_using_a_spree_class_is_fine
    diff = diff_from(added_file("app/models/product_importer.rb", ["  variant = Spree::Variant.find(1)"]))

    assert_empty run_check(OfnReview::Checks::SpreeDecorator, diff)
  end
end

class RescueExceptionTest < OfnReviewTest
  def test_rescuing_exception_warns
    diff = diff_from(added_file("app/models/product.rb", ["  rescue Exception => e"]))

    findings = run_check(OfnReview::Checks::RescueException, diff)

    assert_equal 1, findings.size
    assert_equal :warn, findings.first.severity
  end

  def test_rescuing_a_specific_error_is_fine
    diff = diff_from(added_file("app/models/product.rb", ["  rescue StandardError => e"]))

    assert_empty run_check(OfnReview::Checks::RescueException, diff)
  end
end

class SqlInterpolationTest < OfnReviewTest
  def test_interpolated_sql_in_application_code_warns
    diff = diff_from(added_file("app/models/product.rb",
                                ['  scope :by_id, ->(id) { Spree::Product.where("id = #{id}") }']))

    findings = run_check(OfnReview::Checks::SqlInterpolation, diff)

    assert_equal 1, findings.size
    assert_equal :warn, findings.first.severity
    assert_includes findings.first.message, "bind parameters"
  end

  def test_bind_parameters_are_fine
    diff = diff_from(added_file("app/models/product.rb", ['  scope :by_id, ->(id) { Spree::Product.where("id = ?", id) }']))

    assert_empty run_check(OfnReview::Checks::SqlInterpolation, diff)
  end

  def test_interpolation_in_a_spec_is_ignored
    diff = diff_from(added_file("spec/models/product_spec.rb", ['  let(:scope) { Spree::Product.where("id = #{1}") }']))

    assert_empty run_check(OfnReview::Checks::SqlInterpolation, diff)
  end
end
