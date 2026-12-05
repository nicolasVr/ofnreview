# frozen_string_literal: true

# A shopfront a guest can buy from: one distributor with an open order cycle
# offering one product.
#
# The data follows OFN's own system specs (spec/system/consumer/shopping/
# shopping_spec.rb and products_spec.rb): a distributor needs payment and
# shipping methods before its order cycle counts as ready for checkout, and an
# order cycle needs an incoming exchange before the shop page lists its
# products.
scenario "A guest buys from a shopfront with an open order cycle" do
  setup do
    distributor = create(:distributor_enterprise, name: "The Garlic Guru", with_payment_and_shipping: true)
    producer = create(:supplier_enterprise, name: "Onion Orchard")
    product = create(:simple_product, name: "Garlic", enterprise_id: producer.id)
    order_cycle = create(:simple_order_cycle,
                         name: "Autumn cycle",
                         coordinator: producer,
                         suppliers: [producer],
                         distributors: [distributor],
                         variants: product.variants,
                         orders_close_at: 2.days.from_now)

    remember distributor:, producer:, product:, order_cycle:
  end

  step "Open the shopfront" do
    visit enterprise_shop_path(remembered(:distributor))
  end

  verify "the open order cycle offers the producer's product" do
    product = remembered(:product)
    expect(page).to have_selector "#product-#{product.id}"
    within "#product-#{product.id}" do
      expect(page).to have_content "Garlic"
      expect(page).to have_content "Onion Orchard"
    end
  end

  step "Add the product to the cart" do
    variant = remembered(:product).variants.first
    within "#variant-#{variant.id}" do
      click_button "Add"
    end

    expect(page).to have_content "1 in cart"
    # The shopfront saves the cart one second after the click (Angular
    # debounce). Wait for the saved state, so this step's query count covers
    # the request that wrote the line item and not only the click.
    expect(page).to have_no_selector ".cart-span.dirty"
  end
end
