# frozen_string_literal: true

require_relative "test_helper"
require "ofnreview/api_sheet"

# Builds a throwaway git repo with a base and a head commit, like an OFN branch.
class ApiSheetTest < OfnReviewTest
  BASE_DFC = <<~YAML
    security:
    - oidc_token: []
    - ofn_api_token: []
    paths:
      "/api/dfc/addresses/{id}":
        parameters:
        - name: id
          in: path
          required: true
        get:
          summary: Show address
          responses:
            '200':
              description: success
  YAML

  HEAD_DFC = <<~YAML
    security:
    - oidc_token: []
    - ofn_api_token: []
    paths:
      "/api/dfc/addresses/{id}":
        parameters:
        - name: id
          in: path
          required: true
        get:
          summary: Show address
          responses:
            '200':
              description: success
      "/api/dfc/enterprises/{enterprise_id}/sale_sessions":
        parameters:
        - name: enterprise_id
          in: path
          required: true
        get:
          summary: List SaleSessions
          security:
          - oidc_token: []
          responses:
            '200':
              description: success
              content:
                application/json:
                  examples:
                    success:
                      value:
                        "@graph": [{"@type": "dfc-b:SaleSession"}]
            '401':
              description: unauthorized
  YAML

  HEAD_V1 = <<~YAML
    paths:
      "/api/v1/customers":
        post:
          summary: Create customer
          requestBody:
            content:
              application/json:
                examples:
                  c:
                    value: {"data": {"attributes": {"email": "a@b.c"}}}
          responses:
            '201':
              description: created
  YAML

  def setup
    super
    @repo = Dir.mktmpdir
    git("init", "-q", "-b", "main")
    write("swagger/dfc.yaml", BASE_DFC)
    write("engines/dfc_provider/app/services/authorization_control.rb", '@request.headers["X-Api-Token"]')
    write("app/controllers/api/v1/base_controller.rb", "def api_key; end # no header read here")
    commit("base")
    @base = git("rev-parse", "HEAD").strip
    write("swagger/dfc.yaml", HEAD_DFC)
    write("swagger/v1.yaml", HEAD_V1)
    write("engines/dfc_provider/spec/requests/sale_sessions_spec.rb", 'path "/api/dfc/new_thing" do')
    commit("head")
  end

  def teardown
    FileUtils.rm_rf(@repo)
    super
  end

  def sheet
    g = OfnReview::Git.new(@repo)
    OfnReview::ApiSheet.new(git: g, base: @base, head: "HEAD", diff: g.branch_diff(@base, head: "HEAD", working: false))
  end

  def test_lists_new_operations_only
    paths = sheet.endpoints.map { |e| [e.verb, e.path, e.change] }
    assert_includes paths, ["get", "/api/dfc/enterprises/{enterprise_id}/sale_sessions", :new]
    assert_includes paths, ["post", "/api/v1/customers", :new]
    refute(paths.any? { |_, path, _| path == "/api/dfc/addresses/{id}" })
  end

  def test_undocumented_rswag_path_is_listed
    endpoint = sheet.endpoints.find { |e| e.path == "/api/dfc/new_thing" }
    assert_equal :undocumented, endpoint.change
    assert_match(/not in swagger: regenerate it/, sheet.markdown)
  end

  def test_curl_uses_the_family_header_and_placeholders
    md = sheet.markdown
    assert_includes md, %(-H "X-Api-Token: $OFN_API_TOKEN")
    assert_includes md, %("$OFN_URL/api/dfc/enterprises/ENTERPRISE_ID/sale_sessions")
    assert_includes md, "Documented authentication: `oidc_token`"
  end

  def test_post_shows_body_and_content_type
    md = sheet.markdown
    assert_includes md, "-X POST"
    assert_includes md, %(--data @body.json)
    assert_includes md, %("email": "a@b.c")
  end

  def test_expected_responses_and_example
    md = sheet.markdown
    assert_includes md, "- **401** unauthorized: try without the token header."
    assert_includes md, %("@type": "dfc-b:SaleSession")
  end

  def test_auth_header_is_confirmed_in_head_code
    md = sheet.markdown
    assert_match(/DFC API: header `X-Api-Token: \$OFN_API_TOKEN` \(read by/, md)
    assert_match(/API v1: header `X-Api-Token: \$OFN_API_TOKEN` \(\*\*could not confirm\*\*/, md)
  end

  def test_no_api_change_gives_no_sheet
    g = OfnReview::Git.new(@repo)
    head = git("rev-parse", "HEAD").strip
    empty = OfnReview::ApiSheet.new(git: g, base: head, head: "HEAD", diff: g.branch_diff(head, head: "HEAD", working: false))
    assert_nil empty.markdown
  end

  V0_DOC = <<~YAML
    servers:
      - url: /api/v0
    paths:
      /orders:
        get:
          summary: list orders
          responses:
            '200':
              description: success
      /products:
        post:
          summary: create product
          requestBody:
            required: true
            content:
              application/json:
                schema:
                  type: object
          responses:
            '201':
              description: created
  YAML

  V0_SPEC_BASE = <<~RUBY
    RSpec.describe "Orders" do
      path '/api/v0/orders' do
        get('list orders') do
          response(200, 'success') do
            run_test!
          end
        end
      end
    end
  RUBY

  # A v0 PR: changes an example under an unchanged operation, adds a documented
  # POST, and does not regenerate swagger for the GET.
  def v0_sheet(head: "HEAD")
    FileUtils.rm_rf(@repo) # replaces the repo built by setup
    @repo = Dir.mktmpdir
    git("init", "-q", "-b", "main")
    write("swagger/v0.yaml", V0_DOC.sub(/  \/products:.*\z/m, ""))
    write("spec/requests/api/orders_spec.rb", V0_SPEC_BASE)
    write("app/controllers/api/v0/base_controller.rb", 'request.headers["X-Spree-Token"]')
    commit("base")
    base = git("rev-parse", "HEAD").strip
    write("swagger/v0.yaml", V0_DOC)
    write("spec/requests/api/orders_spec.rb",
          V0_SPEC_BASE.sub("run_test!", "run_test! do\n          expect(json_response.size).to eq 2\n        end"))
    commit("head") if head
    g = OfnReview::Git.new(@repo)
    OfnReview::ApiSheet.new(git: g, base: base, head: head,
                            diff: g.branch_diff(base, head: "HEAD", working: head.nil?))
  end

  def test_v0_paths_get_the_server_prefix
    sheet = v0_sheet
    md = sheet.markdown
    assert_includes md, %("$OFN_URL/api/v0/products")
    assert_includes md, %(X-Spree-Token: $OFN_API_TOKEN)
    refute_includes md, %("$OFN_URL/products")
    refute_match(/not in swagger/, md, "a documented v0 path must not be reported as missing from swagger")
  end

  def test_rswag_paren_verbs_are_matched_as_behaviour_changes
    endpoint = v0_sheet.endpoints.find { |e| e.path == "/api/v0/orders" }
    refute_nil endpoint, "the changed example under get('list orders') must be found"
    assert_equal ["get", :behaviour], [endpoint.verb, endpoint.change]
    assert_match(/behaviour changed, documentation unchanged/, v0_sheet.markdown)
  end

  def test_required_body_without_example_is_flagged
    assert_match(/needs a JSON body, and the specs document no example/, v0_sheet.markdown)
  end

  def test_working_tree_mode_reads_uncommitted_files
    sheet = v0_sheet(head: nil)
    assert(sheet.endpoints.any? { |e| e.path == "/api/v0/products" && e.change == :new })
  end

  def test_verb_from_a_previous_path_block_is_not_used
    lines = <<~RUBY.lines
      path "/api/dfc/a" do
        get "Show A" do
        end
      end
      path "/api/dfc/b" do
        parameter name: :id, in: :path
    RUBY
    assert_equal ["/api/dfc/b", nil], OfnReview::ApiSheet.enclosing_operation(lines, 6)
    assert_equal ["/api/dfc/a", "get"], OfnReview::ApiSheet.enclosing_operation(lines, 3)
  end

  def test_many_endpoints_are_summarised_in_a_table
    paths = (1..11).map { |i| %(  "/api/v1/things#{i}":\n    get:\n      summary: thing #{i}\n      responses:\n        '200':\n          description: ok\n) }
    write("swagger/v1.yaml", "paths:\n#{paths.join}")
    commit("many")
    g = OfnReview::Git.new(@repo)
    md = OfnReview::ApiSheet.new(git: g, base: @base, head: "HEAD",
                                 diff: g.branch_diff(@base, head: "HEAD", working: false)).markdown
    assert_equal OfnReview::ApiSheet::MAX_DETAILED, md.scan(/^```\ncurl/).size
    assert_match(/^### \d+ more endpoint\(s\)/, md)
  end

  def test_non_api_rswag_paths_are_skipped
    g = OfnReview::Git.new(@repo)
    write("spec/requests/other_spec.rb", 'path "/webhooks/thing" do')
    commit("other")
    sheet = OfnReview::ApiSheet.new(git: g, base: @base, head: "HEAD",
                                    diff: g.branch_diff(@base, head: "HEAD", working: false))
    refute(sheet.endpoints.any? { |e| e.path == "/webhooks/thing" })
  end

  private

  def git(*args)
    out, status = Open3.capture2e("git", "-c", "user.email=t@t", "-c", "user.name=t", *args, chdir: @repo)
    raise out unless status.success?

    out
  end

  def write(path, text)
    full = File.join(@repo, path)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, text)
  end

  def commit(message)
    git("add", "-A")
    git("commit", "-q", "-m", message)
  end
end
