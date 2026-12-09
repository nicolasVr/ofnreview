# frozen_string_literal: true

require_relative "github"

module OfnReview
  # Command dispatcher. Each command lives in lib/ofnreview/commands/.
  module CLI
    COMMANDS = {
      "doctor" => ["commands/doctor", "DoctorCommand", "Check that the OFN dev environment tells the truth"],
      "check" => ["commands/check", "CheckCommand", "Deterministic pre-flight on the current branch"],
      "prove" => ["commands/prove", "ProveCommand", "Measured checks: do the new specs bite?"],
      "metrics" => ["commands/metrics", "MetricsCommand", "Review/test metrics from GitHub (baseline and our PRs)"],
      "scenario" => ["commands/scenario", "ScenarioCommand", "Seed and run scenarios; compare base and head"],
      "brief" => ["commands/brief", "BriefCommand", "Build the evidence pack and test sheet for a branch or PR"],
      "publish" => ["commands/publish", "PublishCommand", "Host a pack's screenshots in a gist so GitHub renders them"],
      "usage" => ["commands/usage", "UsageCommand", "Record and report LLM token use and cost per PR"],
      "cleanup" => ["commands/cleanup", "CleanupCommand", "Drop leftover ofnreview databases and worktrees"],
    }.freeze

    module_function

    def start(argv)
      name = argv.shift
      case name
      when nil, "-h", "--help", "help" then help
      when "-v", "--version" then puts(VERSION) || 0
      else
        file, klass, = COMMANDS.fetch(name) { raise Error, "unknown command #{name.inspect} (see ofnreview help)" }
        require_relative file
        Commands.const_get(klass).call(argv, Config.new)
      end
    rescue Error, OptionParser::ParseError => e
      warn "ofnreview: #{e.message}"
      2
    end

    def help
      puts "ofnreview #{VERSION}: evidence for Open Food Network pull requests", ""
      puts "Usage: ofnreview <command> [options]", ""
      COMMANDS.each { |name, (_, _, desc)| puts format("  %-10s %s", name, desc) }
      puts "", "Run `ofnreview <command> --help` for options."
      0
    end
  end
end
