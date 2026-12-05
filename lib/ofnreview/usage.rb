# frozen_string_literal: true

require "json"
require "time"
require "fileutils"

module OfnReview
  # LLM token use and cost, read from the session logs pi writes.
  #
  # pi appends one JSON object per line to a session file. A `message` line
  # whose message role is `assistant` carries the `usage` of that API call:
  # input, output, cacheRead and cacheWrite tokens, and the cost pi computed
  # from the provider's prices. A session's subagent runs live in a directory
  # named after the session file:
  #
  #   <session>.jsonl
  #   <session>/<run-id>/run-<n>/session.jsonl
  #
  # Sessions reach hundreds of megabytes: every reader here streams lines and
  # skips lines that are not valid JSON (a session can be cut mid-write).
  module Usage
    module_function

    # Totals over the assistant messages of one or more session files.
    class Totals
      FIELDS = %w[input output cache_read cache_write].freeze

      FIELDS.each { |field| attr_reader field.to_sym }
      attr_reader :messages, :cost, :first_at, :last_at, :by_model

      def initialize
        FIELDS.each { |field| instance_variable_set(:"@#{field}", 0) }
        @messages = 0
        @cost = 0.0
        @first_at = nil
        @last_at = nil
        @by_model = {}
      end

      def total_tokens = @input + @output + @cache_read + @cache_write

      # One assistant message: its provider usage and the model that produced it.
      def add(usage:, model:, at:)
        add_usage(usage)
        track(at)
        model_totals = (@by_model[model] ||= Totals.new)
        model_totals.add_usage(usage)
        model_totals.track(at)
      end

      def merge!(other)
        FIELDS.each { |field| instance_variable_set(:"@#{field}", public_send(field) + other.public_send(field)) }
        @messages += other.messages
        @cost += other.cost
        track(other.first_at)
        track(other.last_at)
        other.by_model.each { |model, totals| (@by_model[model] ||= Totals.new).merge!(totals) }
        self
      end

      def to_h
        hash = FIELDS.to_h { |field| [field.to_sym, public_send(field)] }
        hash[:total_tokens] = total_tokens
        hash[:cost] = @cost.round(6)
        hash[:messages] = @messages
        hash[:first_at] = @first_at&.utc&.iso8601
        hash[:last_at] = @last_at&.utc&.iso8601
        unless @by_model.empty?
          hash[:by_model] = @by_model.sort_by { |model, _| model }.to_h { |model, totals| [model, totals.to_h] }
        end
        hash
      end

      # Rebuilds totals from the JSON form written by #to_h; accepts string
      # keys (as read back from the ledger) and symbol keys (as written).
      def self.from_h(hash)
        hash = hash.transform_keys(&:to_sym)
        totals = new
        FIELDS.each { |field| totals.instance_variable_set(:"@#{field}", hash[field.to_sym].to_i) }
        totals.instance_variable_set(:@messages, hash[:messages].to_i)
        totals.instance_variable_set(:@cost, hash[:cost].to_f)
        totals.instance_variable_set(:@first_at, Usage.parse_time(hash[:first_at]))
        totals.instance_variable_set(:@last_at, Usage.parse_time(hash[:last_at]))
        (hash[:by_model] || {}).each { |model, model_totals| totals.by_model[model] = from_h(model_totals) }
        totals
      end

      protected

      def add_usage(usage)
        @input += usage["input"].to_i
        @output += usage["output"].to_i
        @cache_read += usage["cacheRead"].to_i
        @cache_write += usage["cacheWrite"].to_i
        cost = usage["cost"]
        @cost += (cost.is_a?(Hash) ? cost["total"].to_f : cost.to_f)
        @messages += 1
      end

      def track(at)
        return unless at

        @first_at = at if @first_at.nil? || at < @first_at
        @last_at = at if @last_at.nil? || at > @last_at
      end
    end

    # One pi session file, plus the subagent runs pi started from it.
    class Session
      attr_reader :main_path

      def initialize(path)
        @main_path = File.expand_path(path)
        raise Error, "session file not found: #{path}" unless File.file?(@main_path)
      end

      def subagent_paths
        dir = @main_path.delete_suffix(File.extname(@main_path))
        Dir.glob(File.join(dir, "**", "session.jsonl")).sort
      end

      def paths = [@main_path] + subagent_paths

      # Usage of the whole session, including every subagent run.
      # +since+ and +until_time+ keep only messages inside that window
      # (inclusive). `until` is a Ruby keyword, hence the longer name.
      def totals(since: nil, until_time: nil)
        paths.reduce(Totals.new) { |sum, path| sum.merge!(Usage.file_totals(path, since:, until_time:)) }
      end
    end

    # Append-only ledger at <config.home>/usage.jsonl: one JSON object per
    # recorded session. A session recorded again for the same PR keeps only
    # the newest record.
    class Ledger
      attr_reader :path

      def initialize(path)
        @path = path
      end

      def records
        return [] unless File.exist?(@path)

        File.foreach(@path).filter_map { |line| Usage.parse_line(line) }
      end

      def replace!(record)
        key = record_key(record)
        write(records.reject { |existing| record_key(existing) == key } + [record])
      end

      # Per-PR totals (all PRs, or just +pr+) and the grand total.
      def summary(pr: nil)
        selected = pr ? records.select { |record| record["pr"].to_i == pr } : records
        rows = selected.group_by { |record| record["pr"].to_i }.sort.map do |number, group|
          totals = group.reduce(Totals.new) { |sum, record| sum.merge!(Totals.from_h(record["totals"])) }
          {
            pr: number,
            sessions: group.map { |record| record["session"] }.uniq.size,
            records: group.size,
            notes: group.filter_map { |record| record["note"] }.reject(&:empty?),
            totals: totals.to_h,
          }
        end
        grand = rows.reduce(Totals.new) { |sum, row| sum.merge!(Totals.from_h(row[:totals])) }
        {
          file: @path,
          generated_at: Time.now.utc.iso8601,
          records: selected.size,
          prs: rows,
          total: grand.to_h.merge(sessions: selected.map { |record| record["session"] }.uniq.size,
                                  records: selected.size),
        }
      end

      private

      def record_key(record) = [record["session"].to_s, record["pr"].to_i]

      def write(new_records)
        FileUtils.mkdir_p(File.dirname(@path))
        temp = "#{@path}.tmp"
        File.write(temp, new_records.map { |record| JSON.generate(record) }.join("\n") + "\n")
        File.rename(temp, @path)
      end
    end

    # Recorded totals for one PR (Hash with "total_tokens" and "cost"), or nil.
    def pr_totals(config, pr)
      row = Ledger.new(config.usage_file).summary(pr: pr)[:prs].first
      row && { "total_tokens" => row[:totals]["total_tokens"] || row[:totals][:total_tokens],
               "cost" => row[:totals]["cost"] || row[:totals][:cost] }
    end

    # Usage totals of one session file, streaming it line by line.
    def file_totals(path, since: nil, until_time: nil)
      totals = Totals.new
      File.foreach(path) do |line|
        record = parse_line(line)
        next unless record

        # Billed calls: assistant messages, and pi's own `usage` records such
        # as cache warming (`"kind":"cache_warm"`), which also cost money.
        message = case record["type"]
                  when "message" then record["message"]
                  when "usage" then record
                  end
        next unless message.is_a?(Hash)
        next if record["type"] == "message" && message["role"] != "assistant"

        usage = message["usage"]
        next unless usage.is_a?(Hash)

        at = parse_time(record["timestamp"])
        next unless in_window?(at, since, until_time)

        totals.add(usage: usage, model: model_label(message), at: at)
      end
      totals
    end

    def parse_line(line)
      JSON.parse(line)
    rescue JSON::ParserError
      nil
    end

    def parse_time(value)
      Time.parse(value.to_s)
    rescue ArgumentError, TypeError
      nil
    end

    # +until_time+ because +until+ is a Ruby keyword.
    def in_window?(at, since, until_time)
      return true unless since || until_time
      return false if at.nil?
      return false if since && at < since
      return false if until_time && at > until_time

      true
    end

    def model_label(message)
      label = [message["provider"], message["model"]].compact.map(&:to_s).reject(&:empty?).join("/")
      label.empty? ? "unknown" : label
    end
  end
end
