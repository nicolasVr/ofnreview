# frozen_string_literal: true

require "optparse"
require_relative "../check"

module OfnReview
  module Commands
    # ofnreview check: deterministic pre-flight on the current branch.
    class CheckCommand
      def self.call(argv, config)
        options = { format: :text, working: true, fast: false }
        parser = OptionParser.new do |o|
          o.banner = "Usage: ofnreview check [options]"
          o.on("--base REF", "Compare with REF (default #{config.base_ref})") { |v| options[:base] = v }
          o.on("--head REF", "Check commits up to REF instead of the working tree") do |v|
            options[:head] = v
            options[:working] = false
          end
          o.on("--pr N", Integer, "Also check the body of PR N (needs gh)") { |v| options[:pr] = v }
          o.on("--body FILE", "Also check a PR body draft in FILE") { |v| options[:body] = v }
          o.on("--fast", "Skip linters") { options[:fast] = true }
          o.on("--only IDS", Array, "Run only these check ids") { |v| options[:only] = v }
          o.on("--format FORMAT", %w[text markdown json], "text (default), markdown, json") { |v| options[:format] = v.to_sym }
          o.on("--list", "List checks and exit") { options[:list] = true }
        end
        parser.parse!(argv)

        if options[:list]
          Check.all.each { |c| puts format("%-20s %s\n%22s(%s)", c.id, c.summary, "", c.source) }
          return 0
        end

        git = Git.new(config.ofn_dir)
        raise Error, "#{config.ofn_dir} is not a git checkout (set OFN_DIR)" unless git.repo?

        base = options[:base] || config.base_ref
        raise Error, "unknown ref #{base}; run `git fetch upstream`" unless git.ref_exists?(base)

        diff = git.branch_diff(base, head: options[:head] || "HEAD", working: options[:working])
        context = Check::Context.new(diff: diff, git: git, config: config, pr_body: pr_body(options, config))
        findings = run_checks(context, options)

        head = options[:head] || "#{git.branch} + working tree"
        title = "ofnreview check (#{head} vs #{base}, #{diff.files.size} file(s))"
        report = Report.new(findings, title: title)
        puts report.public_send(options[:format])
        report.counts[:error].positive? ? 1 : 0
      end

      def self.run_checks(context, options)
        Checks::Linters.enabled = !options[:fast]
        checks = Check.all
        checks = checks.select { |c| options[:only].include?(c.id) } if options[:only]
        checks.flat_map do |klass|
          klass.new(context).call
        rescue StandardError => e
          [Finding.new(check: klass.id, severity: :warn, message: "check crashed: #{e.class}: #{e.message}")]
        end
      end

      def self.pr_body(options, config)
        return File.read(options[:body]) if options[:body]
        return nil unless options[:pr]

        GitHub.new(config).pr(options[:pr])["body"].to_s
      end
    end
  end
end
