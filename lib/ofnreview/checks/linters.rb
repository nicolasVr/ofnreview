# frozen_string_literal: true

require "json"

module OfnReview
  module Checks
    # rubocop and haml-lint on changed files, using OFN's own bundle and config.
    # Slow-ish (a few seconds); skipped with `check --fast`.
    class Linters < Check
      describe id: "lint",
               summary: "rubocop / haml-lint offences on changed files",
               source: "OFN .github/workflows/linters.yml (reviewdog); GOAT AGENTS.md pitfall 7"

      class << self
        attr_accessor :enabled
      end
      self.enabled = true

      def call
        return [] unless self.class.enabled

        files = diff.files.reject(&:deleted?).map(&:path).select { |p| File.exist?(File.join(git.dir, p)) }
        rubocop(files.select { |p| p.end_with?(".rb", ".rake") || File.basename(p).match?(/\A(Gemfile|Rakefile)\z/) }) +
          haml_lint(files.select { |p| p.end_with?(".haml") })
      end

      private

      def rubocop(files)
        return [] if files.empty?

        result = Shell.run("bundle", "exec", "rubocop", "--format", "json", "--force-exclusion", *files, chdir: git.dir)
        data = JSON.parse(result.stdout)
        changed = changed_lines
        data["files"].flat_map do |file|
          file["offenses"].filter_map do |o|
            line = o.dig("location", "start_line")
            next unless changed[file["path"]]&.include?(line) || o["severity"] == "fatal"

            severity = %w[error fatal].include?(o["severity"]) ? :error : :warn
            finding(severity, "#{o['cop_name']}: #{o['message']}", path: file["path"], line: line)
          end
        end
      rescue JSON::ParserError
        [finding(:warn, "rubocop did not run: #{result.stderr.lines.first.to_s.strip}")]
      end

      def haml_lint(files)
        return [] if files.empty?

        result = Shell.run("bundle", "exec", "haml-lint", "--reporter", "json", *files, chdir: git.dir)
        data = JSON.parse(result.stdout)
        changed = changed_lines
        data["files"].flat_map do |file|
          file["offenses"].filter_map do |o|
            line = o.dig("location", "line")
            next unless changed[file["path"]]&.include?(line)

            finding(:warn, "#{o['linter_name']}: #{o['message']}", path: file["path"], line: line)
          end
        end
      rescue JSON::ParserError
        [finding(:warn, "haml-lint did not run: #{result.stderr.lines.first.to_s.strip}")]
      end

      # Only report offences on lines this branch touched: the rest is not the author's.
      def changed_lines
        @changed_lines ||= diff.files.to_h { |f| [f.path, f.added.map(&:number)] }
      end
    end
  end
end
