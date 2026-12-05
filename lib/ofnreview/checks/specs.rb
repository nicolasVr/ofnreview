# frozen_string_literal: true

module OfnReview
  module Checks
    # AP-006: changed behaviour needs specs.
    class MissingSpecs < Check
      describe id: "missing-specs",
               summary: "Application code changed but no spec changed",
               source: "GOAT antipatterns.md AP-006; most frequent review request"

      def call
        code = diff.select { |f| f.app_code? && !f.deleted? && (f.ruby? || f.ext == ".js") && f.added.any? }
        specs = diff.select(&:spec?)
        return [] if code.empty? || specs.any?

        [finding(:warn, "#{code.size} application file(s) changed, no spec added or changed",
                 path: code.first.path,
                 hint: "Add a spec that fails without the change. `ofnreview prove` checks that it does.")]
      end
    end

    # Spec-file pitfalls that silently break the suite.
    class SpecPitfalls < Check
      describe id: "spec-pitfall",
               summary: "Spec pattern that leaks state or silently disables tests",
               source: "GOAT AGENTS.md pitfall 6; GOAT-NOTES (group-level pending)"

      def call
        findings = []
        diff.select(&:spec?).each do |file|
          file.added.each do |line|
            text = line.text
            if text.match?(/\A[A-Z][A-Z0-9_]*\s*=/)
              findings << finding(:error, "top-level constant in a spec file leaks across the suite",
                                  path: file.path, line: line.number, hint: "Use let or a local variable.")
            end
            if text.match?(/\A\s*pending\s+["'].*["']\s+do\s*\z/)
              findings << finding(:warn, "`pending \"...\" do` at group level skips the whole block",
                                  path: file.path, line: line.number,
                                  hint: "Use pending inside a single example, with the reason.")
            end
            if text.match?(/\A\s*(fit|fdescribe|fcontext|focus)\b/) || text.match?(/\b(focus|fit):\s*true\b/)
              findings << finding(:error, "focused spec left in", path: file.path, line: line.number)
            end
          end
        end
        findings
      end
    end

    # flash.now is lost on redirect; the message never appears.
    class FlashNowRedirect < Check
      describe id: "flash-now-redirect",
               summary: "flash.now followed by redirect_to",
               source: "GOAT-NOTES (flash.now then redirect)"

      def call
        diff.select { |f| f.path.match?(%r{app/controllers/.+\.rb\z}) }.flat_map do |file|
          full = File.join(git.dir, file.path)
          next [] unless File.exist?(full)

          lines = File.readlines(full)
          file.added.select { |l| l.text.include?("flash.now") }.filter_map do |line|
            following = lines[line.number, 4].to_a.join
            next unless following.match?(/\bredirect_to\b/)

            finding(:warn, "flash.now before redirect_to: the message is discarded", path: file.path,
                    line: line.number, hint: "Use flash[...] when redirecting.")
          end
        end
      end
    end
  end
end
