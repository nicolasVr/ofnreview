# frozen_string_literal: true

module OfnReview
  module Checks
    # Feature toggles a tester must turn on, found in the diff.
    #
    # Testers and instance managers repeatedly lost time not knowing which
    # flipper key to enable, or the `Spree::User;<id>` actor syntax (tester
    # feedback, 2026). The evidence pack must say how to turn it on.
    class FeatureToggles < Check
      describe id: "feature-toggle",
               summary: "Code behind a feature toggle: the test sheet must say how to enable it",
               source: "Recurring tester questions about enabling toggles, 2026"

      TOGGLE_FILE = "lib/open_food_network/feature_toggle.rb"
      USE = /FeatureToggle\.(?:enabled|disabled)\?\(\s*[:"']([\w-]+)|feature:\s*:([\w-]+)|Flipper\.(?:enable|disable|enabled\?)\(\s*[:"']([\w-]+)/

      def self.toggles_in(diff)
        names = {}
        diff.files.each do |file|
          if file.path == TOGGLE_FILE
            file.added.each { |l| names[Regexp.last_match(1)] ||= [file.path, l.number] if l.text =~ /\A\s*"([\w-]+)" => / }
          end
          next if file.spec?

          file.added.each do |line|
            next unless (m = line.text.match(USE))

            names[m.captures.compact.first] ||= [file.path, line.number]
          end
        end
        names
      end

      def call
        self.class.toggles_in(diff).map do |name, (path, line)|
          finding(:info, "behind feature toggle `#{name}`", path: path, line: line,
                  hint: "Testers enable it at /admin/feature-toggle/features (for one user: actor " \
                        "`Spree::User;<id>`; for an enterprise: `Enterprise;<id>`). Say which in the test sheet, " \
                        "and tick \"Feature toggled\" in the PR template.")
        end
      end
    end

    # Public API surface changed: docs and tests must follow.
    class ApiSurface < Check
      describe id: "api-surface",
               summary: "API or DFC behaviour changed",
               source: "Integrator feedback on API/DFC changes, 2026; GOAT antipatterns.md AP-008"

      # A partial rswag run deletes whole endpoint sections (AP-008), not a few lines.
      SWAGGER_NET_DELETIONS = 15

      # rswag DSL lines that change the generated swagger documents.
      RSWAG_DOC = /\A\s*(path|response|parameter|schema|consumes|produces|security|request_body_example)\s*[\s("':]/

      API_CODE = %r{\A(app/controllers/api/|app/serializers/api/|engines/dfc_provider/app/|app/controllers/api|app/webhooks|app/services/.*webhook)}

      def call
        api_files = diff.select { |f| f.path.match?(API_CODE) && !f.spec? }
        return [] if api_files.empty?

        findings = [finding(:info, "API/DFC code changed in #{api_files.size} file(s)",
                            path: api_files.first.path,
                            hint: "Integrators test against staging and production; say what changes for them " \
                                  "in the PR (\"API changes\" release category).")]
        swagger = diff.select { |f| f.path.start_with?("swagger/") }
        doc_change = diff.select { |f| f.spec? && f.path.include?("spec/requests/") }
          .flat_map(&:added).find { |l| l.text.match?(RSWAG_DOC) }
        if swagger.empty? && doc_change
          findings << finding(:warn, "rswag documentation blocks changed but no swagger/*.yaml regenerated",
                              hint: "If the documented shape changed, run the full rswag request specs " \
                                    "(script/rswag) and commit swagger/ too.")
        end
        swagger.each do |file|
          next unless file.removed.size - file.added.size >= SWAGGER_NET_DELETIONS

          findings << finding(:warn, "#{file.path}: net deletions (#{file.added.size}+ / #{file.removed.size}-)",
                              path: file.path,
                              hint: "Regenerating swagger from a partial spec run deletes documented endpoints " \
                                    "(AP-008). Regenerate from the full API spec set.")
        end
        findings
      end
    end
  end
end
