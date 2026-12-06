# frozen_string_literal: true

require_relative "../test_helper"
require "ofnreview/shell"

class ShellTest < Minitest::Test
  # rbenv exports RBENV_DIR when it starts ofnreview; a child process that
  # keeps it reads .ruby-version from there instead of its own directory.
  def test_children_do_not_inherit_the_version_file_directory
    with_env("RBENV_DIR" => "/somewhere/else", "NODENV_DIR" => "/somewhere/else") do
      # `env`, not `ruby`: an rbenv shim would set RBENV_DIR again, to its own directory.
      result = OfnReview::Shell.run("env")

      refute_match %r{^(?:RBENV|NODENV)_DIR=/somewhere/else$}, result.out
    end
  end

  private

  def with_env(values)
    saved = values.keys.to_h { |key| [key, ENV.fetch(key, nil)] }
    values.each { |key, value| ENV[key] = value }
    yield
  ensure
    saved.each { |key, value| ENV[key] = value }
  end
end
