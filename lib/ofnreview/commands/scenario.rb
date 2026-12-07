# frozen_string_literal: true

require "json"
require "optparse"

require_relative "../app/scenario_dsl"
require_relative "../scenario_compare"
require_relative "../scenario_runner"

module OfnReview
  module Commands
    # ofnreview scenario: run one scenario on one ref, list its steps, or run it
    # on base and head and compare the two.
    #
    # See docs/scenarios.md for the DSL and the evidence format.
    class ScenarioCommand
      def self.call(argv, config)
        subcommand = argv.shift
        case subcommand
        when nil, "-h", "--help", "help" then help
        when "run" then run(argv, config)
        when "list" then list(argv, config)
        when "compare" then compare(argv, config)
        else raise Error, "unknown scenario subcommand #{subcommand.inspect} (run, list, compare)"
        end
      end

      def self.help
        puts <<~HELP
          ofnreview scenario: a scenario is a short Ruby file: data, who is logged
          in, what a person does, what should be true. See docs/scenarios.md.

            ofnreview scenario run FILE [--ref REF] [--out DIR]
            ofnreview scenario compare FILE [--base REF] [--head REF] [--out DIR]
            ofnreview scenario list FILE
        HELP
        0
      end

      # Run the scenario on one ref and report the evidence it produced.
      def self.run(argv, config)
        options = {}
        OptionParser.new do |o|
          o.banner = "Usage: ofnreview scenario run FILE [--ref REF] [--out DIR]"
          o.on("--ref REF", "OFN ref to run on (default HEAD)") { |v| options[:ref] = v }
          o.on("--out DIR", "Where to write evidence.json and screenshots") { |v| options[:out] = v }
        end.parse!(argv)
        file = scenario_file(argv)
        ref = options[:ref] || "HEAD"
        check_ref(config, ref)

        out = File.expand_path(options[:out] || run_dir(config, file))
        result = ScenarioRunner.new(config, file: file, ref: ref, out: out).call
        return report_failure(result, ref) unless result.ok?

        puts "#{File.basename(file)} on #{ref} (#{result.sha})"
        result.scenarios.each { |scenario| print_scenario(scenario) }
        puts "", "Evidence: #{File.join(out, 'evidence.json')}"
        0
      end

      # Run the scenario on base and on head, then write compare.md and
      # compare.json. Exit status 1 when head regressed.
      def self.compare(argv, config)
        options = {}
        OptionParser.new do |o|
          o.banner = "Usage: ofnreview scenario compare FILE [--base REF] [--head REF] [--out DIR]"
          o.on("--base REF", "Ref to compare with (default: where head left #{config.base_ref})") { |v| options[:base] = v }
          o.on("--head REF", "Ref under review (default HEAD)") { |v| options[:head] = v }
          o.on("--out DIR", "Where to write base/, head/, compare.md and compare.json") { |v| options[:out] = v }
        end.parse!(argv)
        file = scenario_file(argv)
        head = options[:head] || "HEAD"
        check_ref(config, head)
        # Like `prove`: compare with the commit the branch left master from,
        # so the comparison shows the PR only, not what master gained since.
        base = options[:base] || Git.new(config.ofn_dir).merge_base(config.base_ref, head)
        check_ref(config, base)

        out = File.expand_path(options[:out] || run_dir(config, file))
        base_result = run_side(config, file: file, ref: base, out: File.join(out, "base"))
        return report_failure(base_result, base) unless base_result.ok?

        head_result = run_side(config, file: file, ref: head, out: File.join(out, "head"))
        return report_failure(head_result, head) unless head_result.ok?

        comparison = ScenarioCompare.new(base_result.evidence, head_result.evidence,
                                         base_dir: File.join(out, "base"), head_dir: File.join(out, "head"))
        File.write(File.join(out, "compare.md"), "#{comparison.markdown}\n")
        File.write(File.join(out, "compare.json"), "#{JSON.pretty_generate(comparison.call)}\n")
        puts comparison.markdown
        puts "", "Report: #{File.join(out, 'compare.md')}"
        comparison.regressions.positive? ? 1 : 0
      end

      # Titles, toggles, steps and verifies of a scenario file, without running it.
      def self.list(argv, _config)
        OptionParser.new do |o|
          o.banner = "Usage: ofnreview scenario list FILE"
        end.parse!(argv)
        file = scenario_file(argv)

        scenarios = ScenarioDSL.load_file(file)
        scenarios.each do |scenario|
          print_scenario_definition(scenario)
        end
        puts "#{scenarios.size} scenario(s) in #{file}"
        0
      end

      def self.print_scenario_definition(scenario)
        puts scenario.title
        puts "  issue: ##{scenario.issue}" if scenario.issue
        unless scenario.toggles.empty?
          toggles = scenario.toggles.map { |t| t.actor ? "#{t.name} (for #{t.actor})" : t.name.to_s }
          puts "  toggles: #{toggles.join(', ')}"
        end
        puts "  login: #{scenario.login}" if scenario.login
        puts "  setup: #{scenario.setup_block ? 'yes' : 'no'}"
        scenario.events.each_with_index do |event, i|
          puts format("  %2d. %-6s %s", i + 1, event.type, event.title)
        end
        puts ""
      end

      def self.print_scenario(scenario)
        puts "", scenario["title"]
        scenario.fetch("events", []).each do |event|
          puts format("  %2d. %-6s %-60s %s%s", event["index"], event["type"], event["title"],
                      event["status"], step_suffix(event))
        end
      end

      def self.step_suffix(event)
        return "" unless event["type"] == "step"

        details = []
        details << event["path"] if event["path"]
        details << "#{event['queries']} queries"
        details.empty? ? "" : "  (#{details.join(', ')})"
      end

      # A side whose steps hit an environment error (cold start, busy port)
      # runs once more on a fresh database. Whole scenarios are rerun, not
      # steps: a step may already have had an effect (a click, a submit).
      def self.run_side(config, file:, ref:, out:)
        warn "ofnreview: running #{File.basename(file)} on #{ref}…"
        result = ScenarioRunner.new(config, file: file, ref: ref, out: out).call
        first = ScenarioCompare.environment_errors(result.evidence)
        return result if first.empty?

        warn "ofnreview: #{first.size} step(s) hit an environment error (#{first.first}); rerunning #{ref} once…"
        again = ScenarioRunner.new(config, file: file, ref: ref, out: out).call
        return result unless again.ok?

        again.evidence["rerun"] = { "reason" => first }
        File.write(File.join(out, "evidence.json"), JSON.pretty_generate(again.evidence))
        again
      end

      def self.report_failure(result, ref)
        warn "ofnreview: no evidence from #{ref} (#{result.sha}): the scenario did not run."
        warn result.tail(30)
        1
      end

      def self.scenario_file(argv)
        file = argv.shift
        raise Error, "scenario file required (see `ofnreview scenario --help`)" if file.nil?
        raise Error, "no such scenario file: #{file}" unless File.file?(file)

        File.expand_path(file)
      end

      def self.check_ref(config, ref)
        git = Git.new(config.ofn_dir)
        raise Error, "#{config.ofn_dir} is not a git checkout (set OFN_DIR)" unless git.repo?
        return if git.ref_exists?(ref)

        raise Error, "unknown ref #{ref}; fetch it in #{config.ofn_dir} first"
      end

      def self.run_dir(config, file)
        slug = File.basename(file, ".rb").downcase.gsub(/[^a-z0-9]+/, "-")
        File.join(config.home, "runs", "#{Time.now.strftime('%Y%m%d-%H%M%S')}-#{slug}")
      end
    end
  end
end
