# frozen_string_literal: true

module OfnReview
  module Checks
    # AP-004 / contributing-workflow: new strings go only in config/locales/en.yml.
    # Other locales are managed by Transifex and overwritten on release.
    class LocaleFile < Check
      describe id: "locale-file",
               summary: "Translation added outside config/locales/en.yml",
               source: "GOAT contributing-workflow.md; AGENTS.md pitfalls"

      KEY = /\A\s*([\w.-]+):/

      # Removing obsolete keys from every locale is accepted (e.g. #14912);
      # adding or changing translations outside en.yml is not.
      def call
        touched = diff.select { |f| f.path.match?(%r{config/locales/.+\.yml\z}) && !f.path.end_with?("/en.yml") }
          .select do |f|
            removed = f.removed.map { |l| l.text.strip }
            f.added.any? { |l| !removed.include?(l.text.strip) && !l.text.strip.empty? }
          end
        return [] if touched.empty?

        # One finding, not one per locale: a key restructure touches ~50 files.
        severity = touched.size > 3 ? :warn : :error
        names = touched.map { |f| File.basename(f.path, ".yml") }
        [finding(severity, "adds or changes translations in #{touched.size} non-English locale file(s) " \
                           "(#{names.first(6).join(', ')}#{names.size > 6 ? ', …' : ''})",
                 path: touched.first.path,
                 hint: "New keys go in config/locales/en.yml only; Transifex manages the other locales. " \
                       "Exception accepted by maintainers: carrying existing translations over when keys are " \
                       "restructured (e.g. #14912). Say so in the PR if that is the case.")]
      end
    end

    # AP-004: user-facing text in views must go through I18n.
    class HardcodedString < Check
      describe id: "hardcoded-string",
               summary: "Hardcoded user-facing text in a view",
               source: "GOAT antipatterns.md AP-004"

      HAML_TEXT = /\A\s*(%[\w.#-]+(\{[^}]*\})?|[.#][\w-]+(\{[^}]*\})?)\s+([A-Z][a-z]+(\s+\w+){1,})\s*\z/
      HAML_BARE = /\A\s*([A-Z][a-z]+(\s+[a-z]+){2,}[.!?]?)\s*\z/
      ERB_TEXT = />\s*([A-Z][a-z]+(\s+[a-z]+){2,}[.!?]?)\s*</

      def call
        added_lines(diff.select(&:view?)).filter_map do |file, line|
          text = line.text
          next if text.include?("t(") || text.include?("t('") || text.include?("I18n")

          matched = case file.ext
                    when ".haml" then text.match(HAML_TEXT)&.[](4) || text.match(HAML_BARE)&.[](1)
                    when ".erb" then text.match(ERB_TEXT)&.[](1)
                    end
          next unless matched

          finding(:warn, "hardcoded text \"#{matched.strip[0, 60]}\"", path: file.path, line: line.number,
                  hint: "Use t(\".key\") and add the key to config/locales/en.yml.")
        end
      end
    end
  end
end
