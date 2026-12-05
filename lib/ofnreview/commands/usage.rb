# frozen_string_literal: true

require "json"
require "optparse"
require "time"
require_relative "../usage"

module OfnReview
  module Commands
    # ofnreview usage: what LLM work on a PR cost, in tokens and dollars.
    #
    # pi session logs are the only source; nothing is estimated. `record`
    # keeps one line per session and PR in <config.home>/usage.jsonl, so a
    # session that covers several PRs is recorded once per PR with the
    # messages of each (`--since`/`--until`).
    class UsageCommand
      BANNER = <<~TEXT
        Usage: ofnreview usage <subcommand> [options]
          session FILE [--since TIME] [--until TIME] [--format text|json]
          record --pr N --session FILE [--note TEXT] [--since TIME] [--until TIME]
          report [--pr N] [--format markdown|json]
      TEXT

      def self.call(argv, config)
        case (subcommand = argv.shift)
        when "session" then session(argv, config)
        when "record" then record(argv, config)
        when "report" then report(argv, config)
        when nil, "-h", "--help", "help" then puts(BANNER) || 0
        else raise Error, "unknown usage subcommand #{subcommand.inspect}\n#{BANNER}"
        end
      end

      # Totals of one pi session, including the subagent runs it started.
      def self.session(argv, config)
        options = { format: :text }
        parse_options(argv, "session FILE", options) do |o|
          o.on("--since TIME", "Only assistant messages at or after TIME (ISO 8601)") { |v| options[:since] = iso_time(v) }
          o.on("--until TIME", "Only assistant messages at or before TIME (ISO 8601)") { |v| options[:until] = iso_time(v) }
          o.on("--format FORMAT", %w[text json], "text (default) or json") { |v| options[:format] = v.to_sym }
        end
        path = argv.shift
        raise Error, "usage session needs a session file\n#{BANNER}" if path.nil?
        raise Error, "unexpected argument(s): #{argv.join(' ')}" unless argv.empty?

        session = Usage::Session.new(path)
        totals = session.totals(since: options[:since], until_time: options[:until])
        result = { session: session.main_path, subagent_sessions: session.subagent_paths,
                   since: options[:since]&.utc&.iso8601, until: options[:until]&.utc&.iso8601,
                   totals: totals.to_h }
        puts options[:format] == :json ? JSON.pretty_generate(result) : text(result)
        0
      end

      # Appends (or replaces) the record of this session for this PR.
      def self.record(argv, config)
        options = {}
        parse_options(argv, "record --pr N --session FILE", options) do |o|
          o.on("--pr N", Integer, "PR number") { |v| options[:pr] = v }
          o.on("--session FILE", "pi main session file (.jsonl)") { |v| options[:session] = v }
          o.on("--note TEXT", "Why this record exists; shown in the report") { |v| options[:note] = v }
          o.on("--since TIME", "Only assistant messages at or after TIME (ISO 8601)") { |v| options[:since] = iso_time(v) }
          o.on("--until TIME", "Only assistant messages at or before TIME (ISO 8601)") { |v| options[:until] = iso_time(v) }
        end
        raise Error, "usage record needs --pr and --session\n#{BANNER}" unless options[:pr] && options[:session]
        raise Error, "unexpected argument(s): #{argv.join(' ')}" unless argv.empty?

        session = Usage::Session.new(options[:session])
        totals = session.totals(since: options[:since], until_time: options[:until])
        record = { "session" => session.main_path, "pr" => options[:pr], "totals" => totals.to_h,
                   "recorded_at" => Time.now.utc.iso8601 }
        record["note"] = options[:note] if options[:note]
        record["since"] = options[:since]&.utc&.iso8601 if options[:since]
        record["until"] = options[:until]&.utc&.iso8601 if options[:until]

        ledger = Usage::Ledger.new(config.usage_file)
        ledger.replace!(record)
        puts "Recorded PR ##{options[:pr]}: #{totals.total_tokens} tokens, " \
             "#{money(totals.cost)} (#{ledger.path})"
        0
      end

      # Per-PR totals and the grand total.
      def self.report(argv, config)
        options = { format: :markdown }
        parse_options(argv, "report", options) do |o|
          o.on("--pr N", Integer, "Only this PR") { |v| options[:pr] = v }
          o.on("--format FORMAT", %w[markdown json], "markdown (default) or json") { |v| options[:format] = v.to_sym }
        end
        raise Error, "unexpected argument(s): #{argv.join(' ')}" unless argv.empty?

        summary = Usage::Ledger.new(config.usage_file).summary(pr: options[:pr])
        puts options[:format] == :json ? JSON.pretty_generate(summary) : markdown(summary)
        0
      end

      def self.parse_options(argv, usage, options)
        OptionParser.new do |o|
          o.banner = "Usage: ofnreview usage #{usage} [options]"
          yield o
        end.parse!(argv)
        options
      end

      def self.iso_time(value)
        Time.iso8601(value)
      rescue ArgumentError
        raise Error, "not an ISO 8601 time: #{value.inspect} (for example 2026-12-05T14:06:00Z)"
      end

      def self.money(amount) = format("$%.6f", amount)

      def self.text(result)
        t = result[:totals]
        lines = [
          format("%-16s %s", "session", result[:session]),
          format("%-16s %d", "subagent runs", result[:subagent_sessions].size),
        ]
        if result[:since] || result[:until]
          lines << format("%-16s %s .. %s", "window", result[:since] || "-", result[:until] || "-")
        end
        lines += [
          format("%-16s %d", "assistant msgs", t[:messages]),
          format("%-16s %s", "first message", t[:first_at] || "-"),
          format("%-16s %s", "last message", t[:last_at] || "-"),
          format("%-16s %d", "input", t[:input]),
          format("%-16s %d", "output", t[:output]),
          format("%-16s %d", "cache read", t[:cache_read]),
          format("%-16s %d", "cache write", t[:cache_write]),
          format("%-16s %d", "total tokens", t[:total_tokens]),
          format("%-16s %s", "cost", money(t[:cost])),
        ]
        models = t[:by_model] || {}
        unless models.empty?
          lines << "" << "per model"
          models.each do |model, m|
            lines << format("  %-42s %4d msgs %12d tokens %14s", model, m[:messages], m[:total_tokens], money(m[:cost]))
          end
        end
        lines.join("\n")
      end

      def self.markdown(summary)
        return "No usage recorded in #{summary[:file]}." if summary[:prs].empty?

        rows = summary[:prs].map do |row|
          t = row[:totals]
          "| ##{row[:pr]} | #{row[:sessions]} | #{t[:messages]} | #{t[:input]} | #{t[:output]} | " \
            "#{t[:cache_read]} | #{t[:cache_write]} | #{t[:total_tokens]} | #{money(t[:cost])} |"
        end
        t = summary[:total]
        rows << "| **All PRs** | #{t[:sessions]} | #{t[:messages]} | #{t[:input]} | #{t[:output]} | " \
                "#{t[:cache_read]} | #{t[:cache_write]} | #{t[:total_tokens]} | #{money(t[:cost])} |"

        lines = ["## LLM usage per PR", "",
                 "| PR | Sessions | Assistant msgs | Input | Output | Cache read | Cache write | Total tokens | Cost |",
                 "|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
                 *rows,
                 "",
                 "#{summary[:records]} record(s) from #{summary[:file]}, generated #{summary[:generated_at]}."]
        notes = summary[:prs].flat_map { |row| row[:notes].map { |note| "- ##{row[:pr]}: #{note}" } }
        lines << "" << "Notes:" << notes.join("\n") unless notes.empty?
        lines.join("\n")
      end
    end
  end
end
