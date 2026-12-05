# frozen_string_literal: true

module OfnReview
  module Checks
    # PR description consistency with the template and the diff.
    # Runs only when a PR body is given (--pr N or --body FILE).
    class PrDescription < Check
      describe id: "pr-description",
               summary: "PR body incomplete or inconsistent with the diff",
               source: "OFN .github/PULL_REQUEST_TEMPLATE.md; our review notes on #15055"

      CATEGORIES = ["User facing changes", "API changes", "Technical changes only", "Feature toggled"].freeze

      def call
        body = @ctx.pr_body
        return [] unless body

        findings = []
        unless body.match?(/(Closes|Fixes|Resolves)\s+(#\d+|https:\/\/github\.com\/\S+\/issues\/\d+)/i)
          findings << finding(:warn, "no `Closes #<issue>` line")
        end

        ticked = CATEGORIES.select { |c| body.match?(/- \[x\]\s*#{Regexp.escape(c)}/i) }
        findings << finding(:warn, "no changelog category ticked") if ticked.empty?

        if FeatureToggles.toggles_in(diff).any? && !ticked.include?("Feature toggled")
          findings << finding(:warn, "diff uses a feature toggle but \"Feature toggled\" is not ticked")
        end
        api = diff.files.any? { |f| f.path.match?(ApiSurface::API_CODE) && !f.spec? }
        if api && !ticked.include?("API changes")
          findings << finding(:info, "API/DFC code changed; consider ticking \"API changes\"")
        end

        test_section = body[/##\s*What should we test\?(.*?)(\n##\s|\z)/mi, 1].to_s
        if test_section.gsub(/<!--.*?-->/m, "").strip.sub("- Visit ... page.", "").strip.length < 20
          findings << finding(:warn, "\"What should we test?\" is empty or still the template text",
                              hint: "`ofnreview brief` drafts it.")
        end
        unless body.match?(/- \[[ x]\]\s*This PR includes code written by AI/i)
          findings << finding(:info, "AI checkbox missing from the body")
        end
        findings
      end
    end
  end
end
