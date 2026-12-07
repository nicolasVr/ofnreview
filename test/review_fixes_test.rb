# frozen_string_literal: true

require_relative "test_helper"
require "ofnreview/throwaway_db"
require "ofnreview/brief"
require "ofnreview/prove"

# Regression tests for the findings of the first independent review.
class ReviewFixesTest < OfnReviewTest
  include DiffFixtures

  def test_a_backfill_only_covers_the_column_it_names
    diff = diff_from(
      added_file("db/migrate/20260501000000_add_owner_to_variants.rb", [
                   "class AddOwnerToVariants < ActiveRecord::Migration[7.0]",
                   "  def up",
                   "    add_reference :spree_variants, :owner, null: true",
                   "    Spree::Variant.update_all(owner_id: 1)",
                   "  end",
                   "end",
                 ]) +
      modified_file("app/models/spree/order.rb",
                    hunk(at: 7, added: ["  belongs_to :distributor, optional: false"]))
    )

    findings = run_check(OfnReview::Checks::DataMigrationNeeded, diff)
    assert_equal 1, findings.size
    assert_match(/`distributor`/, findings.first.message)
  end

  def test_database_url_escapes_credentials
    config = OfnReview::Config.new("OFN_DB_PASSWORD" => "x@y:5432/open_food_network_dev#", "OFN_DB_USERNAME" => "o/f")
    db = OfnReview::ThrowawayDb.new(config, label: "t")
    uri = URI.parse(db.url)
    assert_equal "localhost", uri.host
    assert_equal "/#{db.name}", uri.path
    assert_equal "x@y:5432/open_food_network_dev#", URI.decode_www_form_component(uri.password)
  end

  def test_binary_patch_payload_is_not_read_as_added_lines
    text = <<~DIFF
      diff --git a/app/assets/logo.png b/app/assets/logo.png
      new file mode 100644
      GIT binary patch
      literal 12
      +abcdefgh
      +ijklmnop

      diff --git a/app/models/x.rb b/app/models/x.rb
      --- a/app/models/x.rb
      +++ b/app/models/x.rb
      @@ -1,0 +2 @@
      +  def y; end
    DIFF
    diff = diff_from(text)
    assert_empty diff["app/assets/logo.png"].added
    assert_equal [2], diff["app/models/x.rb"].added.map(&:number)
  end

  def test_focus_metadata_is_reported
    diff = diff_from(added_file("spec/models/x_spec.rb", ['  it "works", focus: true do']))
    findings = run_check(OfnReview::Checks::SpecPitfalls, diff)
    assert(findings.any? { |f| f.message.include?("focused spec") })
  end

  def test_related_spec_mapping_is_exact
    related = OfnReview::Brief.method(:related?)
    assert related.call("app/models/spree/variant.rb", "spec/models/spree/variant_spec.rb")
    assert related.call("app/controllers/admin/foo_controller.rb", "spec/controllers/admin/foo_controller_spec.rb")
    assert related.call("app/views/layouts/darkswarm.html.haml", "spec/views/layouts/darkswarm.html.haml_spec.rb")
    assert related.call("engines/dfc_provider/app/services/dfc_builder.rb", "engines/dfc_provider/spec/services/dfc_builder_spec.rb")
    refute related.call("app/models/product.rb", "spec/system/admin/products_spec.rb")
    refute related.call("app/models/product.rb", "spec/models/product_import_spec.rb")
  end

  def test_rswag_examples_are_attributed_to_their_spec_file
    json = {
      "examples" => [
        { "id" => "./engines/dfc_provider/spec/requests/sale_sessions_spec.rb[1:1:1:1]",
          "file_path" => "/gems/rswag-specs-2.17.0/lib/rswag/specs/example_group_helpers.rb",
          "line_number" => 143, "full_description" => "SaleSessions returns 200", "status" => "passed" },
      ],
      "summary" => { "errors_outside_of_examples_count" => 0, "duration" => 1.0 },
    }.to_json
    example = OfnReview::Prove::Run.parse(json).examples.first
    assert_equal "engines/dfc_provider/spec/requests/sale_sessions_spec.rb", example.path
    assert_nil example.line
  end

  # The JSON keys `prove --format json` writes are the ones `brief` reads.
  def test_brief_reads_the_prove_json_contract
    prove = {
      "totals" => { "bites" => 3, "no_bite" => 1, "broken" => 0, "unchanged" => 2, "pending" => 0, "unproven" => 0 },
      "specs" => [{ "file" => "spec/models/x_spec.rb", "bites" => 3, "no_bite" => 1 }],
      "examples" => [{ "status" => "no-bite", "location" => "spec/models/x_spec.rb:9", "description" => "X works" }],
    }
    brief = OfnReview::Brief.allocate
    git = Struct.new(:sha) { def git!(*) = "#{sha}\n" }.new("abc")
    brief.instance_variable_set(:@in, OfnReview::Brief::Input.new(prove: prove, git: git, head: "HEAD"))
    text = brief.send(:prove_summary)
    assert_match(/Bites: 3, passes without the fix: 1/, text)
    assert_match(/no-bite: `spec\/models\/x_spec.rb:9` X works/, text)
    refute_match(/Warning/, text, "no head in the JSON: nothing to compare")
  end

  def test_test_sheets_come_last_in_the_pack
    brief = OfnReview::Brief.allocate
    %i[header evidence coverage_section questions review_threads provenance ui_sheet api_markdown].each do |name|
      brief.define_singleton_method(name) { "## #{name}" }
    end
    sections = brief.markdown.scan(/^## (\w+)/).flatten
    assert_equal %w[ui_sheet api_markdown], sections.last(2)
  end

  def test_brief_warns_when_prove_ran_on_another_commit
    brief = OfnReview::Brief.allocate
    git = Struct.new(:sha) { def git!(*) = "#{sha}\n" }.new("5c6dac6978aaaa")
    prove = { "head" => "c09e931dd9bbbb", "totals" => {}, "examples" => [] }
    brief.instance_variable_set(:@in, OfnReview::Brief::Input.new(prove: prove, git: git, head: "HEAD"))
    assert_match(/results are for `c09e931dd9`, this pack is for `5c6dac6978`/, brief.send(:prove_summary))
  end
end
