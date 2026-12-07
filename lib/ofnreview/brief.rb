# frozen_string_literal: true

require "json"
require_relative "check"
require_relative "api_sheet"

module OfnReview
  # The evidence pack: what a reviewer and a tester need, built from facts.
  #
  # It renders; it does not judge. Every section says whether its content was
  # measured by a tool, extracted from GitHub/git, or written by a person or a
  # model, so a single reviewer knows what to trust (and funders with no-AI
  # rules can see what a model produced).
  class Brief
    # Diff areas that call for a human decision or extra care, with the
    # question the pack asks. Matching is on file paths.
    RISK_AREAS = [
      [:permissions, %r{ability\.rb|permission|authoriz|/scopes?/|enterprise_relationship}i,
       "Permissions changed: who gains or loses access? (product decision, not a reviewer's)"],
      [:money, %r{payment|adjustment|/fees?/|enterprise_fee|tax|voucher|credit|stripe|paypal|invoice}i,
       "Money paths changed: amounts, rounding, refunds. Which payment states were tried?"],
      [:data, %r{\A(db/migrate|engines/[^/]+/db/migrate)/|db/schema\.rb},
       "Database changed: what happens to rows created before this PR?"],
      [:api, %r{app/controllers/api/|app/serializers/api/|engines/dfc_provider/|swagger/|webhook}i,
       "API/DFC behaviour changed: what changes for integrators? Docs updated?"],
      [:ui, %r{\Aapp/(views|components|webpacker)/|\.haml\z|\.erb\z|_controller\.js\z},
       "Visible UI changed: does the designer need to see it? (screenshots below)"],
      [:text, %r{config/locales/en\.yml\z},
       "New or changed wording: is it clear to shop managers and shoppers?"],
      [:jobs, %r{app/jobs/|sidekiq|app/mailers/}i,
       "Background jobs or emails changed: tested with a real queue or mail preview?"],
    ].freeze

    SAMPLE_ACCOUNTS = [
      ["Super admin", "manel.super.admin@example.org"],
      ["Producer (Fred's Farm)", "fred.farmer@example.org"],
      ["Producer shop (Freddy's Farm Shop)", "freddy.shop.farmer@example.org"],
      ["Hub (Fredo's Farm Hub)", "fredo.hub.farmer@example.org"],
      ["Shop (Mary's Online Shop)", "mary.retailer@example.org"],
      ["Private shop (Maryse's Private Shop)", "maryse.private@example.org"],
      ["Customer", "jane.customer@example.org"],
    ].freeze

    Input = Struct.new(:git, :config, :base, :head, :working, :pr, :issue, :prove, :compare, :scenarios,
                       :usage, :threads, keyword_init: true)

    def initialize(input)
      @in = input
      @diff = input.git.branch_diff(input.base, head: input.head, working: input.working)
      ctx = Check::Context.new(diff: @diff, git: input.git, config: input.config, pr_body: input.pr&.fetch("body", nil))
      require_relative "commands/check"
      @findings = Commands::CheckCommand.run_checks(ctx, fast: true) # a crashed check becomes a warning
    end

    attr_reader :findings, :diff

    def risk_areas
      RISK_AREAS.filter_map do |key, pattern, question|
        files = @diff.paths.grep(pattern)
        next if files.empty?

        { key: key, question: question, files: files }
      end
    end

    def toggles = Checks::FeatureToggles.toggles_in(@diff)

    # App files changed, and the evidence that covers each one.
    def coverage
      specs = @diff.select(&:spec?).map(&:path)
      biting = Array(@in.prove&.dig("specs")).select { |s| s["bites"].to_i.positive? }.map { |s| s["file"] }
      @diff.select { |f| f.app_code? && !f.deleted? && f.added.any? }.map do |file|
        matching = specs.select { |s| related?(file.path, s) }
        status = if matching.any? { |s| biting.include?(s) } then "spec bites (measured)"
                 elsif matching.any? then "spec changed (not proved)"
                 else "no dedicated spec"
                 end
        { path: file.path, lines: file.added.size, specs: matching, status: status }
      end
    end

    def markdown
      # Review material first, testing material last: testing is the last
      # step of the process, and testers can jump straight to the end.
      [header, evidence, coverage_section, questions, review_threads, provenance, ui_sheet, api_markdown]
        .compact.join("\n\n")
    end

    def api_markdown
      api_sheet&.markdown
    rescue StandardError => e
      "## How to test the API\n\n**Could not build the API sheet** (#{e.class}: #{e.message.lines.first&.strip}). " \
        "Report this to the ofnreview repo."
    end

    # Present when the PR changes documented API endpoints (or adds rswag paths).
    def api_sheet
      return @api_sheet if defined?(@api_sheet)

      sheet = ApiSheet.new(git: @in.git, base: @in.git.merge_base(@in.base, @in.head),
                           head: @in.working ? nil : @in.head, diff: @diff)
      @api_sheet = sheet.endpoints.empty? ? nil : sheet
    rescue StandardError
      @api_sheet = nil
    end

    # The browser-oriented sheet, unless the PR is API-only.
    def ui_sheet
      api_only = api_sheet && risk_areas.none? { |a| a[:key] == :ui } && Array(@in.scenarios).empty?
      api_only ? nil : test_sheet
    end

    private

    # A spec relates to a file when it is named after it (`variant.rb` →
    # `variant_spec.rb`, `foo_controller.rb` → `foo_controller_spec.rb` or
    # `foo_spec.rb`, `x.html.haml` → `x.html.haml_spec.rb`) or mirrors its path.
    def self.related?(app_path, spec_path)
      base = File.basename(app_path)
      stem = base.sub(/\.(rb|js)\z/, "")
      names = ["#{stem}_spec.rb", "#{stem.sub(/_controller\z/, '')}_spec.rb", "#{base}_spec.rb", "#{stem}_test.js"]
      return true if names.include?(File.basename(spec_path))

      mirrored = app_path.sub(%r{\A(engines/[^/]+/)?(app|lib)/}, "").sub(/\.rb\z/, "")
      spec_path.include?("/#{mirrored}_spec.rb")
    end

    def related?(app_path, spec_path) = self.class.related?(app_path, spec_path)

    def header
      head_sha = @in.git.git!("rev-parse", "--short", @in.head).strip
      base_sha = @in.git.git!("rev-parse", "--short", @in.git.merge_base(@in.base, @in.head)).strip
      title = if @in.pr then "PR ##{@in.pr['number']}: #{@in.pr['title']}"
              elsif @in.working then "branch #{@in.git.branch}"
              else @in.head
              end
      lines = ["# Evidence pack: #{title}", "",
               "Base `#{base_sha}` (#{@in.base}) → head `#{head_sha}`#{uncommitted_note}. " \
               "#{@diff.files.size} file(s) changed."]
      lines << "Issue: ##{@in.issue['number']} #{@in.issue['title']}" if @in.issue
      areas = risk_areas.map { |a| a[:key] }
      lines << "Areas touched: #{areas.empty? ? 'none flagged' : areas.join(', ')}."
      lines.join("\n")
    end

    # Written for non-developer testers (instance teams): no code, no diff.
    def test_sheet
      lines = ["## How to test", "",
               "_For testers. Written from the issue and the scenario; check it against the issue._", ""]
      lines << "**What this changes:** #{@in.issue ? @in.issue['title'] : '(describe in one sentence)'}"
      criteria = acceptance_criteria
      if criteria
        lines << "" << "**What the issue asks for** (from ##{@in.issue['number']}):" << "" << criteria
      end
      lines << "" << "**Before you start**" << ""
      if toggles.any?
        toggles.each_key do |name|
          lines << "- Turn on the feature `#{name}`: Admin → `/admin/feature-toggle/features` → `#{name}` → " \
                   "enable for everyone, or for one user with actor `Spree::User;<user id>`, or one enterprise " \
                   "with `Enterprise;<id>`. Turn it off afterwards on shared staging."
        end
      else
        lines << "- No feature toggle needed."
      end
      lines << "- Staging: use a server that runs this PR (label `pr-staged-*`). Check the deployed commit is `#{short_head}`."
      lines << "- Local with sample data (`bin/rake ofn:sample_data`): accounts below, password `ofn123`."
      lines << "" << accounts_table
      lines << "" << "**Steps**" << ""
      steps = scenario_steps
      lines.concat(steps.empty? ? ["1. (no scenario yet: `ofnreview scenario` renders the steps here)"] : steps)
      lines << "" << "**If something looks wrong**: note the page URL and time, take a screenshot, and check whether " \
                     "it also happens on production. If it does, it is probably not caused by this PR."
      lines.join("\n")
    end

    def short_head = @in.git.git!("rev-parse", "--short", @in.head).strip

    def uncommitted_note
      return "" unless @in.working

      dirty = @in.git.dirty_files
      dirty.empty? ? "" : " + #{dirty.size} uncommitted file(s) (#{dirty.first(3).join(', ')}#{dirty.size > 3 ? ', …' : ''})"
    end

    def accounts_table
      rows = SAMPLE_ACCOUNTS.map { |role, email| "| #{role} | `#{email}` |" }
      (["| Role | Sample-data login |", "|---|---|"] + rows).join("\n")
    end

    # "Acceptance Criteria", "Steps to Reproduce", "Expected Behaviour" sections of the issue.
    def acceptance_criteria
      body = @in.issue&.fetch("body", nil).to_s
      return nil if body.strip.empty?

      sections = body.scan(/^#+\s*(Acceptance Criteria[^\n]*|Steps to Reproduce[^\n]*|Expected Behaviou?r[^\n]*)\n(.*?)(?=^#+\s|\z)/mi)
      return nil if sections.empty?

      sections.map { |title, text| "_#{title.strip}_\n\n#{text.strip.gsub(/<!--.*?-->/m, '').strip}" }.join("\n\n")
    end

    # Steps and expected results from scenario outlines (title, steps, verifies).
    def scenario_steps
      Array(@in.scenarios).flat_map do |sc|
        lines = ["_Scenario: #{sc[:title]}_#{sc[:login] ? " (log in as #{sc[:login]})" : ''}"]
        n = 0
        Array(sc[:events]).each do |ev|
          n += 1
          lines << if ev[:type] == :verify then "#{n}. **Check:** #{ev[:title]}"
                   else "#{n}. #{ev[:title]}"
                   end
        end
        lines << ""
      end
    end

    def evidence
      lines = ["## Evidence", ""]
      lines << check_summary
      lines << "" << prove_summary
      lines << "" << compare_summary
      lines.join("\n")
    end

    def check_summary
      shown = @findings.reject { |f| f.check == "feature-toggle" }
      return "**Pre-flight checks** (measured): nothing to report." if shown.empty?

      report = Report.new(shown, title: "Pre-flight checks (measured)")
      report.markdown.sub(/\A### /, "**").sub("(measured)\n", "(measured)**\n")
    end

    def prove_summary
      p = @in.prove
      return "**Do the new specs bite?** not run (`ofnreview prove`)." unless p

      totals = p["totals"] || {}
      lines = ["**Do the new specs bite?** (measured, specs run with and without the fix)", ""]
      pack_head = @in.git.git!("rev-parse", @in.head).strip
      if @in.working && !@in.git.dirty_files.empty?
        lines << "_Uncommitted changes are not proved: `prove` runs on commits._" << ""
      end
      if p["head"] && p["head"] != pack_head
        lines << "**Warning: these results are for `#{p['head'][0, 10]}`, this pack is for `#{pack_head[0, 10]}`.** " \
                 "Rerun `ofnreview prove` on the current head before trusting them." << ""
      end
      lines << "Bites: #{totals['bites'].to_i}, passes without the fix: #{totals['no_bite'].to_i}, " \
               "broken: #{totals['broken'].to_i}, unchanged: #{totals['unchanged'].to_i}."
      examples = Array(p["examples"])
      examples.select { |e| %w[no-bite broken].include?(e["status"]) }.each do |e|
        lines << "- #{e['status']}: `#{e['location']}` #{e['description']}"
      end
      other = { "environment" => "could not run on this machine", "pre-existing" => "fails without the PR too",
                "accepted" => "passes without the fix, accepted by the author as a guard" }
      notes = other.filter_map do |status, meaning|
        n = examples.count { |e| e["status"] == status }
        "#{n} #{meaning}" if n.positive?
      end
      flaky = examples.count { |e| e["flaky"] }
      notes << "#{flaky} passed only on rerun" if flaky.positive?
      unless notes.empty?
        lines << "" << "Not counted against the PR: #{notes.join('; ')}. Check them:"
        examples.select { |e| %w[environment pre-existing accepted].include?(e["status"]) || e["flaky"] }.each do |e|
          label = e["flaky"] && !%w[environment pre-existing accepted].include?(e["status"]) ? "passed on rerun" : e["status"]
          lines << "- #{label}: `#{e['location']}` #{e['description']}"
        end
      end
      lines.join("\n")
    end

    def compare_summary
      dir = @in.compare
      return "**Scenarios on base and head:** not run (`ofnreview scenario compare`)." unless dir

      md = File.join(dir, "compare.md")
      return "**Scenarios on base and head:** #{dir} has no compare.md." unless File.exist?(md)

      "**Scenarios on base and head** (measured; screenshots in `#{dir}`)\n\n" +
        File.read(md).sub(/\A#.*\n/, "").strip
    end

    def coverage_section
      rows = coverage
      return nil if rows.empty?

      lines = ["## Changed code and its evidence", "", "| File | Lines added | Evidence |", "|---|---|---|"]
      rows.each { |r| lines << "| `#{r[:path]}` | #{r[:lines]} | #{r[:status]}#{r[:specs].any? ? " (#{r[:specs].map { |s| File.basename(s) }.join(', ')})" : ''} |" }
      uncovered = rows.count { |r| r[:status] == "no dedicated spec" }
      lines << "" << "#{uncovered} file(s) without a dedicated spec (maybe covered indirectly): read those first." if uncovered.positive?
      lines.join("\n")
    end

    def questions
      areas = risk_areas
      return nil if areas.empty?

      lines = ["## Questions for people, not tools", "",
               "_The tool flags these from file paths. It does not answer them._", ""]
      areas.each do |a|
        sample = a[:files].first(3).map { |f| "`#{f}`" }.join(", ")
        more = a[:files].size > 3 ? " and #{a[:files].size - 3} more" : ""
        lines << "- #{a[:question]} (#{sample}#{more})"
      end
      lines.join("\n")
    end

    def review_threads
      threads = @in.threads
      return nil if threads.nil?
      return "## Review threads\n\nNo unresolved review threads." if threads.empty?

      lines = ["## Unresolved review threads (from GitHub)", ""]
      threads.each { |t| lines << "- `#{t[:path]}#{t[:line] ? ":#{t[:line]}" : ''}` #{t[:author]}: #{t[:body]}" }
      lines.join("\n")
    end

    def provenance
      lines = ["## Where this comes from", ""]
      lines << "- From the PR's swagger documents and OFN's code: the API test sheet." if api_sheet
      lines << "- Measured by tools: pre-flight checks#{@in.prove ? ', spec bites' : ''}#{@in.compare ? ', scenario runs' : ''}."
      sources = ["diff"]
      sources << "issue ##{@in.issue['number']}" if @in.issue
      sources << "PR body" if @in.pr
      sources << "review threads" if @in.threads
      lines << "- From GitHub and git: #{sources.join(', ')}."
      lines << "- Written by a person or a model: scenarios (steps and expectations), any prose added to this pack."
      if @in.usage
        u = @in.usage
        lines << "- LLM use recorded for this PR: #{u['total_tokens']} tokens, $#{format('%.2f', u['cost'].to_f)}."
      end
      lines.join("\n")
    end
  end
end
