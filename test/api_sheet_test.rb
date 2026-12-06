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
