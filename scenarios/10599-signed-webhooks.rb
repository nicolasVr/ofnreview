# frozen_string_literal: true

# Issue #10599 "Add HMAC header for verification".
#
# Where the expectations come from:
# - The issue: a receiver must be able to verify that a webhook was sent by the
#   OFN instance and not by someone else, with an HMAC header "like GitHub".
# - The issue comments (olivier5741, agreed by dacook): the signing secret is
#   separate from the user's API key.
# - Nicolas's decisions before coding (not in the issue, marked "decision"
#   below): the format is Standard Webhooks v1
#   (https://github.com/standard-webhooks/standard-webhooks/blob/main/spec/standard-webhooks.md),
#   each endpoint has its own secret, endpoints configured before the change
#   stay unsigned until their owner generates a secret, and a secret can be
#   replaced.
#
# The signature check below follows the Standard Webhooks spec text, not OFN's
# code: signed content "id.timestamp.body", HMAC-SHA256 keyed with the base64
# part of the secret after "whsec_", header "webhook-signature" holding
# space-separated "v1,<base64>" entries.
#
# Deliveries are caught with WebMock (enabled by OFN's spec_helper) and sent by
# running the queued WebhookDeliveryJob, as OFN's own system specs do for
# ConnectAppJob.

require "openssl"

receiver_url = "https://receiver.example.org/ofn-webhooks"

# The value of one header of a captured request, whatever its case.
header = lambda do |request, name|
  request.headers.find { |key, _| key.to_s.casecmp?(name) }&.last
end

# True when one of the request's signatures was made with this secret over
# this body, as a Standard Webhooks receiver would check it.
signed_with = lambda do |request, secret, body: request.body|
  signatures = header.call(request, "webhook-signature").to_s.split
  next false if secret.to_s.empty? || signatures.empty?

  key = secret.delete_prefix("whsec_").unpack1("m0")
  content = "#{header.call(request, 'webhook-id')}.#{header.call(request, 'webhook-timestamp')}.#{body}"
  expected = "v1,#{[OpenSSL::HMAC.digest('SHA256', key, content)].pack('m0')}"
  signatures.any? { |signature| OpenSSL.fixed_length_secure_compare(signature.ljust(expected.size), expected) }
end

# The signing secret shown in a table row of Developer settings, if any.
secret_in_row = lambda do |page, event_type|
  row = page.find(:table_row, [event_type])
  row.all("input", visible: :all).map(&:value).find { |value| value.to_s.start_with?("whsec_") }
end

# Click the existing "Test webhook endpoint" button and deliver what it queued.
send_test_delivery = lambda do |context, event_type|
  context.within(:table_row, [event_type]) do
    context.accept_confirm { context.click_button "Test webhook endpoint" }
  end
  context.expect(context.page).to context.have_content "Some test data will be sent to the webhook url"
  context.perform_enqueued_jobs(only: WebhookDeliveryJob)
end

payment_event = "Post webhook on Payment status change"

scenario "An integrator verifies a webhook delivery with the endpoint's secret" do
  issue 10599

  setup do
    integrator = create(:user, show_api_key_view: true, spree_api_key: SecureRandom.hex(24))
    deliveries = []
    stub_request(:post, receiver_url).to_return do |request|
      deliveries << request
      { status: 200 }
    end
    remember integrator:, deliveries:
  end

  login_as :integrator

  step "Open My account > Developer settings" do
    visit "/account"
    find("a", text: "DEVELOPER SETTINGS").click
  end

  step "Add a webhook endpoint for payment status changes" do
    within(:table_row, [payment_event]) do
      find("input[type=url]").set(receiver_url)
      click_button "Create"
    end
    find("a", text: "DEVELOPER SETTINGS").click
    expect(page).to have_content receiver_url
  end

  verify "a signing secret is shown for the new endpoint" do
    expect(secret_in_row.call(page, payment_event)).to be_present
  end

  verify "the signing secret is not the user's API key" do
    secret = secret_in_row.call(page, payment_event)
    expect(secret).to be_present
    expect(secret).not_to include remembered(:integrator).spree_api_key
  end

  step "Send a test delivery to the endpoint" do
    remember secret: secret_in_row.call(page, payment_event)
    send_test_delivery.call(self, payment_event)
  end

  verify "the receiver can verify the delivery with the secret shown" do
    request = remembered(:deliveries).last
    expect(request).to be_present
    expect(signed_with.call(request, remembered(:secret))).to be true
  end

  verify "a delivery whose content was changed fails the check" do
    request = remembered(:deliveries).last
    expect(header.call(request, "webhook-signature")).to be_present
    expect(signed_with.call(request, remembered(:secret), body: "#{request.body} ")).to be false
  end
