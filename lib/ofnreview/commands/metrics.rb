# frozen_string_literal: true

require "json"
require "optparse"
require "time"
require "fileutils"

module OfnReview
  module Commands
    # ofnreview metrics: how long PRs wait, how often they bounce.
    #
    # Measures merged PRs from GitHub timelines (read-only, via gh). Used for
    # the baseline before ofnreview, and to compare PRs that used it.
    class MetricsCommand
      STAGE_LABEL = /\Apr-staged-/
      AI_LABEL = "ai"

      def self.call(argv, config)
        options = { limit: 100, format: :markdown }
        OptionParser.new do |o|
          o.banner = "Usage: ofnreview metrics [options]"
          o.on("--limit N", Integer, "Most recent N merged non-bot PRs (default 100)") { |v| options[:limit] = v }
          o.on("--authors LOGINS", Array, "Only PRs by these GitHub logins") { |v| options[:authors] = v }
          o.on("--prs NUMBERS", Array, "Only these PR numbers (searched among the latest limit×4 merged PRs)") { |v| options[:prs] = v.map(&:to_i) }
          o.on("--format FORMAT", %w[markdown json], "markdown (default) or json") { |v| options[:format] = v.to_sym }
        end.parse!(argv)

        result = new(config, options).run
        puts options[:format] == :json ? JSON.pretty_generate(result) : markdown(result)
        0
      end

      def initialize(config, options)
        @gh = GitHub.new(config)
        @options = options
        @cache = File.join(config.home, "cache", "timelines")
        FileUtils.mkdir_p(@cache)
      end

      def run
        prs = select_prs
        rows = prs.map { |pr| measure(pr) }
        { generated_at: Time.now.utc.iso8601, filter: @options.slice(:limit, :authors, :prs).compact,
          range: [rows.map { |r| r[:number] }.min, rows.map { |r| r[:number] }.max], summary: summarize(rows), prs: rows }
      end

      private

      def select_prs
        all = @gh.merged_prs(limit: [@options[:limit] * 4, 1000].min)
        all = all.reject { |pr| pr.dig("author", "is_bot") || pr.dig("author", "login").to_s.include?("dependabot") }
        all = all.select { |pr| @options[:authors].include?(pr.dig("author", "login")) } if @options[:authors]
        all = all.select { |pr| @options[:prs].include?(pr["number"]) } if @options[:prs]
        all.sort_by { |pr| pr["mergedAt"] }.reverse.first(@options[:limit])
      end

      def timeline(number)
        file = File.join(@cache, "#{number}.json")
        return JSON.parse(File.read(file)) if File.exist?(file)

        events = @gh.timeline(number)
        File.write(file, JSON.generate(events)) # merged PRs do not change: safe to cache
        events
      end

      def measure(pr)
        events = timeline(pr["number"])
        created = Time.parse(pr["createdAt"])
        merged = Time.parse(pr["mergedAt"])
        reviews = events.select { |e| e["event"] == "reviewed" }
        human_reviews = reviews.reject { |e| e.dig("user", "type") == "Bot" }
        first_review = human_reviews.filter_map { |e| e["submitted_at"] && Time.parse(e["submitted_at"]) }.min
        stagings = events.select { |e| e["event"] == "labeled" && e.dig("label", "name").to_s.match?(STAGE_LABEL) }
        labels = pr["labels"].map { |l| l["name"] }
        {
          number: pr["number"],
          author: pr.dig("author", "login"),
          ai: labels.include?(AI_LABEL),
          size: pr["additions"].to_i + pr["deletions"].to_i,
          days_open_to_merge: days(merged - created),
          days_to_first_review: first_review ? days(first_review - created) : nil,
          reviews: human_reviews.size,
          changes_requested: human_reviews.count { |e| e["state"] == "changes_requested" },
          staging_cycles: stagings.size,
          force_pushes: events.count { |e| e["event"] == "head_ref_force_pushed" },
        }
      end

      def summarize(rows)
        return {} if rows.empty?

        staged = rows.select { |r| r[:staging_cycles].positive? }
        {
          prs: rows.size,
          median_days_open_to_merge: median(rows.map { |r| r[:days_open_to_merge] }),
          p75_days_open_to_merge: percentile(rows.map { |r| r[:days_open_to_merge] }, 75),
          median_days_to_first_review: median(rows.filter_map { |r| r[:days_to_first_review] }),
          mean_reviews: mean(rows.map { |r| r[:reviews] }),
          share_with_changes_requested: share(rows) { |r| r[:changes_requested].positive? },
          share_staged: share(rows) { |r| r[:staging_cycles].positive? },
          share_of_staged_with_2plus_cycles: staged.empty? ? nil : share(staged) { |r| r[:staging_cycles] > 1 },
          share_force_pushed: share(rows) { |r| r[:force_pushes].positive? },
          ai: { prs: rows.count { |r| r[:ai] }, median_days_open_to_merge: median(rows.select { |r| r[:ai] }.map { |r| r[:days_open_to_merge] }) },
          non_ai: { prs: rows.count { |r| !r[:ai] }, median_days_open_to_merge: median(rows.reject { |r| r[:ai] }.map { |r| r[:days_open_to_merge] }) },
        }
      end

      def days(seconds) = (seconds / 86_400.0).round(2)
      def mean(values) = values.empty? ? nil : (values.sum.to_f / values.size).round(2)
      def share(rows, &) = (rows.count(&).to_f / rows.size).round(2)
      def median(values) = percentile(values, 50)

      def percentile(values, pct)
        return nil if values.empty?

        sorted = values.sort
        rank = (pct / 100.0) * (sorted.size - 1)
        low = sorted[rank.floor]
        high = sorted[rank.ceil]
        (low + (high - low) * (rank - rank.floor)).round(2)
      end

      def self.markdown(result)
        s = result[:summary]
        return "No merged PRs matched." if s.nil? || s.empty?

        <<~MD
          ## OFN PR metrics

          #{s[:prs]} merged non-bot PRs (##{result[:range].first}–##{result[:range].last}), generated #{result[:generated_at]}.
          Filter: #{result[:filter].to_json}

          | Measure | Value |
          |---|---|
          | Open → merge, median | #{s[:median_days_open_to_merge]} days |
          | Open → merge, p75 | #{s[:p75_days_open_to_merge]} days |
          | Open → first human review, median | #{s[:median_days_to_first_review]} days |
          | Human review submissions per PR, mean | #{s[:mean_reviews]} |
          | PRs with changes requested | #{pct(s[:share_with_changes_requested])} |
          | PRs staged for manual testing | #{pct(s[:share_staged])} |
          | Staged PRs staged 2+ times | #{pct(s[:share_of_staged_with_2plus_cycles])} |
          | PRs force-pushed | #{pct(s[:share_force_pushed])} |
          | AI-labelled PRs: count, median days | #{s[:ai][:prs]}, #{s[:ai][:median_days_open_to_merge]} |
          | Other PRs: count, median days | #{s[:non_ai][:prs]}, #{s[:non_ai][:median_days_open_to_merge]} |
        MD
      end

      def self.pct(value) = value.nil? ? "n/a" : "#{(value * 100).round}%"
    end
  end
end
