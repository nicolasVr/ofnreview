# frozen_string_literal: true

require_relative "../test_helper"

class ModifiedMigrationTest < OfnReviewTest
  def test_editing_an_existing_migration_is_an_error
    diff = diff_from(modified_file("db/migrate/20260101000000_create_widgets.rb",
                                   hunk(at: 5, removed: ["    t.string :name"], added: ["    t.string :title"])))

    findings = run_check(OfnReview::Checks::ModifiedMigration, diff)

    assert_equal 1, findings.size
    assert_equal :error, findings.first.severity
    assert_equal "db/migrate/20260101000000_create_widgets.rb", findings.first.path
    assert_includes findings.first.message, "existing migration modified"
  end

  def test_deleting_an_existing_migration_is_an_error
    diff = diff_from(deleted_file("db/migrate/20260101000000_create_widgets.rb", ["class CreateWidgets", "end"]))

    findings = run_check(OfnReview::Checks::ModifiedMigration, diff)

    assert_equal 1, findings.size
    assert_includes findings.first.message, "existing migration deleted"
  end

  def test_a_new_migration_is_fine
    diff = diff_from(added_file("db/migrate/20260202000000_add_title_to_widgets.rb",
                                ["class AddTitleToWidgets < ActiveRecord::Migration[7.0]", "end"]))

    assert_empty run_check(OfnReview::Checks::ModifiedMigration, diff)
  end

  def test_engine_migrations_are_covered
    diff = diff_from(modified_file("engines/dfc_provider/db/migrate/20260101000000_create_x.rb",
                                   hunk(at: 1, added: ["# touched"])))

    findings = run_check(OfnReview::Checks::ModifiedMigration, diff)

    assert_equal 1, findings.size
    assert_equal :error, findings.first.severity
  end
end
