# frozen_string_literal: true

module OfnReview
  module Checks
    # review-checklist: no debugging code left in.
    class DebugStatement < Check
      describe id: "debug-statement",
               summary: "Debugging code left in",
               source: "GOAT review-checklist.md (Before opening a PR)"

      PATTERNS = {
        ".rb" => /\b(binding\.(pry|irb)|byebug|debugger)\b|\bputs\s|\bpp\s/,
        ".rake" => /\b(binding\.(pry|irb)|byebug|debugger)\b/,
        ".js" => /\b(console\.(log|debug)|debugger)\b/,
        ".haml" => /\b(binding\.(pry|irb)|byebug|debugger)\b/,
        ".erb" => /\b(binding\.(pry|irb)|byebug|debugger)\b/,
      }.freeze

      def call
        added_lines(diff.files).filter_map do |file, line|
          pattern = PATTERNS[file.ext]
          next unless pattern && line.text.match?(pattern)
          next if file.ext == ".rb" && line.text.match?(/\b(puts|pp)\s/) && !file.app_code?

          finding(:error, "debugging code: `#{line.text.strip[0, 80]}`", path: file.path, line: line.number)
        end
      end
    end

    # AP-001: OFN owns app/models/spree; edit the file, do not decorate it.
    class SpreeDecorator < Check
      describe id: "spree-decorator",
               summary: "Decorator, class_eval or prepend used on a Spree model",
               source: "GOAT antipatterns.md AP-001"

      def call
        findings = diff.select { |f| f.added? && f.path.end_with?("_decorator.rb") }.map do |f|
          finding(:error, "new decorator file", path: f.path,
                  hint: "Edit app/models/spree/*.rb directly: OFN owns those files.")
        end
        added_lines(diff.select(&:ruby?)).each do |file, line|
          next unless line.text.match?(/Spree::\w+\.(class_eval|prepend|include)\b/)

          findings << finding(:error, "monkey-patching a Spree class", path: file.path, line: line.number)
        end
        findings
      end
    end

    # Rescuing Exception hides real errors.
    class RescueException < Check
      describe id: "rescue-exception",
               summary: "`rescue Exception`",
               source: "GOAT review-checklist.md (Ruby / Rails patterns)"

      def call
        added_lines(diff.select(&:ruby?)).filter_map do |file, line|
          next unless line.text.match?(/rescue\s+(::)?Exception\b/)

          finding(:warn, "rescues Exception; rescue a specific error class", path: file.path, line: line.number)
        end
      end
    end

    # Silencing a cop needs a discussion with maintainers first.
    class RubocopDisable < Check
      describe id: "rubocop-disable",
               summary: "New rubocop:disable comment",
               source: "GOAT-NOTES (core review on PR #14866)"

      def call
        diff.files.flat_map do |file|
          file.added.filter_map do |line|
            cops = line.text[/rubocop:disable\s+([\w\/, ]+)/, 1]
            next unless cops

            finding(:warn, "silences #{cops.strip}", path: file.path, line: line.number,
                    hint: "Maintainers accept it rarely and want to be asked first: the cop often flags a design problem.")
          end
        end
      end
    end

    # Raw SQL built with interpolation.
    class SqlInterpolation < Check
      describe id: "sql-interpolation",
               summary: "SQL string built with interpolation",
               source: "GOAT review-checklist.md (Security)"

      def call
        added_lines(diff.select { |f| f.ruby? && f.app_code? }).filter_map do |file, line|
          next unless line.text.match?(/\.(where|order|joins|select|having|find_by_sql|execute)\(\s*"[^"]*#\{/)

          finding(:warn, "interpolated SQL; use bind parameters", path: file.path, line: line.number)
        end
      end
    end
  end
end