end

# Decision: endpoints configured before the change keep working as before, and
# their owner chooses when to start signing.
scenario "An endpoint configured before signing keeps working until its owner adds a secret" do
  issue 10599

  setup do
    integrator = create(:user, show_api_key_view: true)
    endpoint = integrator.webhook_endpoints.create!(url: receiver_url,
                                                    webhook_type: "payment_status_changed")
    # The old way: no secret. The column only exists once the PR is applied.
    if WebhookEndpoint.column_names.include?("secret")
      WebhookEndpoint.where(id: endpoint.id).update_all(secret: nil)
    end
    deliveries = []
    stub_request(:post, receiver_url).to_return do |request|
      deliveries << request
      { status: 200 }
    end
    remember integrator:, deliveries:
  end

  login_as :integrator

  step "Open My account > Developer settings" do
    visit "/account"
    find("a", text: "DEVELOPER SETTINGS").click
  end

  step "Send a test delivery to the existing endpoint" do
    send_test_delivery.call(self, payment_event)
  end

  verify "the delivery still arrives, without signature headers (decision)" do
    request = remembered(:deliveries).last
    expect(request).to be_present
    expect(request.headers.keys.map(&:downcase)).not_to include(start_with("webhook-"))
  end

  step "Generate a secret for the endpoint" do
    within(:table_row, [payment_event]) { click_button "Generate secret" }
    find("a", text: "DEVELOPER SETTINGS").click
  end

  verify "a signing secret is now shown for the endpoint (decision)" do
    expect(secret_in_row.call(page, payment_event)).to be_present
  end

  step "Send another test delivery" do
    remember secret: secret_in_row.call(page, payment_event)
    send_test_delivery.call(self, payment_event)
  end

  verify "the receiver can verify the new delivery with that secret" do
    expect(signed_with.call(remembered(:deliveries).last, remembered(:secret))).to be true
  end
end

# Decision: a secret that leaked can be replaced; the old one stops working.
scenario "An integrator replaces a leaked secret" do
  issue 10599

  setup do
    integrator = create(:user, show_api_key_view: true)
    integrator.webhook_endpoints.create!(url: receiver_url, webhook_type: "payment_status_changed")
    deliveries = []
    stub_request(:post, receiver_url).to_return do |request|
      deliveries << request
      { status: 200 }
    end
    remember integrator:, deliveries:
  end

  login_as :integrator

  step "Open My account > Developer settings" do
    visit "/account"
    find("a", text: "DEVELOPER SETTINGS").click
    remember old_secret: secret_in_row.call(page, payment_event)
  end

  step "Replace the endpoint's secret and confirm" do
    within(:table_row, [payment_event]) do
      accept_confirm { click_button "Regenerate secret" }
    end
    find("a", text: "DEVELOPER SETTINGS").click
  end

  verify "a different secret is shown (decision)" do
    secret = secret_in_row.call(page, payment_event)
    expect(secret).to be_present
    expect(secret).not_to eq remembered(:old_secret)
  end

  step "Send a test delivery" do
    remember new_secret: secret_in_row.call(page, payment_event)
    send_test_delivery.call(self, payment_event)
  end

  verify "the new secret verifies the delivery and the old one does not (decision)" do
    request = remembered(:deliveries).last
    expect(signed_with.call(request, remembered(:new_secret))).to be true
    expect(signed_with.call(request, remembered(:old_secret))).to be false
  end
end
