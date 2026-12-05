# frozen_string_literal: true

module OfnReview
  # Reads a scenario file on the host, without OFN, and returns its outline:
  # title, issue, toggles, login, and the ordered steps and verifies.
  # Blocks are recorded but never executed, so setup code does not run.
  module ScenarioOutline
    # Minimal stand-in for the in-app DSL (lib/ofnreview/app/scenario_dsl.rb).
    class Builder
      attr_reader :outline

      def initialize(title)
        @outline = { title: title, issue: nil, toggles: [], login: nil, events: [] }
      end

      def issue(number) = @outline[:issue] = number
      def toggle(name, for: nil) = @outline[:toggles] << { name: name.to_s, for: binding.local_variable_get(:for)&.to_s }
      def setup(&) = nil
      def login_as(key) = @outline[:login] = key.to_s
      def step(title, &) = @outline[:events] << { type: :step, title: title }
      def verify(title, &) = @outline[:events] << { type: :verify, title: title }
    end

    # Evaluation context for the file's top level.
    class File
      attr_reader :outlines

      def initialize = @outlines = []

      def scenario(title, &block)
        builder = Builder.new(title)
        builder.instance_eval(&block)
        @outlines << builder.outline
      end
    end

    module_function

    def load(path)
      file = File.new
      file.instance_eval(::File.read(path), path)
      file.outlines
    end
  end
end
