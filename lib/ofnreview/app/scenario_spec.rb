# frozen_string_literal: true

# The spec OFN runs for `ofnreview scenario run`: one `type: :system` example
# per scenario in OFNREVIEW_SCENARIO, writing OFNREVIEW_OUT/evidence.json and
# one screenshot per step and per verify.
#
# The host (lib/ofnreview/scenario_runner.rb) runs this file with
# `bundle exec rspec <absolute path>` inside an OFN worktree, so it uses OFN's
# own Capybara, Cuprite, factories and login handling. Nothing is added to the
# OFN repo.
#
# A failing verify or a raising step is recorded, never raised: the exit status
# stays 0 so base and head can be compared. Only a scenario file that cannot be
# loaded fails the run.
require "system_helper"
require "json"
require "fileutils"

require_relative "scenario_dsl"

module OfnReview
  module ScenarioDSL
    # Collects the evidence of every scenario of one run and writes it after
    # each one, so a crash late in the run keeps what already ran.
    class EvidenceFile
      def initialize(path, meta)
        @path = path
        @meta = meta
        @scenarios = []
      end

      def add(scenario)
        @scenarios << scenario
        write
      end

      def write
        File.write(@path, "#{JSON.pretty_generate(@meta.merge("scenarios" => @scenarios))}\n")
      end
    end
  end
end

scenario_file = ENV.fetch("OFNREVIEW_SCENARIO")
out_dir = ENV.fetch("OFNREVIEW_OUT")
FileUtils.mkdir_p(out_dir)

scenarios = OfnReview::ScenarioDSL.load_file(scenario_file)

# Unknown Flipper features are a mistake in the scenario file: fail before
# running anything, the way OFN's own `feature:` metadata does (spec_helper.rb).
scenarios.each do |scenario|
  scenario.toggles.each do |toggle|
    next if OpenFoodNetwork::FeatureToggle::CURRENT_FEATURES.key?(toggle.name.to_s)

    raise ArgumentError, "#{scenario.title}: unknown feature toggle #{toggle.name.inspect} " \
                         "(see OpenFoodNetwork::FeatureToggle::CURRENT_FEATURES)"
  end
end

OFNREVIEW_EVIDENCE = OfnReview::ScenarioDSL::EvidenceFile.new(
  File.join(out_dir, "evidence.json"),
  {
    "ref" => ENV["OFNREVIEW_REF"],
    "sha" => ENV["OFNREVIEW_SHA"],
    "file" => scenario_file,
  }
)

RSpec.describe "ofnreview scenarios" do
  scenarios.each_with_index do |scenario, index|
    it scenario.title, type: :system do
      evidence = OfnReview::ScenarioDSL::Executor.new(scenario, context: self, out: out_dir, index: index + 1).run
      OFNREVIEW_EVIDENCE.add(evidence)
    end
  end
end
