# frozen_string_literal: true

# Issue #14749 "Tags casing are not consistent across the system" (bug-s3).
#
# Where the expectations come from:
# - The issue: order cycle tags are lowercased by the system ("TEst" becomes
#   "test"), tag rule tags are not, and a default rule for "TEST" is ignored, so
#   the order cycle stays visible. Expected: "All tags should be lower case".
# - The maintainer's comment on the issue (chahmedejaz, 14 Nov 2026), which
#   sets the scope: rule comparisons case-insensitive, customer tags included,
#   existing rules must work without a data migration; tags typed in tag rules
#   are lowercased as they are added and when saved.
#
# Rules "saved before the fix" are written the old way: the preference is set
# on the persisted rule, which writes it to the preference store as typed.

# `context` is the running example: the lambda is defined at file level, where
# FactoryBot's `create` is not available.
shop_with_open_order_cycle = lambda do |context, exchange_tags|
  distributor = context.create(:distributor_enterprise, name: "The Garlic Guru", with_payment_and_shipping: true)
  producer = context.create(:supplier_enterprise, name: "Onion Orchard")
  product = context.create(:simple_product, name: "Garlic", enterprise_id: producer.id)
  order_cycle = context.create(:simple_order_cycle, name: "Autumn cycle", coordinator: producer,
                                            suppliers: [producer], distributors: [distributor],
                                            variants: product.variants, orders_close_at: 2.days.from_now)
  order_cycle.exchanges.outgoing.to_enterprise(distributor).first.update!(tag_list: exchange_tags)
  [distributor, product]
end

scenario "A default rule typed in capitals hides the order cycle it names" do
  issue 14749

  setup do
    # Issue step 1: the order cycle is tagged "TEst"; the system stores "test".
    distributor, product = shop_with_open_order_cycle.call(self, "TEst")
    # Issue step 2: a default rule hiding order cycles tagged "TEST", saved as typed.
    rule = create(:filter_order_cycles_tag_rule, enterprise: distributor, is_default: true,
                                                 preferred_matched_order_cycles_visibility: "hidden")
    rule.preferred_exchange_tags = "TEST"
    remember distributor:, product:
  end

  step "Open the shopfront as a guest" do
    visit enterprise_shop_path(remembered(:distributor))
    expect(page).to have_content "The Garlic Guru"
    # Products load after the page; checking before would prove nothing.
    expect(page).to have_no_content "Loading products"
  end

  verify "the order cycle tagged test is not offered" do
    expect(page).to have_no_selector "#product-#{remembered(:product).id}"
  end
end

scenario "A customer rule typed in capitals applies to a customer tagged in lower case" do
  issue 14749

  setup do
    distributor, product = shop_with_open_order_cycle.call(self, "members")
    # Order cycles tagged "members" are hidden by default...
    create(:filter_order_cycles_tag_rule, enterprise: distributor, is_default: true,
                                          preferred_exchange_tags: "members",
                                          preferred_matched_order_cycles_visibility: "hidden")
    # ...and shown to customers tagged "VIP", a rule saved as typed.
    rule = create(:filter_order_cycles_tag_rule, enterprise: distributor,
                                                 preferred_exchange_tags: "members",
                                                 preferred_matched_order_cycles_visibility: "visible")
    rule.preferred_customer_tags = "VIP"
    shopper = create(:user)
    create(:customer, enterprise: distributor, user: shopper, email: shopper.email, tag_list: "vip")
    remember distributor:, product:, shopper:
  end

  login_as :shopper

  step "Open the shopfront as the customer tagged vip" do
    visit enterprise_shop_path(remembered(:distributor))
    expect(page).to have_content "The Garlic Guru"
    # Products load after the page; checking before would prove nothing.
    expect(page).to have_no_content "Loading products"
  end

  verify "the order cycle for VIP customers is offered" do
    expect(page).to have_selector "#product-#{remembered(:product).id}"
  end
end

scenario "A tag typed with capitals in a tag rule is shown and saved in lower case" do
  issue 14749

  setup do
    distributor = create(:distributor_enterprise, name: "The Garlic Guru")
    remember distributor:, manager: distributor.owner
  end

  login_as :manager

  step "Open the shop's Tag Rules settings" do
    visit main_app.edit_admin_enterprise_path(remembered(:distributor))
    click_link "Tag Rules"
  end

  step "Add a default rule for order cycles and type the tag TeSt" do
    click_button "+ Add A New Default Rule"
    tomselect_select "Show or Hide order cycles in my shopfront", from: "rule_type_selector"
    click_button "Add Rule"
    within("#default-tag-rule") do
      input = find(".tags-input .tags input")
      input.click
      input.set "TeSt\n"
    end
  end

  verify "the tag is shown as test" do
    within("#default-tag-rule") do
      expect(page).to have_selector ".tag-list .tag-item span", exact_text: "test"
    end
  end

  step "Save, then open the Tag Rules settings again" do
    click_button "Update"
    expect(page).to have_content "has been successfully updated"
    visit main_app.edit_admin_enterprise_path(remembered(:distributor))
    click_link "Tag Rules"
  end

  verify "the saved tag is test" do
    within("#default-tag-rule") do
      expect(page).to have_selector ".tag-list .tag-item span", exact_text: "test"
    end
  end
end
