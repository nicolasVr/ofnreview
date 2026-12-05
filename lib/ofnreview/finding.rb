# frozen_string_literal: true

require "json"

module OfnReview
  # One result from a check: something an author should know before pushing.
  #
  # severity:
  #   :error  must be fixed (CI or review will reject it)
  #   :warn   probably wrong; look at it
  #   :info   facts the evidence pack needs (feature toggles, API surface…)
  Finding = Struct.new(:check, :severity, :message, :path, :line, :source, :hint, keyword_init: true) do
    def location
      return nil unless path

      line ? "#{path}:#{line}" : path
    end

    def to_h
      super.compact.transform_values { |v| v.is_a?(Symbol) ? v.to_s : v }
    end
  end
  Finding::SEVERITIES = %i[error warn info].freeze

  # Prints findings for humans (text, Markdown) or tools (JSON).
  class Report
    ICONS = { error: "✗", warn: "!", info: "i" }.freeze

    def initialize(findings, title:)
      @findings = findings.sort_by { |f| [Finding::SEVERITIES.index(f.severity), f.path.to_s, f.line.to_i] }
      @title = title
    end

    def counts
      Finding::SEVERITIES.to_h { |s| [s, @findings.count { |f| f.severity == s }] }
    end

    def text
      lines = ["#{@title}: #{summary}"]
      @findings.each do |f|
        lines << "  #{ICONS[f.severity]} [#{f.check}] #{f.location ? "#{f.location}: " : ''}#{f.message}"
        lines << "      → #{f.hint}" if f.hint
        lines << "      source: #{f.source}" if f.source
      end
      lines.join("\n")
    end

    def markdown
      lines = ["### #{@title}", "", summary, ""]
      Finding::SEVERITIES.each do |severity|
        group = @findings.select { |f| f.severity == severity }
        next if group.empty?

        lines << "**#{severity.to_s.capitalize}**" << ""
        group.each do |f|
          where = f.location ? " `#{f.location}`" : ""
          lines << "- [#{f.check}]#{where}: #{f.message}"
          lines << "  - #{f.hint}" if f.hint
        end
        lines << ""
      end
      lines.join("\n")
    end

    def json
      JSON.pretty_generate(title: @title, counts: counts, findings: @findings.map(&:to_h))
    end

    def summary
      c = counts
      return "nothing to report" if @findings.empty?

      "#{c[:error]} error(s), #{c[:warn]} warning(s), #{c[:info]} note(s)"
    end
  end
end
