# frozen_string_literal: true

module OfnReview
  # Compares the evidence of the same scenario run on base and on head.
  #
  # Events are matched by index and title (docs/scenarios.md): a verify that
  # failed on base and passes on head is fixed, the reverse is a regression, a
  # verify failing on both was already broken. Steps report their query count
  # base -> head, new JS or server errors, and the pixel difference of their
  # screenshots (ImageMagick `compare`).
  class ScenarioCompare
    # ok/pass mean "the scenario got through this event", error/fail do not.
    PASSING = %w[ok pass].freeze

    IDENTICAL = { "result" => "identical", "pixels" => 0 }.freeze
    MISSING = { "result" => "missing" }.freeze
    UNAVAILABLE = { "result" => "unavailable" }.freeze

    def initialize(base, head, base_dir:, head_dir:)
      @base = base
      @head = head
      @base_dir = base_dir
      @head_dir = head_dir
    end

    # The comparison as a Hash (written to compare.json).
    # Memoized: each screenshot pair costs an ImageMagick run.
    def call
      @call ||= begin
        scenarios = matched_scenarios
        {
          "base" => side(@base),
          "head" => side(@head),
          "summary" => totals(scenarios),
          "scenarios" => scenarios,
          "unknown_toggles_on_head" => Array(@head && @head["unknown_toggles"]),
        }
      end
    end

    def markdown
      report = call
      lines = ["# Scenario comparison", ""]
      reruns = { "base" => @base, "head" => @head }.select { |_, ev| ev && ev["rerun"] }
      reruns.each do |side, ev|
        lines << "_#{side.capitalize} was run twice: the first run hit #{ev['rerun']['reason'].join(', ')}._" << ""
      end
      lines << "Base: `#{report.dig('base', 'ref')}` (#{report.dig('base', 'sha')})"
      lines << "Head: `#{report.dig('head', 'ref')}` (#{report.dig('head', 'sha')})"
      lines << ""
      lines << summary_line(report["summary"])
      lines << ""
      unless report["unknown_toggles_on_head"].empty?
        lines << "**Warning:** toggle(s) #{report['unknown_toggles_on_head'].map { |t| "`#{t}`" }.join(', ')} " \
                 "do not exist on head (typo in the scenario?)."
        lines << ""
      end
      report["scenarios"].each { |scenario| lines.concat(scenario_markdown(scenario)) }
      lines.join("\n")
    end

    # How many events head broke that base did not: the exit status of
    # `ofnreview scenario compare`.
    def regressions = call["summary"]["regression"]

    private

    def side(evidence)
      return { "ref" => nil, "sha" => nil, "scenarios" => 0 } if evidence.nil?

      {
        "ref" => evidence["ref"],
        "sha" => evidence["sha"],
        "file" => evidence["file"],
        "scenarios" => scenarios_of(evidence).size,
      }
    end

    def scenarios_of(evidence)
      evidence ? evidence.fetch("scenarios", []) : []
    end

    # Scenarios of both sides, in base order, then the ones only head has.
    def matched_scenarios
      base = by_title(@base)
      head = by_title(@head)
      (base.keys | head.keys).map do |title|
        compare_scenario(base[title], head[title], title)
      end
    end

    def by_title(evidence)
      scenarios_of(evidence).each_with_object({}) { |scenario, all| all[scenario["title"]] ||= scenario }
    end

    def compare_scenario(base, head, title)
      current = head || base
      events = match_events(base, head)
      {
        "title" => title,
        "issue" => current["issue"],
        "only_in" => only_in(base, head),
        "summary" => event_totals(events),
        "events" => events,
        "new_errors" => new_errors(events),
        "queries" => query_counts(events),
        "screenshots" => screenshots(events),
      }
    end

    def only_in(base, head)
      return nil if base && head

      base ? "base" : "head"
    end

    # Matched by index: an index whose type or title changed (the scenario file
    # on the two sides is not the same) is reported as unmatched, not compared.
    def match_events(base, head)
      base_events = (base || {}).fetch("events", [])
      head_events = (head || {}).fetch("events", [])
      indexes = (base_events.map { |e| e["index"] } | head_events.map { |e| e["index"] }).sort
      indexes.map do |index|
        compare_event(base_events.find { |e| e["index"] == index },
                      head_events.find { |e| e["index"] == index })
      end
    end

    # Exception classes that say something about the machine, not the code.
    def self.environmental_class?(name)
      require_relative "prove"
      Prove::ENVIRONMENT_ERRORS.key?(name.to_s)
    end

    def self.event_environment_error(event)
      klass = event && event.dig("error", "class")
      environmental_class?(klass) ? klass : nil
    end

    # "step 1: Ferrum::PendingConnectionsError", for each such event.
    def self.environment_errors(evidence)
      Array(evidence && evidence["scenarios"]).flat_map do |scenario|
        Array(scenario["events"]).filter_map do |event|
          klass = event_environment_error(event)
          "#{event['type']} #{event['index']}: #{klass}" if klass
        end
      end
    end

    def compare_event(base, head)
      current = head || base
      same = base && head && base["title"] == head["title"] && base["type"] == head["type"]
      {
        "index" => current["index"],
        "type" => current["type"],
        "title" => current["title"],
        "base_title" => (base || {})["title"],
        "head_title" => (head || {})["title"],
        "base_status" => (base || {})["status"],
        "head_status" => (head || {})["status"],
        "base_queries" => (base || {})["queries"],
        "head_queries" => (head || {})["queries"],
        "base_screenshot" => (base || {})["screenshot"],
        "head_screenshot" => (head || {})["screenshot"],
        "result" => if !same then "unmatched"
                    elsif self.class.event_environment_error(base) || self.class.event_environment_error(head)
                      "environment"
                    else status_result(base["status"], head["status"])
                    end,
        "message" => { "base" => (base || {})["message"], "head" => (head || {})["message"] }.compact,
        "errors" => { "base" => errors_of(base), "head" => errors_of(head) },
      }
    end

    # The table of docs/scenarios.md.
    def status_result(base_status, head_status)
      case [PASSING.include?(base_status), PASSING.include?(head_status)]
      when [false, true] then "fixed"
      when [true, false] then "regression"
      when [false, false] then "pre_existing"
      else "unchanged"
      end
    end

    def event_totals(events)
      results = events.map { |e| e["result"] }
      {
        "fixed" => results.count("fixed"),
        "regression" => results.count("regression"),
        "pre_existing" => results.count("pre_existing"),
        "unchanged" => results.count("unchanged"),
        "unmatched" => results.count("unmatched"),
        "environment" => results.count("environment"),
      }
    end

    def totals(scenarios)
      totals = Hash.new(0)
      scenarios.each { |scenario| scenario["summary"].each { |key, count| totals[key] += count } }
      totals.merge("scenarios" => scenarios.size, "scenarios_only_one_side" => scenarios.count { |s| s["only_in"] })
    end

    # Everything a step recorded as wrong: its own exception, JS errors and the
    # exceptions OFN raised while serving its requests.
    def errors_of(event)
      return [] if event.nil?

      errors = []
      if (error = event["error"])
        errors << { "kind" => "step", "class" => error["class"], "message" => error["message"] }
      end
      Array(event["js_errors"]).each do |message|
        errors << { "kind" => "javascript", "class" => "JavaScriptError", "message" => message }
      end
      Array(event["server_errors"]).each do |error|
        errors << { "kind" => "server", "class" => error["class"], "message" => error["message"] }
      end
      errors
    end

    # Errors head shows and base does not.
    def new_errors(events)
      events.flat_map do |event|
        (event["errors"]["head"] - event["errors"]["base"]).map do |error|
          { "index" => event["index"], "title" => event["title"] }.merge(error)
        end
      end
    end

    def query_counts(events)
      events.filter_map do |event|
        base = event["base_queries"]
        head = event["head_queries"]
        next if base.nil? && head.nil?

        {
          "index" => event["index"],
          "title" => event["title"],
          "base" => base,
          "head" => head,
          "change" => base.nil? || head.nil? ? nil : head - base,
          "percent" => percent_change(base, head),
        }
      end
    end

    def percent_change(base, head)
      return nil if base.nil? || head.nil? || base.zero?

      ((head - base) * 100.0 / base).round(1)
    end

    def screenshots(events)
      events.filter_map do |event|
        next if event["base_screenshot"].nil? && event["head_screenshot"].nil?

        {
          "index" => event["index"],
          "title" => event["title"],
          "base" => event["base_screenshot"],
          "head" => event["head_screenshot"],
          "diff" => image_diff(event["base_screenshot"], event["head_screenshot"]),
        }
      end
    end

    # `compare -metric AE a.png b.png null:` prints the number of differing
    # pixels on stderr and exits 1 when they differ (not an error). Images of
    # different sizes cannot be compared pixel by pixel: report the size change.
    def image_diff(base_name, head_name)
      return MISSING if base_name.nil? || head_name.nil?
      return UNAVAILABLE unless ImageCompare.available?

      base_path = File.join(@base_dir, base_name)
      head_path = File.join(@head_dir, head_name)
      return MISSING unless File.exist?(base_path) && File.exist?(head_path)

      base_size = ImageCompare.size(base_path)
      head_size = ImageCompare.size(head_path)
      return { "result" => "size_changed", "base_size" => base_size, "head_size" => head_size } if base_size != head_size

      pixels = ImageCompare.differing_pixels(base_path, head_path)
      return UNAVAILABLE if pixels.nil?
      return IDENTICAL if pixels.zero?

      width, height = base_size.split("x").map(&:to_i)
      total = width * height
      { "result" => "different", "pixels" => pixels, "total" => total, "ratio" => (pixels.to_f / total).round(4) }
    end

    def summary_line(summary)
      line = "Events: #{summary['fixed']} fixed, #{summary['regression']} regression(s), " \
             "#{summary['pre_existing']} pre-existing, #{summary['unchanged']} unchanged"
      line += ", #{summary['unmatched']} unmatched" if summary["unmatched"].positive?
      if summary["environment"].to_i.positive?
        line += ", #{summary['environment']} could not run on this machine (environment error: no verdict)"
      end
      line += ", #{summary['scenarios_only_one_side']} scenario(s) on one side only" if summary["scenarios_only_one_side"].positive?
      "#{line}."
    end

    def scenario_markdown(scenario)
      lines = ["## #{scenario['title']}", ""]
      if scenario["only_in"]
        lines << "Only in #{scenario['only_in']}: nothing to compare." << ""
      end
      lines << "| # | event | base | head | result |"
      lines << "|---|---|---|---|---|"
      scenario["events"].each do |event|
        lines << "| #{event['index']} | #{event['type']} #{event['title']} | " \
                 "#{status_cell(event, 'base')} | #{status_cell(event, 'head')} | #{event['result']} |"
      end
      lines << ""
      lines.concat(queries_markdown(scenario["queries"]))
      lines.concat(errors_markdown(scenario["new_errors"]))
      lines.concat(screenshots_markdown(scenario["screenshots"]))
      lines
    end

    def queries_markdown(queries)
      return [] if queries.empty?

      lines = ["Queries per step:", "", "| step | base | head | change |", "|---|---|---|---|"]
      queries.each do |query|
        change = query["change"]
        percent = query["percent"]
        lines << "| #{query['index']} #{query['title']} | #{query['base']} | #{query['head']} | " \
                 "#{change.nil? ? '-' : format('%+d', change)}#{percent ? " (#{format('%+.1f', percent)}%)" : ''} |"
      end
      lines << ""
    end

    def errors_markdown(errors)
      return [] if errors.empty?

      lines = ["New errors on head:", ""]
      errors.each do |error|
        lines << "- ##{error['index']} #{error['title']}: #{error['kind']} `#{error['class']}`: #{error['message']}"
      end
      lines << ""
    end

    def screenshots_markdown(shots)
      return [] if shots.empty?

      lines = ["Screenshots:", ""]
      shots.each do |shot|
        lines << "- ##{shot['index']} #{shot['title']}: #{diff_cell(shot['diff'])}"
      end
      lines << ""
    end

    def status_cell(event, side)
      status = event["#{side}_status"]
      return "-" if status.nil?

      event["type"] == "step" ? "#{status} (#{event["#{side}_queries"]} queries)" : status
    end

    def diff_cell(diff)
      case diff["result"]
      when "identical" then "identical"
      when "different" then format("%d pixel(s) differ (%.1f%%)", diff["pixels"], diff["ratio"] * 100)
      when "size_changed" then "size changed (#{diff['base_size']} -> #{diff['head_size']})"
      when "missing" then "no pair"
      else "not compared (ImageMagick `compare` unavailable)"
      end
    end
  end

  # ImageMagick, only for the pixel comparison of two screenshots.
  module ImageCompare
    module_function

    def available? = !Shell.which("compare").nil?

    # "1280x900"
    def size(path) = Shell.run("identify", "-format", "%wx%h", path).out

    def differing_pixels(a, b) = Shell.run("compare", "-metric", "AE", a, b, "null:").stderr[/\A(\d+)/, 1]&.to_i
  end
end
