# frozen_string_literal: true

require "fileutils"
require "json"

require_relative "throwaway_db"
require_relative "workspace"

module OfnReview
  # Runs one scenario on one OFN ref, host side.
  #
  # Prepares a worktree of the OFN checkout at `ref` (Workspace) and a
  # throwaway database for it (ThrowawayDb, copied from the per-commit
  # template), then runs lib/ofnreview/app/scenario_spec.rb inside the worktree
  # as an OFN system spec. The spec writes evidence.json and screenshots into
  # `out`; this class reads them back. The database is dropped either way.
  class ScenarioRunner
    SPEC = File.expand_path("app/scenario_spec.rb", __dir__)

    Result = Struct.new(:evidence, :out, :ref, :sha, :stdout, :stderr, keyword_init: true) do
      def ok? = !evidence.nil?

      # Last lines of the spec process, to explain a run without evidence.
      def tail(lines = 20)
        [stdout, stderr].map(&:to_s).join.lines.last(lines).join
      end

      def scenarios = evidence ? evidence.fetch("scenarios", []) : []
    end

    def initialize(config, file:, ref:, out:)
      @config = config
      @file = File.expand_path(file)
      @ref = ref
      @out = File.expand_path(out)
    end

    def call
      raise Error, "no such scenario file: #{@file}" unless File.file?(@file)

      FileUtils.mkdir_p(@out)
      # Evidence from an earlier run in the same directory must not pass for
      # this one's: only the spec writes this file.
      FileUtils.rm_f(File.join(@out, "evidence.json"))
      workspace = Workspace.new(@config, ref: @ref, label: "scenario").create
      template = ThrowawayDb.template_for(@config, workspace)
      db = ThrowawayDb.new(@config, label: "scenario").create(template: template.name)
      begin
        compile_test_packs(workspace, db)
        result = run_spec(workspace, db)
      ensure
        db.drop
      end
      Result.new(
        evidence: read_evidence,
        out: @out, ref: @ref, sha: workspace.sha,
        stdout: result.stdout, stderr: result.stderr,
      )
    end

    private

    # Environment for an OFN process in the worktree: the throwaway database
    # (never the developer's), the scenario file and where to write evidence.
    def env(db, workspace)
      db.env.merge(
        "RAILS_ENV" => "test",
        "DISABLE_SPRING" => "1",
        "OFNREVIEW_SCENARIO" => @file,
        "OFNREVIEW_OUT" => @out,
        "OFNREVIEW_REF" => @ref,
        "OFNREVIEW_SHA" => workspace.sha
      )
    end

    # The first browser request of a fresh worktree compiles the test packs,
    # which takes minutes and would outlast Capybara's waits (the step would be
    # recorded as a pending-connection error). Compile up front instead: same
    # output as the on-demand compile, into the test env's public_output_path
    # (config/shakapacker.yml).
    def compile_test_packs(workspace, db)
      manifest = File.join(workspace.path, "public", "packs-test", "manifest.json")
      return if File.exist?(manifest)

      warn "ofnreview: compiling test assets in #{workspace.path} (once per ref, a few minutes)…"
      result = Shell.run("bundle", "exec", "rails", "shakapacker:compile",
                         chdir: workspace.path, env: env(db, workspace))
      return if result.ok?

      raise Error, "asset compile failed in #{workspace.path}: #{result.stderr.lines.last(5).join}"
    end

    def run_spec(workspace, db)
      Shell.run("bundle", "exec", "rspec", SPEC, "--no-color",
                chdir: workspace.path, env: env(db, workspace))
    end

    def read_evidence
      path = File.join(@out, "evidence.json")
      return nil unless File.exist?(path)

      JSON.parse(File.read(path, encoding: "UTF-8"))
    rescue JSON::ParserError
      nil
    end
  end
end
