# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "set"
require "ofnreview"
require "ofnreview/prove"

# Unit tests for ofnreview prove. No network, no PostgreSQL, no OFN checkout:
# the diff and the RSpec reports are fixtures.
class ProveTest < Minitest::Test
  Prove = OfnReview::Prove

  # A branch that adds and modifies app code, adds and deletes spec files,
  # renames an app file, and changes a support file (kept, never reverted).
  DIFF = <<~DIFF
    diff --git a/spec/models/order_spec.rb b/spec/models/order_spec.rb
    index 1111111..2222222 100644
    --- a/spec/models/order_spec.rb
    +++ b/spec/models/order_spec.rb
    @@ -3,0 +4 @@
    +    it "uses the new column" do
    diff --git a/spec/services/new_service_spec.rb b/spec/services/new_service_spec.rb
    new file mode 100644
    index 0000000..3333333
    --- /dev/null
    +++ b/spec/services/new_service_spec.rb
    @@ -0,0 +1 @@
    +RSpec.describe NewService do
    diff --git a/spec/models/gone_spec.rb b/spec/models/gone_spec.rb
    deleted file mode 100644
    index 4444444..0000000
    --- a/spec/models/gone_spec.rb
    +++ /dev/null
    @@ -1 +0,0 @@
    -RSpec.describe Gone do
    diff --git a/spec/support/login_spec.rb b/spec/support/login_spec.rb
    new file mode 100644
    index 5555555..6666666
    --- /dev/null
    +++ b/spec/support/login_spec.rb
    @@ -0,0 +1 @@
    +login_page.login_as user
    diff --git a/app/services/new_service.rb b/app/services/new_service.rb
    new file mode 100644
    index 0000000..7777777
    --- /dev/null
    +++ b/app/services/new_service.rb
    @@ -0,0 +1 @@
    +class NewService; end
    diff --git a/app/services/old_service.rb b/app/services/old_service.rb
    new file mode 100644
    index 0000000..8888888
    --- /dev/null
    +++ b/app/services/old_service.rb
    @@ -0,0 +1 @@
    +class OldService; end
    diff --git a/app/models/concern.rb b/app/models/concern.rb
    index 9999999..aaaaaaa 100644
    --- a/app/models/concern.rb
    +++ b/app/models/concern.rb
    @@ -1 +1 @@
    -  old
    +  new
    diff --git a/app/services/old_name.rb b/app/services/renamed_service.rb
    similarity index 90%
    rename from app/services/old_name.rb
    rename to app/services/renamed_service.rb
  DIFF

  RUN_JSON = {
    "version" => "3.13.6",
    "messages" => [
      "\n\u001b[31mAn error occurred while loading ./spec/services/new_service_spec.rb.\u001b[0m\n" \
      "\u001b[31mNameError:\u001b[0m\n  uninitialized constant NewService\n",
      "No examples found."
    ],
    "examples" => [
      { "id" => "./spec/models/order_spec.rb[1:1:1]", "full_description" => "Order saves is expected to be valid",
        "status" => "passed", "file_path" => "./spec/models/order_spec.rb", "line_number" => 12 },
      { "id" => "./spec/models/order_spec.rb[1:1:2]", "full_description" => "Order saves is expected not to raise",
        "status" => "failed", "file_path" => "./spec/models/order_spec.rb", "line_number" => 12,
        "exception" => { "message" => "expected no error\nsecond line" } },
      { "id" => "./spec/models/order_spec.rb[1:2]", "full_description" => "Order uses the\n  new column",
        "status" => "pending", "file_path" => "./spec/models/order_spec.rb", "line_number" => 20 }
    ],
    "summary" => { "duration" => 0.5, "example_count" => 3, "failure_count" => 1, "pending_count" => 1,
                   "errors_outside_of_examples_count" => 1 }
  }.freeze

  def test_spec_file_accepts_app_and_engine_specs
    assert Prove.spec_file?("spec/models/order_spec.rb")
    assert Prove.spec_file?("engines/dfc_provider/spec/services/image_builder_spec.rb")
  end

  def test_spec_file_rejects_support_code_and_other_files
    refute Prove.spec_file?("spec/support/login_spec.rb")
    refute Prove.spec_file?("spec/factories/order_spec.rb")
    refute Prove.spec_file?("spec/system/support/capybara_spec.rb")
    refute Prove.spec_file?("engines/dfc_provider/spec/support/dfc_spec.rb")
    refute Prove.spec_file?("app/models/order.rb")
    refute Prove.spec_file?("spec/javascripts/order_test.js")
  end

  def test_kept_keeps_specs_migrations_schema_and_locales
    assert Prove.kept?("spec/models/order_spec.rb")
    assert Prove.kept?("engines/dfc_provider/spec/services/image_builder_spec.rb")
    assert Prove.kept?("db/migrate/20260101000000_add_thing.rb")
    assert Prove.kept?("db/schema.rb")
    assert Prove.kept?("config/locales/en.yml")
    refute Prove.kept?("app/services/image_builder.rb")
    refute Prove.kept?("engines/dfc_provider/app/services/image_builder.rb")
    refute Prove.kept?("Gemfile.lock")
  end

  def test_classify
    assert_equal :broken, Prove.classify(head_status: "failed", reverted_status: "passed", new: true)
    assert_equal :pending, Prove.classify(head_status: "pending", reverted_status: "passed", new: true)
    assert_equal :bites, Prove.classify(head_status: "passed", reverted_status: "failed", new: true)
    assert_equal :bites, Prove.classify(head_status: "passed", reverted_status: "failed", new: false)
    assert_equal :no_bite, Prove.classify(head_status: "passed", reverted_status: "passed", new: true)
    assert_equal :unchanged, Prove.classify(head_status: "passed", reverted_status: "passed", new: false)
    assert_equal :unchanged, Prove.classify(head_status: "passed", reverted_status: "passed", new: nil)
    assert_equal :unproven, Prove.classify(head_status: "passed", reverted_status: nil, new: true)
  end

  def test_new_example
    assert_equal false, Prove.new_example?(Set["saves the order"], "saves the order")
    assert_equal true, Prove.new_example?(Set["saves the order"], "refunds the order")
    assert_equal true, Prove.new_example?(:all_new, "anything")
    assert_nil Prove.new_example?(:unknown, "anything")
  end

  def test_changed_specs_are_added_and_modified_spec_files
    prove = Prove.new(OfnReview::Config.new)

    assert_equal %w[spec/models/order_spec.rb spec/services/new_service_spec.rb],
                 prove.send(:changed_specs, OfnReview::Diff.parse(DIFF))
  end

  def test_changed_specs_can_be_restricted_with_spec
    prove = Prove.new(OfnReview::Config.new, specs: ["./spec/models/order_spec.rb"])

    assert_equal ["spec/models/order_spec.rb"], prove.send(:changed_specs, OfnReview::Diff.parse(DIFF))
  end

  def test_revert_plan_restores_code_and_deletes_added_files
    restore, delete = Prove.new(OfnReview::Config.new).send(:revert_plan, OfnReview::Diff.parse(DIFF))

    assert_equal %w[app/models/concern.rb app/services/old_name.rb], restore.sort
    assert_equal %w[app/services/new_service.rb app/services/old_service.rb app/services/renamed_service.rb],
                 delete.sort
  end

  def test_run_parses_examples_and_merges_composed_ones
    run = Prove::Run.parse(JSON.generate(RUN_JSON))

    assert run.parsed?
    assert_equal 1, run.load_errors
    assert_equal 2, run.examples.size

    example = run.for_file("spec/models/order_spec.rb").first
    assert_equal "Order saves", example.full_description
    assert_equal "failed", example.status
    assert_equal 12, example.line
    assert_equal "expected no error", example.error
  end

  def test_run_normalizes_multiline_and_composed_descriptions
    assert_equal "Order saves", Prove::Run.normalize("Order saves is expected to be valid")
    assert_equal "Order saves", Prove::Run.normalize(" Order\n  saves ")
    assert_equal "Order uses the new column",
                 Prove::Run.parse(JSON.generate(RUN_JSON)).examples.last.full_description
  end

  def test_run_attributes_load_errors_to_a_spec_file
    run = Prove::Run.parse(JSON.generate(RUN_JSON))

    assert run.loaded_with_error?("spec/services/new_service_spec.rb")
    refute run.loaded_with_error?("spec/models/order_spec.rb")
    assert_equal "NameError: uninitialized constant NewService",
                 run.error_at("spec/services/new_service_spec.rb")
  end

  def test_run_keeps_the_measured_duration
    run = Prove::Run.parse(JSON.generate(RUN_JSON), duration: 12.5)

    assert_in_delta 12.5, run.duration
  end

  def test_run_without_a_report_did_not_start
    run = Prove::Run.failed(output: "rbenv: version `3.4.8' is not installed", duration: 3.0)

    refute run.parsed?
    assert_empty run.examples
    assert_in_delta 3.0, run.duration
  end
end
