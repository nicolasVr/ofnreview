# frozen_string_literal: true

require "optparse"
require_relative "../prove"

module OfnReview
  module Commands
    # ofnreview prove: run the specs the branch adds or changes with and
    # without its fix, and report the examples that do not bite.
    class ProveCommand
      def self.call(argv, config)
        options = { format: :text, specs: [], keep: false }
        OptionParser.new do |o|
          o.banner = "Usage: ofnreview prove [options]"
          o.on("--base REF", "Fix all but REF (default #{config.base_ref})") { |v| options[:base] = v }
          o.on("--head REF", "Prove REF instead of the checkout HEAD") { |v| options[:head] = v }
          o.on("--spec FILE", "Only this spec file (repeatable)") { |v| options[:specs] << v }
          o.on("--keep", "Keep the worktrees and databases for inspection") { options[:keep] = true }
          o.on("--format FORMAT", %w[text markdown json], "text (default), markdown, json") do |v|
            options[:format] = v.to_sym
          end
        end.parse!(argv)

        Prove.new(config, **options).call
      end
    end
  end
end
