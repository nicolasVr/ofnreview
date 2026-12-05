# frozen_string_literal: true

require_relative "../test_helper"

class DataMigrationNeededTest < OfnReviewTest
  def test_s1_shape_nullable_reference_plus_required_association_warns
    diff = diff_from(
      added_file("db/migrate/20260501000000_add_owner_to_variants.rb", [
                   "class AddOwnerToVariants < ActiveRecord::Migration[7.0]",
                   "  def change",
                   "    add_reference :spree_variants, :owner, null: true",
                   "  end",
                   "end",
                 ]) +
      modified_file("app/models/spree/variant.rb",
                    hunk(at: 7, added: ["  belongs_to :owner, optional: false"]))
    )

    findings = run_check(OfnReview::Checks::DataMigrationNeeded, diff)

    assert_equal 1, findings.size
    assert_equal :warn, findings.first.severity
    assert_includes findings.first.message, "`owner`"
    assert_includes findings.first.message, "without default or backfill"
    assert_equal "app/models/spree/variant.rb", findings.first.path
    assert_equal 7, findings.first.line
  end

  def test_14294_shape_defaulted_column_and_conditional_validation_do_not_warn
    diff = diff_from(
      added_file("db/migrate/20260601000000_add_customer_type_to_orders.rb", [
                   "class AddCustomerTypeToOrders < ActiveRecord::Migration[7.0]",
                   "  def change",
                   "    add_column :spree_orders, :customer_type, :string, default: \"consumer\", null: false",
                   "    add_column :spree_orders, :delivery_note, :string",
                   "  end",
                   "end",
                 ]) +
      modified_file("app/models/spree/order.rb", hunk(at: 20, added: [
                                                       "  validates :customer_type, presence: true",
                                                       "  validates :delivery_note, presence: true, if: :needs_note?",
                                                     ]))
    )

    assert_empty run_check(OfnReview::Checks::DataMigrationNeeded, diff)
  end

  def test_a_backfill_in_the_migration_clears_the_model_warning
    diff = diff_from(
      added_file("db/migrate/20260501000000_add_owner_to_variants.rb", [
                   "class AddOwnerToVariants < ActiveRecord::Migration[7.0]",
                   "  def up",
                   "    add_reference :spree_variants, :owner, null: true",
                   "    Spree::Variant.update_all(owner_id: 1)",
                   "  end",
                   "end",
                 ]) +
      modified_file("app/models/spree/variant.rb",
                    hunk(at: 7, added: ["  belongs_to :owner, optional: false"]))
    )

    assert_empty run_check(OfnReview::Checks::DataMigrationNeeded, diff)
  end

  def test_not_null_column_without_default_on_an_existing_table_warns
    diff = diff_from(
      added_file("db/migrate/20260701000000_add_note_to_orders.rb", [
                   "class AddNoteToOrders < ActiveRecord::Migration[7.0]",
                   "  def change",
                   "    add_column :spree_orders, :note, :string, null: false",
                   "  end",
                   "end",
                 ])
    )

    findings = run_check(OfnReview::Checks::DataMigrationNeeded, diff)

    assert_equal 1, findings.size
    assert_equal :warn, findings.first.severity
    assert_includes findings.first.message, "NOT NULL column `note`"
    assert_equal 3, findings.first.line
  end

  def test_not_null_column_inside_create_table_is_fine
    diff = diff_from(
      added_file("db/migrate/20260702000000_create_new_things.rb", [
                   "class CreateNewThings < ActiveRecord::Migration[7.0]",
                   "  def change",
                   "    create_table :new_things do |t|",
                   "      t.string :name, null: false",
                   "      t.timestamps",
                   "    end",
                   "  end",
                   "end",
                 ])
    )

    assert_empty run_check(OfnReview::Checks::DataMigrationNeeded, diff)
  end

  def test_renamed_preference_warns
    diff = diff_from(
      modified_file("app/models/spree/app_configuration.rb",
                    hunk(at: 30, removed: ['    preference :old_shop_name, :string, default: "OFN"'],
                         added: ['    preference :new_shop_name, :string, default: "OFN"']))
    )

    findings = run_check(OfnReview::Checks::DataMigrationNeeded, diff)

    assert_equal 1, findings.size
    assert_equal :warn, findings.first.severity
    assert_includes findings.first.message, "old_shop_name"
    assert_equal "app/models/spree/app_configuration.rb", findings.first.path
  end

  def test_added_preference_alone_does_not_warn
    diff = diff_from(
      modified_file("app/models/spree/app_configuration.rb",
                    hunk(at: 30, added: ['    preference :new_shop_name, :string, default: "OFN"']))
    )

    assert_empty run_check(OfnReview::Checks::DataMigrationNeeded, diff)
  end

  def test_optional_association_does_not_warn
    diff = diff_from(
      added_file("db/migrate/20260501000000_add_owner_to_variants.rb", [
                   "class AddOwnerToVariants < ActiveRecord::Migration[7.0]",
                   "  def change",
                   "    add_reference :spree_variants, :owner, null: true",
                   "  end",
                   "end",
                 ]) +
      modified_file("app/models/spree/variant.rb",
                    hunk(at: 7, added: ["  belongs_to :owner, optional: true"]))
    )

    assert_empty run_check(OfnReview::Checks::DataMigrationNeeded, diff)
  end

  def test_required_association_on_a_defaulted_column_does_not_warn
    diff = diff_from(
      added_file("db/migrate/20260501000000_add_owner_to_variants.rb", [
                   "class AddOwnerToVariants < ActiveRecord::Migration[7.0]",
                   "  def change",
                   "    add_column :spree_variants, :owner_id, :integer, default: 1, null: false",
                   "  end",
                   "end",
                 ]) +
      modified_file("app/models/spree/variant.rb",
                    hunk(at: 7, added: ["  belongs_to :owner, optional: false"]))
    )

    assert_empty run_check(OfnReview::Checks::DataMigrationNeeded, diff)
  end

  def test_required_association_with_no_migration_at_all_warns
    diff = diff_from(
      modified_file("app/models/spree/variant.rb",
                    hunk(at: 7, added: ["  belongs_to :owner, optional: false"]))
    )

    findings = run_check(OfnReview::Checks::DataMigrationNeeded, diff)

    assert_equal 1, findings.size
    assert_includes findings.first.message, "with no data migration in this branch"
  end

  def test_presence_validation_on_a_new_undefaulted_column_warns
    diff = diff_from(
      added_file("db/migrate/20260703000000_add_sku_to_products.rb", [
                   "class AddSkuToProducts < ActiveRecord::Migration[7.0]",
                   "  def change",
                   "    add_column :spree_products, :sku, :string",
                   "  end",
                   "end",
                 ]) +
      modified_file("app/models/spree/product.rb",
                    hunk(at: 12, added: ["  validates :sku, presence: true"]))
    )

    findings = run_check(OfnReview::Checks::DataMigrationNeeded, diff)

    assert_equal 1, findings.size
    assert_includes findings.first.message, "presence validation added"
  end

  def test_change_column_null_false_without_backfill_warns
    diff = diff_from(
      added_file("db/migrate/20260704000000_require_order_email.rb", [
                   "class RequireOrderEmail < ActiveRecord::Migration[7.0]",
                   "  def change",
                   "    change_column_null :spree_orders, :email, false",
                   "  end",
                   "end",
                 ])
    )

    findings = run_check(OfnReview::Checks::DataMigrationNeeded, diff)

    assert_equal 1, findings.size
    assert_includes findings.first.message, "column `email` changed to NOT NULL"
  end

  def test_renamed_column_is_reported_as_a_note
    diff = diff_from(
      added_file("db/migrate/20260705000000_rename_order_note.rb", [
                   "class RenameOrderNote < ActiveRecord::Migration[7.0]",
                   "  def change",
                   "    rename_column :spree_orders, :note, :customer_note",
                   "  end",
                   "end",
                 ])
    )

    findings = run_check(OfnReview::Checks::DataMigrationNeeded, diff)

    assert_equal 1, findings.size
    assert_equal :info, findings.first.severity
    assert_includes findings.first.message, "column `note` renamed or removed"
  end
end
