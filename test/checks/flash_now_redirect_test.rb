# frozen_string_literal: true

require_relative "../test_helper"

class FlashNowRedirectTest < OfnReviewTest
  CONTROLLER_PATH = "app/controllers/admin/products_controller.rb"

  def controller(flash_line, following: "redirect_to admin_products_path")
    <<~RUBY
      class Admin::ProductsController < Admin::BaseController
        def create
          #{flash_line}
          #{following}
        end
      end
    RUBY
  end

  def diff_with_flash_now(line: '      flash.now[:error] = "nope"', at: 3)
    diff_from(modified_file(CONTROLLER_PATH, hunk(at: at, added: [line])))
  end

  def test_flash_now_followed_by_redirect_warns
    dir = tmpdir
    write_file(dir, CONTROLLER_PATH, controller('flash.now[:error] = "nope"'))

    findings = run_check(OfnReview::Checks::FlashNowRedirect, diff_with_flash_now, dir: dir)

    assert_equal 1, findings.size
    assert_equal :warn, findings.first.severity
    assert_equal 3, findings.first.line
    assert_includes findings.first.message, "flash.now before redirect_to"
  end

  def test_flash_now_followed_by_render_is_fine
    dir = tmpdir
    write_file(dir, CONTROLLER_PATH, controller('flash.now[:error] = "nope"', following: "render :new"))

    assert_empty run_check(OfnReview::Checks::FlashNowRedirect, diff_with_flash_now, dir: dir)
  end

  def test_flash_without_now_is_fine
    dir = tmpdir
    write_file(dir, CONTROLLER_PATH, controller('flash[:error] = "nope"'))

    assert_empty run_check(OfnReview::Checks::FlashNowRedirect, diff_with_flash_now(line: '      flash[:error] = "nope"'),
                           dir: dir)
  end

  def test_a_controller_missing_from_the_checkout_is_ignored
    assert_empty run_check(OfnReview::Checks::FlashNowRedirect, diff_with_flash_now, dir: tmpdir)
  end

  def test_other_files_are_ignored
    dir = tmpdir
    write_file(dir, "app/models/product.rb", controller('flash.now[:error] = "nope"'))
    diff = diff_from(modified_file("app/models/product.rb", hunk(at: 3, added: ['flash.now[:error] = "nope"'])))

    assert_empty run_check(OfnReview::Checks::FlashNowRedirect, diff, dir: dir)
  end
end
