# frozen_string_literal: true

require_relative "test_helper"

class DiffTest < OfnReviewTest
  def test_parses_an_added_file
    diff = diff_from(added_file("app/models/product.rb", ["class Product", "end"]))

    change = diff.files.first
    assert_equal "app/models/product.rb", change.path
    assert_equal "app/models/product.rb", change.old_path
    assert_equal :added, change.status
    assert change.added?
    refute change.deleted?
    assert_equal [[1, "class Product"], [2, "end"]], change.added.map { |l| [l.number, l.text] }
    assert_empty change.removed
  end

  def test_parses_a_deleted_file
    diff = diff_from(deleted_file("db/migrate/20260101000000_create_widgets.rb", ["class CreateWidgets", "end"], at: 3))

    change = diff.files.first
    assert_equal :deleted, change.status
    assert change.deleted?
    refute change.added?
    assert_empty change.added
    assert_equal [[3, "class CreateWidgets"], [4, "end"]], change.removed.map { |l| [l.number, l.text] }
  end

  def test_parses_a_renamed_file
    diff = diff_from(renamed_file("app/models/spree/variant.rb", "app/models/spree/variant_record.rb"))

    change = diff.files.first
    assert_equal :renamed, change.status
    assert_equal "app/models/spree/variant_record.rb", change.path
    assert_equal "app/models/spree/variant.rb", change.old_path
    assert_empty change.added
    assert_empty change.removed
  end

  def test_numbers_hunk_lines_in_old_and_new_files
    diff = diff_from(modified_file("app/models/product.rb",
                                   hunk(at: 10, removed: ["old_a", "old_b"], added: ["new_a"])))

    change = diff.files.first
    assert_equal [[10, "old_a"], [11, "old_b"]], change.removed.map { |l| [l.number, l.text] }
    assert_equal [[10, "new_a"]], change.added.map { |l| [l.number, l.text] }
  end

  def test_hunk_new_start_differs_after_inserted_lines
    diff = diff_from(modified_file("app/models/product.rb",
                                   hunk(at: 10, new_at: 12, removed: ["old"], added: ["new_1", "new_2"])))

    change = diff.files.first
    assert_equal [10], change.removed.map(&:number)
    assert_equal [12, 13], change.added.map(&:number)
  end

  def test_numbers_several_hunks_in_one_file
    diff = diff_from(modified_file("config/locales/fr.yml",
                                   hunk(at: 2, removed: ["  a: 1"]),
                                   hunk(at: 40, added: ["  b: 2"])))

    change = diff.files.first
    assert_equal [2], change.removed.map(&:number)
    assert_equal [40], change.added.map(&:number)
  end

  def test_parses_several_files
    diff = diff_from(added_file("app/models/a.rb", ["a"]) + modified_file("app/models/b.rb", hunk(at: 1, added: ["b"])))

    assert_equal ["app/models/a.rb", "app/models/b.rb"], diff.paths
    assert_equal "app/models/b.rb", diff["app/models/b.rb"].path
    assert_nil diff["app/models/c.rb"]
    refute diff.empty?
    assert_equal ["app/models/b.rb"], diff.select { |f| f.status == :modified }.map(&:path)
  end

  def test_add_untracked_treats_the_file_as_entirely_added
    diff = OfnReview::Diff.new([])
    diff.add_untracked("spec/models/product_spec.rb", "line one\nline two\n")

    change = diff["spec/models/product_spec.rb"]
    assert change.added?
    assert change.untracked
    assert_equal [[1, "line one"], [2, "line two"]], change.added.map { |l| [l.number, l.text] }
  end

  def test_file_change_predicates
    {
      spec?: { "spec/models/product_spec.rb" => true, "spec/javascripts/foo_test.js" => true,
               "app/models/product.rb" => false },
      view?: { "app/views/home/index.html.haml" => true, "app/components/foo/bar.html.erb" => true,
               "app/models/product.rb" => false },
      migration?: { "db/migrate/20260101000000_add_thing.rb" => true,
                    "engines/dfc_provider/db/migrate/20260101000000_add_thing.rb" => true,
                    "app/models/product.rb" => false },
      app_code?: { "app/models/product.rb" => true, "lib/open_food_network/feature_toggle.rb" => true,
                   "engines/dfc_provider/app/models/catalog.rb" => true, "lib/tasks/product.rake" => false,
                   "spec/models/product_spec.rb" => false },
      ruby?: { "app/models/product.rb" => true, "Gemfile" => true, "Rakefile" => true,
               "lib/tasks/product.rake" => true, "app/webpacker/foo.js" => false },
    }.each do |predicate, cases|
      cases.each do |path, expected|
        change = OfnReview::Diff::FileChange.new(path: path, old_path: path, status: :modified)
        assert_equal expected, change.public_send(predicate), "#{predicate} of #{path}"
      end
    end
  end

  def test_file_change_extension
    change = OfnReview::Diff::FileChange.new(path: "app/models/product.rb", old_path: "app/models/product.rb",
                                             status: :modified)
    assert_equal ".rb", change.ext
  end
end
