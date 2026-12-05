# frozen_string_literal: true

# ofnreview: tools that let an Open Food Network PR carry its own evidence.
#
# The command-line tool uses only Ruby's standard library. Code that must run
# inside the OFN app goes through OFN's own bundle (`bin/rails runner`,
# `bundle exec rspec`), so ofnreview never adds a gem to anyone's machine.
module OfnReview
  VERSION = "0.1.0"
  ROOT = File.expand_path("..", __dir__)

  class Error < StandardError; end
end

require_relative "ofnreview/config"
require_relative "ofnreview/shell"
require_relative "ofnreview/finding"
require_relative "ofnreview/diff"
require_relative "ofnreview/git"
