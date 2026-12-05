# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "tmpdir"
require "ofnreview"
require "ofnreview/check"

# Builders for `git diff --unified=0` output, so a test reads as the change it
# describes rather than as raw diff syntax.
module DiffFixtures
  module_function

  # A new file: every line is added.
  def added_file(path, lines)
    [
      "diff --git a/#{path} b/#{path}",
      "new file mode 100644",
      "index 0000000..1111111",
      "--- /dev/null",
      "+++ b/#{path}",
      "@@ -0,0 +1,#{lines.size} @@",
      *lines.map { |line| "+#{line}" },
    ].join("\n") + "\n"
  end

  # A deleted file; `at:` is the first line number in the old file.
  def deleted_file(path, lines, at: 1)
    [
      "diff --git a/#{path} b/#{path}",
      "deleted file mode 100644",
      "index 1111111..0000000",
      "--- a/#{path}",
      "+++ /dev/null",
      "@@ -#{at},#{lines.size} +0,0 @@",
      *lines.map { |line| "-#{line}" },
    ].join("\n") + "\n"
  end

  # A file renamed without content change.
  def renamed_file(from, to)
    [
      "diff --git a/#{from} b/#{to}",
      "similarity index 100%",
      "rename from #{from}",
      "rename to #{to}",
    ].join("\n") + "\n"
  end

  # One hunk of a modified file. `at:` numbers its lines in the old file,
  # `new_at:` in the new one (same number unless a line count changed above).
  def hunk(at:, removed: [], added: [], new_at: at)
    { at: at, new_at: new_at, removed: removed, added: added }
  end

  # A modified file made of the given hunks (see #hunk).
  def modified_file(path, *hunks)
    header = [
      "diff --git a/#{path} b/#{path}",
      "index 1111111..2222222 100644",
      "--- a/#{path}",
      "+++ b/#{path}",
    ]
    (header + hunks.flat_map { |h| hunk_lines(h) }).join("\n") + "\n"
  end

  def hunk_lines(hunk)
    [
      "@@ -#{hunk[:at]},#{hunk[:removed].size} +#{hunk[:new_at]},#{hunk[:added].size} @@",
      *hunk[:removed].map { |line| "-#{line}" },
      *hunk[:added].map { |line| "+#{line}" },
    ]
  end
end

# Base class: diff builders, a temp directory per test, and a way to run one
# check on a diff without a git repository, an OFN checkout or the network.
class OfnReviewTest < Minitest::Test
  include DiffFixtures

  def diff_from(text)
    OfnReview::Diff.parse(text)
  end

  # `dir` is the checkout stand-in a check may read files from.
  def run_check(klass, diff, pr_body: nil, dir: nil)
    dir ||= tmpdir
    context = OfnReview::Check::Context.new(diff: diff, git: OfnReview::Git.new(dir),
                                            config: OfnReview::Config.new({}), pr_body: pr_body)
    klass.new(context).call
  end

  def tmpdir
    (@tmpdirs ||= []) << Dir.mktmpdir("ofnreview-test-")
    @tmpdirs.last
  end

  def write_file(dir, path, content)
    full = File.join(dir, path)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, content)
    full
  end

  def after_teardown
    super
    Array(@tmpdirs).each { |dir| FileUtils.remove_entry(dir) }
    @tmpdirs = []
  end
end
