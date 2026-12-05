# frozen_string_literal: true

module OfnReview
  # The scenario DSL: one Ruby file describing the data a situation needs, who
  # is logged in, what a person does and what should be true.
  #
  # This file is loaded twice:
  # - by the host (`ofnreview scenario list`, `scenario run`) to read a file
  #   without running it;
  # - inside OFN's RSpec (`app/scenario_spec.rb`), where the executor runs each
  #   scenario in an example.
  # So nothing here may touch Rails, RSpec, Capybara or FactoryBot at load time:
  # the blocks are stored, never run, by the DSL, and only the executor (which
  # only ever exists inside OFN) calls them.
  #
  # Contract: docs/scenarios.md.
  module ScenarioDSL
    # One `scenario` block: its metadata, its setup block and its events in
    # declaration order (a verify must run exactly where it is written).
    class Scenario
      attr_accessor :issue, :setup_block, :login
      attr_reader :title, :file, :toggles, :events

      def initialize(title:, file:)
        @title = title
        @file = file
        @toggles = []
        @events = []
      end
    end

    # `type` is :step or :verify.
    Event = Struct.new(:type, :title, :block, keyword_init: true)

    # A Flipper feature: enabled for everyone, or for one remembered actor.
    Toggle = Struct.new(:name, :actor, keyword_init: true)

    # The inside of `scenario "..." do ... end`.
    class Definition
      def initialize(scenario)
        @scenario = scenario
      end

      def issue(number)
        @scenario.issue = Integer(number)
      end

      # `toggle :name` enables the feature for everyone; `for: :actor` only for
      # the remembered record of that name.
      def toggle(name, **options)
        unknown = options.keys - [:for]
        raise ArgumentError, "toggle #{name}: unknown option #{unknown.first.inspect} (only `for:`)" if unknown.any?

        @scenario.toggles << Toggle.new(name: name.to_sym, actor: options[:for]&.to_sym)
      end

      def setup(&block)
        @scenario.setup_block = block
      end

      # The remembered record to log in as before the first step. Omit for a guest.
      def login_as(name)
        @scenario.login = name.to_sym
      end

      def step(title, &block)
        @scenario.events << Event.new(type: :step, title: title.to_s, block: block)
      end

      def verify(title, &block)
        @scenario.events << Event.new(type: :verify, title: title.to_s, block: block)
      end
    end

    # The top level of a scenario file: one `scenario` per situation.
    class Builder
      attr_reader :scenarios

      def initialize(file)
        @file = file
        @scenarios = []
      end

      def scenario(title, &block)
        scenario = Scenario.new(title: title.to_s, file: @file)
        @scenarios << scenario
        Definition.new(scenario).instance_eval(&block)
        scenario
      end
    end

    module_function

    # Read a scenario file. Blocks are stored, not run.
    def load_file(path)
      path = ::File.expand_path(path)
      load_source(::File.read(path, encoding: "UTF-8"), path)
    end

    # `path` is only used for error messages and backtraces.
    def load_source(source, path)
      builder = Builder.new(path)
      builder.instance_eval(source, path, 1)
      builder.scenarios
    end

    # Runs one scenario inside an RSpec example and records what happened.
    #
    # Everything it needs from OFN (Capybara, FactoryBot, routes, Flipper) is
    # reached through `context`, the example instance: the blocks are written
    # as if they were spec code, because that is what they become.
    class Executor
      # Query names that are not the app talking to the database.
      IGNORED_QUERIES = %w[SCHEMA TRANSACTION CACHE].freeze

      # Where OFN's own code lives, to pick the first useful backtrace line.
      APP_PATH = %r{(?:\A|/)(?:app|engines/[^/]+/app)/}

      # Mixed into the example instance, so `remember` in setup and
      # `remembered(:name)` anywhere in the scenario are plain method calls.
      module Memory
        def remember(**records)
          __ofnreview_records.merge!(records)
          records
        end

        def remembered(name)
          __ofnreview_records.fetch(name.to_sym) do
            raise KeyError, "no remembered record #{name.inspect}: add `remember #{name}: ...` to setup"
          end
        end

        def __ofnreview_records
          @__ofnreview_records ||= {}
        end
      end

      def initialize(scenario, context:, out:, index:)
        @scenario = scenario
        @context = context
        @out = out
        @index = index # 1-based, used in screenshot names
        @lock = Mutex.new
        @queries = 0
        @server_errors = []
        @last_js_errors = []
      end

      # Returns the scenario part of evidence.json.
      def run
        @context.extend(Memory)
        subscribe
        events = prepared_events

        {
          "title" => @scenario.title,
          "issue" => @scenario.issue,
          "toggles" => @scenario.toggles.map { |t| { "name" => t.name.to_s, "for" => t.actor&.to_s } },
          "login" => @scenario.login&.to_s,
          "file" => @scenario.file,
          "events" => events,
        }
      end

      private

      def prepared_events
        failure = prepare
        return [preparation_event(failure)] if failure

        @scenario.events.each_with_index.map { |event, i| run_event(event, i + 1) }
      ensure
        unsubscribe
      end

      # Setup, then toggles (an actor toggle needs a remembered record), then
      # login: everything a step may rely on, in the order docs/scenarios.md
      # gives. Returns the exception when one of them raised, nil otherwise.
      def prepare
        @context.instance_exec(&@scenario.setup_block) if @scenario.setup_block
        @scenario.toggles.each { |toggle| enable_toggle(toggle) }
        @context.login_as(@context.remembered(@scenario.login)) if @scenario.login
        nil
      rescue *failure_classes => e
        e
      end

      def enable_toggle(toggle)
        if toggle.actor
          Flipper.enable_actor(toggle.name, @context.remembered(toggle.actor))
        else
          Flipper.enable(toggle.name)
        end
      end

      # A scenario whose setup failed has no steps to compare: record why, once.
      def preparation_event(error)
        {
          "type" => "setup",
          "index" => 0,
          "title" => "setup",
          "status" => "error",
          "message" => first_line(error.message),
          "error" => exception_hash(error),
        }
      end

      def run_event(event, index)
        reset_counters
        started = now
        status, message, error = execute(event)
        record = { "type" => event.type.to_s, "index" => index, "title" => event.title, "status" => status }
        record.merge!(step_details) if event.type == :step
        record["message"] = message
        record["error"] = error
        record["screenshot"] = capture(event, index)
        record["ms"] = elapsed_ms(started)
        record
      end

      # A failing verify or step is recorded, not raised: later events must
      # still run, so base and head produce comparable evidence.
      # RSpec expectation failures inherit from Exception rather than
      # StandardError, so they need rescuing by name.
      def execute(event)
        @context.instance_exec(&event.block)
        [event.type == :step ? "ok" : "pass", nil, nil]
      rescue *failure_classes => e
        status = event.type == :step ? "error" : "fail"
        [status, first_line(e.message), exception_hash(e)]
      end

      def failure_classes
        classes = [StandardError]
        if defined?(RSpec::Expectations::ExpectationNotMetError)
          classes << RSpec::Expectations::ExpectationNotMetError
        end
        classes
      end

      def step_details
        {
          "path" => current_path,
          "http_status" => http_status,
          "queries" => queries,
          "js_errors" => js_errors,
          "server_errors" => server_errors,
        }
      end

      # Cuprite/Chrome raises JavaScript errors asynchronously (Ferrum raises
      # on the main thread), so they surface inside whichever step is running.
      def js_errors
        @last_js_errors || []
      end

      def current_path
        @context.page.current_path
      rescue StandardError
        nil
      end

      # The browser reports the status of the last navigation; nil when there
      # is none to report (or the driver cannot tell).
      def http_status
        @context.page.status_code
      rescue StandardError
        nil
      end

      def capture(event, index)
        name = "s#{@index}-#{event.type}-#{index}.png"
        @context.page.save_screenshot(::File.join(@out, name), full: true)
        name
      rescue StandardError
        nil
      end

      # Counts the queries of one step, including the app server's (it runs in
      # its own thread in this process).
      def subscribe
        @sql_subscription = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
          next if IGNORED_QUERIES.include?(payload[:name])

          @lock.synchronize { @queries += 1 }
        end
        @action_subscription = ActiveSupport::Notifications.subscribe("process_action.action_controller") do |*, payload|
          next unless payload[:exception]

          error = server_error(payload)
          @lock.synchronize { @server_errors << error }
        end
      end

      def unsubscribe
        ActiveSupport::Notifications.unsubscribe(@sql_subscription) if @sql_subscription
        ActiveSupport::Notifications.unsubscribe(@action_subscription) if @action_subscription
      end

      def reset_counters
        @lock.synchronize do
          @queries = 0
          @server_errors = []
        end
        @last_js_errors = []
      end

      def queries
        @lock.synchronize { @queries }
      end

      def server_errors
        @lock.synchronize { @server_errors.dup }
      end

      def server_error(payload)
        klass, message, backtrace = payload[:exception]
        {
          "class" => klass.to_s,
          "message" => first_line(message),
          "backtrace" => app_backtrace_line(backtrace),
        }
      end

      def exception_hash(error)
        @last_js_errors = ["#{error.class}: #{first_line(error.message)}"] if js_error?(error)
        {
          "class" => error.class.name,
          "message" => first_line(error.message),
          "backtrace" => app_backtrace_line(error.backtrace),
        }
      end

      def js_error?(error)
        defined?(Ferrum::JavaScriptError) && error.is_a?(Ferrum::JavaScriptError)
      end

      def first_line(text)
        text.to_s.lines.first.to_s.strip
      end

      # The line in OFN's code that raised, or the innermost frame when the
      # exception comes from a gem or from Capybara's waiting.
      def app_backtrace_line(backtrace)
        lines = Array(backtrace)
        (lines.find { |line| line.match?(APP_PATH) } || lines.first)&.strip
      end

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      def elapsed_ms(started) = ((now - started) * 1000).round
    end
  end
end
