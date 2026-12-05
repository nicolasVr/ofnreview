# frozen_string_literal: true

require "optparse"
require "fileutils"
require_relative "../brief"

module OfnReview
  module Commands
    # ofnreview brief: build the evidence pack for a branch or PR.
    class BriefCommand
      def self.call(argv, config)
        options = { working: true }
        OptionParser.new do |o|
          o.banner = "Usage: ofnreview brief [options]"
          o.on("--base REF", "Base ref (default #{config.base_ref})") { |v| options[:base] = v }
          o.on("--head REF", "Head ref (default: working tree of OFN_DIR)") do |v|
            options[:head] = v
            options[:working] = false
          end
          o.on("--pr N", Integer, "Upstream PR: body, review threads (read-only)") { |v| options[:pr] = v }
          o.on("--issue N", Integer, "Issue the PR closes (default: from the PR body)") { |v| options[:issue] = v }
          o.on("--prove FILE", "JSON from `ofnreview prove --format json`") { |v| options[:prove] = v }
          o.on("--compare DIR", "Output directory of `ofnreview scenario compare`") { |v| options[:compare] = v }
          o.on("--scenario FILE", "Scenario file(s) to render as test steps (repeatable)") { |v| (options[:scenarios] ||= []) << v }
          o.on("--out FILE", "Write the pack to FILE instead of stdout") { |v| options[:out] = v }
        end.parse!(argv)

        git = Git.new(config.ofn_dir)
        gh = GitHub.new(config)
        pr = options[:pr] && gh.pr(options[:pr])
        issue_number = options[:issue] || pr&.fetch("body", "")&.[](/(?:Closes|Fixes|Resolves)\s+#(\d+)/i, 1)&.to_i
        input = Brief::Input.new(
          git: git, config: config, base: options[:base] || config.base_ref,
          head: options[:head] || "HEAD", working: options[:working], pr: pr,
          issue: issue_number && gh.issue(issue_number),
          prove: options[:prove] && read_json(options[:prove]),
          compare: options[:compare], scenarios: outlines(options[:scenarios]),
          usage: usage_for(config, options[:pr]), threads: pr && unresolved_threads(options[:pr])
        )
        text = Brief.new(input).markdown
        if options[:out]
          FileUtils.mkdir_p(File.dirname(options[:out]))
          File.write(options[:out], text)
          puts options[:out]
        else
          puts text
        end
        0
      end

      def self.read_json(path)
        JSON.parse(File.read(path))
      rescue Errno::ENOENT, JSON::ParserError => e
        raise Error, "cannot read #{path}: #{e.message.lines.first.strip}"
      end

      # Scenario outlines (title, login, steps) without running anything.
      def self.outlines(files)
        return [] if files.nil? || files.empty?

        require_relative "../app/scenario_dsl"
        files.flat_map { |f| ScenarioDSL.load_file(f) }.map do |sc|
          { title: sc.title, login: sc.login&.to_s, issue: sc.issue,
            events: sc.events.map { |e| { type: e.type, title: e.title } } }
        end
      end

      def self.usage_for(config, pr)
        return nil unless pr

        require_relative "../usage"
        Usage.pr_totals(config, pr)
      end

      QUERY = <<~GRAPHQL
        query($owner: String!, $name: String!, $number: Int!) {
          repository(owner: $owner, name: $name) {
            pullRequest(number: $number) {
              reviewThreads(first: 100) {
                nodes { isResolved path line comments(first: 1) { nodes { author { login } body } } }
              }
            }
          }
        }
      GRAPHQL

      # GraphQL isResolved, not comment dates: avoids missing comments written
      # before the review was submitted (GOAT-NOTES).
      def self.unresolved_threads(number)
        owner, name = GitHub::REPO.split("/")
        result = Shell.run("gh", "api", "graphql", "-f", "query=#{QUERY}", "-F", "owner=#{owner}",
                           "-F", "name=#{name}", "-F", "number=#{number}")
        return nil unless result.ok?

        nodes = JSON.parse(result.stdout).dig("data", "repository", "pullRequest", "reviewThreads", "nodes") || []
        nodes.reject { |n| n["isResolved"] }.map do |n|
          c = n.dig("comments", "nodes", 0) || {}
          { path: n["path"], line: n["line"], author: c.dig("author", "login"),
            body: c["body"].to_s.gsub(/\s+/, " ")[0, 160] }
        end
      end
    end
  end
end
