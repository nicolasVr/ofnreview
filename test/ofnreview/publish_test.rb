# frozen_string_literal: true

require_relative "../test_helper"
require "ofnreview/publish"

class PublishTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("ofnreview-publish-test")
    FileUtils.mkdir_p(File.join(@dir, "shots"))
    %w[before.png after.png].each { |name| File.write(File.join(@dir, "shots", name), "png") }
  end

  def teardown = FileUtils.rm_rf(@dir)

  def pack(body)
    "# Evidence pack: PR #1\n\nBase `1111111111` (upstream/master) → head `abcdef0123`. 2 file(s) changed.\n\n#{body}"
  end

  def test_lists_each_local_image_once_prefixed_with_the_head_commit
    publish = OfnReview::Publish.new(pack("![](shots/before.png) ![](shots/after.png) ![x](shots/before.png)"), dir: @dir)

    assert_equal %w[abcdef0123-before.png abcdef0123-after.png], publish.images.map(&:name)
  end

  def test_leaves_remote_images_alone
    publish = OfnReview::Publish.new(pack("![](https://example.org/a.png)"), dir: @dir)

    assert_empty publish.images
  end

  def test_a_missing_image_is_an_error
    publish = OfnReview::Publish.new(pack("![](shots/gone.png)"), dir: @dir)

    error = assert_raises(OfnReview::Error) { publish.images }
    assert_match "shots/gone.png", error.message
  end

  def test_rewrites_links_to_raw_gist_urls_and_says_where_the_pack_comes_from
    publish = OfnReview::Publish.new(pack("| a | ![](shots/before.png) |"), dir: @dir)

    text = publish.rewrite(owner: "someone", gist_id: "g1", images: publish.images)

    assert_includes text, "![](https://gist.githubusercontent.com/someone/g1/raw/abcdef0123-before.png)"
    refute_includes text, "](shots/"
    assert text.start_with?("_Evidence pack generated with [ofnreview]")
    assert_includes text.lines.first, "commit `abcdef0123`"
    assert_includes text.lines.first, "https://gist.github.com/g1"
  end

  def test_finds_lines_that_show_paths_of_this_machine
    body = "screenshots in `/home/someone/ofnreview/work/runs/x`\nnothing here\n"
    publish = OfnReview::Publish.new(pack(body), dir: @dir)

    lines = publish.local_paths("/home/someone/ofnreview/work")

    assert_equal 1, lines.size
    assert_match "work/runs/x", lines.first.last
  end

  def test_without_a_head_commit_names_are_not_prefixed
    publish = OfnReview::Publish.new("![](shots/before.png)", dir: @dir)

    assert_equal %w[before.png], publish.images.map(&:name)
  end
end
