# frozen_string_literal: true

require "fileutils"
require "json"
require "set"
require_relative "finding"
require_relative "git"
require_relative "workspace"
require_relative "throwaway_db"

module OfnReview
  # Measured check on a PR: does each spec it adds or changes bite?
  #
  # Two worktrees of the OFN checkout are built from the same commit (head):
  # - head: the PR as pushed;
  # - reverted: the same tree with every changed non-spec file restored to the
  #   merge-base version: "the PR's tests without the PR's fix".
  #
  # Both run the changed spec files against throwaway databases copied from
  # one schema-loaded template. An example that passes in head and fails in
  # reverted bites: it tests the change. An example that passes in both
  # without existing at the merge base does not test the change (a warning).
  class Prove
    # Spec files worth proving: `*_spec.rb` under spec/ or engines/*/spec/,
    # minus the directories that hold support code rather than examples.
    SPEC_FILE = %r{\A(?:spec|engines/[^/]+/spec)/.+_spec\.rb\z}
    SUPPORT_DIR = %r{\A(?:spec|engines/[^/]+/spec)/(?:support|factories|system/support)/}

    # The reverted tree keeps these at head, so the specs run against the code
    # and schema the PR ships, and a reverted failure means behaviour, not
    # fixtures or missing columns.
    KEPT_PREFIXES = ["spec/", "db/migrate/", "config/locales/"].freeze
    KEPT_FILES = ["db/schema.rb"].freeze

    LABELS = { bites: "bites", no_bite: "no-bite", broken: "broken", unchanged: "unchanged",
               pending: "pending", unproven: "unproven", environment: "environment",
               pre_existing: "pre-existing", accepted: "accepted" }.freeze
    LABEL_ORDER = LABELS.keys.freeze

    # Failures that say something about this machine, not about the PR: a
    # port held by another process, a browser that timed out on a cold start,
    # a service that is down. A failing example is rerun once; if it still
    # fails with one of these, it is reported as `environment`, not `broken`.
    ENVIRONMENT_ERRORS = {
      "Errno::EADDRINUSE" => "a port the spec needs is already in use",
      "Ferrum::PendingConnectionsError" => "the browser timed out waiting for the page (often a cold start)",
      "Ferrum::TimeoutError" => "the browser timed out",
      "Ferrum::ProcessTimeoutError" => "Chrome did not start in time",
      "Ferrum::DeadBrowserError" => "Chrome crashed",
      "Net::ReadTimeout" => "a network read timed out",
      "PG::ConnectionBad" => "PostgreSQL is not reachable",
      "ActiveRecord::ConnectionNotEstablished" => "PostgreSQL is not reachable",
      "Redis::CannotConnectError" => "Redis is not reachable",
      "RedisClient::CannotConnectError" => "Redis is not reachable",
    }.freeze

    def self.environmental?(example)
      return false unless example && example.status == "failed"

      ENVIRONMENT_ERRORS.key?(example.exception.to_s) || example.error.to_s.include?(MISSING_ASSETS)
    end

    def self.spec_file?(path) = path.match?(SPEC_FILE) && !path.match?(SUPPORT_DIR)
    def self.kept?(path) = KEPT_FILES.include?(path) || KEPT_PREFIXES.any? { |prefix| path.start_with?(prefix) } ||
                           path.match?(%r{\Aengines/[^/]+/spec/})

    # One example, after reruns: passes in head and fails in reverted = it
    # tests the change. `head` and `reverted` are Run::Example or nil. `new` is
    # true, false, or nil when the merge-base version of its file could not be
    # listed (then the example is reported as unchanged, not as no-bite).
    # `accepted`: the author declared it a "nothing changed" guard.
    def self.verdict(head:, reverted:, new:, accepted: false)
      return :unproven if head.nil?
      return :pending if head.status == "pending"
      return head_failure(head, reverted, new) if head.status == "failed"
      return :unproven if reverted.nil? || environmental?(reverted)
      return :bites if reverted.status == "failed"
      return :unproven unless reverted.status == "passed"
      return :unchanged unless new

      accepted ? :accepted : :no_bite
    end

    # A failure with the fix: this machine, an old failure, or the PR.
    # Biased towards `broken`: a false alarm costs a rerun, a hidden
    # regression costs a production bug.
    def self.head_failure(head, reverted, new)
      if environmental?(head)
        # Same kind of error without the fix (a busy port fails both trees):
        # this machine. Passing without the fix: the change may cause it
        # (a slow page, a new bind). Reported as broken, with an explanation.
        return reverted&.status == "passed" ? :broken : :environment
      end
      return :pre_existing if new == false && same_failure?(head, reverted)

      :broken
    end

    # Same exception class and same first message line, once numbers that
    # vary between runs (ids, ports, addresses, timings) are blanked.
    def self.same_failure?(head, reverted)
      return false unless reverted&.status == "failed" && reverted.exception == head.exception

      a = failure_text(head.error)
      b = failure_text(reverted.error)
      a.empty? || b.empty? || a == b
    end

    def self.failure_text(message) = message.to_s.gsub(/0x\h+|\d+/, "#").strip

    # Status strings only (kept for callers and tests that have no examples).
    def self.classify(head_status:, reverted_status:, new:)
      head = Run::Example.new(status: head_status)
      reverted = reverted_status && Run::Example.new(status: reverted_status)
      verdict(head: head, reverted: reverted, new: new)
    end

    # The examples of one RSpec run, parsed from `--format json`.
    class Run
      # `retried`: failed first, then rerun once (status is the rerun's);
      # `first_error`: the exception of the first attempt.
      Example = Struct.new(:id, :full_description, :status, :path, :line, :error, :exception, :retried,
                           :first_error, keyword_init: true)

      attr_reader :examples, :load_errors, :duration, :output, :messages

      def self.parse(text, output: nil, duration: nil)
        data = JSON.parse(text)
        examples = data.fetch("examples", []).map do |ex|
          Example.new(id: ex["id"],
                      full_description: normalize(ex["full_description"].to_s),
                      status: ex["status"].to_s,
                      exception: ex.dig("exception", "class"),
                      path: example_file(ex),
                      line: (ex["line_number"] if ex["file_path"].to_s.delete_prefix("./") == example_file(ex)),
                      error: ex.dig("exception", "message").to_s.lines.first&.strip)
        end
        summary = data.fetch("summary", {})
        new(examples: merge_composed(examples), load_errors: summary["errors_outside_of_examples_count"].to_i,
            duration: duration || summary["duration"].to_f, output: output,
            messages: Array(data["messages"]).map { |m| strip_color(m) })
      end

      # The spec file an example belongs to. `file_path` is where the example
      # block was defined, which for rswag's `run_test!` is inside the gem;
      # the example id ("./spec/x_spec.rb[1:2:1]") always names the spec file.
      def self.example_file(ex)
        from_id = ex["id"].to_s[/\A(.+?_spec\.rb)\[/, 1]
        (from_id || ex["file_path"]).to_s.delete_prefix("./")
      end

      # A real run reports an example with several expectations once per
      # expectation ("... is expected to raise ..."); a dry run lists it once,
      # without the suffix. Comparing descriptions without the suffix lets a
      # merge-base listing match the examples that actually ran.
      def self.normalize(description)
        description.strip.gsub(/\s+/, " ").sub(/\s+is expected (?:not )?to\b.*\z/, "")
      end

      # Keep one entry per example, with the worst status when it was split.
      def self.merge_composed(examples)
        examples.group_by { |e| [e.path, e.full_description] }.map do |_, group|
          group.find { |e| e.status == "failed" } || group.first
        end
      end

      # RSpec never produced a JSON report: it did not start (bad bundle, load
      # error, missing database...). The output says why.
      def self.failed(output:, duration: 0.0)
        new(examples: [], load_errors: 0, duration: duration, output: output, parsed: false)
      end

      def self.strip_color(text) = text.gsub(/\e\[[\d;]*m/, "")

      # One aborted run plus re-runs of the files it never got to.
      def self.merge(runs)
        parsed = runs.select(&:parsed?)
        new(examples: parsed.flat_map(&:examples),
            load_errors: parsed.sum(&:load_errors),
            duration: runs.sum(&:duration),
            output: runs.map(&:output).join("\n"),
            messages: parsed.flat_map(&:messages),
            parsed: runs.first.parsed?)
      end

      def initialize(examples:, load_errors: 0, duration: 0.0, output: nil, messages: [], parsed: true)
        @examples = examples
        @load_errors = load_errors
        @duration = duration
        @output = output.to_s
        @messages = messages
        @parsed = parsed
      end

      def parsed? = @parsed

      # Replace failed examples by their rerun result (matched by file and
      # description), keeping the first attempt's error for the report.
      def apply_rerun(rerun)
        return self unless rerun&.parsed?

        by_id = rerun.examples.select(&:id).to_h { |e| [e.id, e] }
        by_name = rerun.examples.to_h { |e| [[e.path, e.full_description], e] }
        @examples = @examples.map do |e|
          # Prefer the id: loops can give several examples the same description.
          second = (e.id && by_id[e.id]) || by_name[[e.path, e.full_description]]
          next e unless e.status == "failed" && second

          second.dup.tap do |r|
            r.retried = true
            r.first_error = "#{e.exception}: #{e.error}"
            r.line ||= e.line
          end
        end
        @index = nil
        self
      end
      def for_file(path) = examples.select { |e| e.path == path }

      # RSpec aborts the run when a spec file does not load, and says which one.
      def loaded_with_error?(path)
        messages.any? { |m| m.include?("loading ./#{path}.") || m.include?("loading #{path}.") }
      end

      # "NameError: uninitialized constant WebhookSignature", for a report.
      def error_at(path)
        message = messages.find { |m| m.include?("loading ./#{path}.") || m.include?("loading #{path}.") }
        return nil unless message

        lines = message.lines.map(&:strip).reject(&:empty?)
        index = lines.index { |line| line.match?(/\A[A-Z]\w*(?:::\w+)*:\z/) }
        index ? [lines[index], lines[index + 1]].compact.join(" ") : lines.first
      end

      # full_description => example, for matching examples between runs.
      def index = @index ||= examples.group_by(&:path).transform_values { |list| list.to_h { |e| [e.full_description, e] } }
    end

    RSPEC_ENV = { "RAILS_ENV" => "test", "DISABLE_SPRING" => "1" }.freeze

    # Spec types that render layouts or drive a browser, so need compiled packs.
    NEEDS_ASSETS = %r{/(system|views|requests|features|components)/}
    MISSING_ASSETS = "Shakapacker manifest file not found"

    attr_reader :config, :base, :head

    def initialize(config, base: nil, head: nil, specs: [], keep: false, format: :text, io: $stdout,
                   accept_no_bite: [])
      @config = config
      @base = base || config.base_ref
      @head = head
      @only_specs = specs.map { |s| s.delete_prefix("./") }
      @keep = keep
      @format = format
      @io = io
      @worktrees = []
      @databases = []
      @results = {} # path => { counts:, examples: [] }, for --format json
      @accepted = accept_no_bite.map { |a| a.delete_prefix("./") }
    end

    # Runs the proof, prints the report and returns the exit status:
    # 1 when an example fails with the fix, 0 otherwise.
    def call
      git = Git.new(@config.ofn_dir)
      raise Error, "#{@config.ofn_dir} is not a git checkout (set OFN_DIR)" unless git.repo?
      raise Error, "unknown ref #{@base}; run `git fetch upstream`" unless git.ref_exists?(@base)

      head_ref = @head || "HEAD"
      raise Error, "unknown ref #{head_ref}; fetch it first (git fetch origin pull/N/head)" unless git.ref_exists?(head_ref)

      diff = git.branch_diff(@base, head: head_ref, working: false)
      specs = changed_specs(diff)
      return nothing_to_prove(git, head_ref) if specs.empty?

      started = Time.now
      findings = prove(git, head_ref, diff, specs)
      elapsed = Time.now - started
      title = "ofnreview prove (#{@head_sha[0, 10]} vs #{@merge_base[0, 10]}, " \
              "#{specs.size} spec file(s), #{duration(elapsed)})"
      report = Report.new(findings, title: title)
      @io.puts(@format == :json ? JSON.pretty_generate(structured(report, elapsed)) : report.public_send(@format))
      report.counts[:error].positive? ? 1 : 0
    ensure
      cleanup
    end

    private

    def nothing_to_prove(git, head_ref)
      filter = @only_specs.empty? ? "" : " among #{@only_specs.join(', ')}"
      @io.puts "ofnreview prove: no added or modified spec file#{filter} " \
               "(#{git.merge_base(@base, head_ref)[0, 10]}..#{resolve(git, head_ref)[0, 10]}); nothing to prove"
      0
    end

    def prove(git, head_ref, diff, specs)
      @merge_base = git.merge_base(@base, head_ref)
      findings = []

      reports = File.join(@config.home, "runs", "prove-#{resolve(git, head_ref)[0, 10]}")
      FileUtils.mkdir_p(reports)
      # Reports from an earlier run on the same head would mix with this one.
      FileUtils.rm_f(Dir[File.join(reports, "*.json")])

      head_ws = workspace(head_ref, "prove-head")
      @head_sha = head_ws.sha
      findings << finding(:info, "head #{@head_sha} (#{head_ref}); base #{@merge_base} " \
                                 "(merge base of #{@base} and #{head_ref})")
      findings << committed_state_note(git) unless @head

      reverted_ws = workspace(head_ref, "prove-reverted", fresh: true)
      revert!(reverted_ws, diff)
      base_ws = workspace(@merge_base, "prove-base")

      template = ThrowawayDb.template_for(@config, head_ws)
      head_db = database("prove-head", template)
      revert_db = database("prove-reverted", template)
      if specs.any? { |path| path.match?(NEEDS_ASSETS) }
        # Each tree compiles its own assets: the reverted tree may revert JS.
        head_ws.compile_test_packs(head_db.env.merge(RSPEC_ENV))
        reverted_ws.compile_test_packs(revert_db.env.merge(RSPEC_ENV))
      end
      head_run = run_with_assets(head_ws, head_db, specs, reports, "head")
      revert_run = run_with_assets(reverted_ws, revert_db, specs, reports, "reverted")
      # Rerun once what could be noise: every failure with the fix, and
      # environment-looking failures without it (others are the expected bites).
      rerun!(head_ws, head_db, head_run, reports, "head-rerun") { |e| e.status == "failed" }
      # Other reverted failures are not rerun: they are the expected bites, and
      # rerunning them would double the slow leg. A flaky one can therefore
      # count as a bite.
      rerun!(reverted_ws, revert_db, revert_run, reports, "reverted-rerun") { |e| self.class.environmental?(e) }
      base_lists, base_note = base_examples(base_ws, database("prove-base", template), specs, reports, git)

      findings << finding(:info, "rspec: head #{duration(head_run.duration)}, " \
                                 "reverted #{duration(revert_run.duration)}, " \
                                 "base listing (dry run, names only) #{duration(@base_listing_time.to_f)}; " \
                                 "raw reports in #{reports}")
      findings << base_note if base_note
      findings.concat(evaluate(specs, head_run, revert_run, base_lists))
      findings << kept_note if @keep
      findings
    end

    def committed_state_note(git)
      finding(:info, "head is the OFN checkout HEAD (#{git.branch}, #{resolve(git, 'HEAD')[0, 10]}): " \
                     "committed state only, uncommitted changes are not proved")
    end

    # Added, modified or renamed spec files, restricted to --spec when given.
    def changed_specs(diff)
      paths = diff.files.select { |f| self.class.spec_file?(f.path) && !f.deleted? }.map(&:path)
      return paths if @only_specs.empty?

      paths & @only_specs
    end

    def workspace(ref, label, fresh: false)
      ws = Workspace.new(@config, ref: ref, label: label)
      ws.remove if fresh && File.directory?(ws.path)
      @worktrees << ws
      ws.create
    end

    def database(label, template)
      db = ThrowawayDb.new(@config, label: label).create(template: template.name)
      @databases << db
      db
    end

    # Restore every changed file outside the kept list to its merge-base
    # version: "the PR's tests without the PR's fix".
    def revert!(workspace, diff)
      restore, delete = revert_plan(diff)
      workspace.git.git!("checkout", @merge_base, "--", *restore) unless restore.empty?
      delete.each { |path| FileUtils.rm_rf(File.join(workspace.path, path)) }
    end

    # Paths to take from the merge base (modified, deleted, renamed away) and
    # paths to delete (added, renamed to), for the reverted tree.
    def revert_plan(diff)
      changes = diff.files.reject { |f| self.class.kept?(f.path) }
      restore = changes.reject(&:added?).map { |f| f.status == :renamed ? f.old_path : f.path }
      delete = changes.select { |f| f.added? || f.status == :renamed }.map(&:path)
      [restore, delete]
    end

    def rerun!(workspace, db, run, reports, prefix, &select)
      ids = run.examples.select(&select).filter_map(&:id)
      return if ids.empty?

      run.apply_rerun(run_rspec(workspace, db, ids, File.join(reports, "#{prefix}.json")))
    end

    # Any spec can render a layout; if packs turn out to be missing, compile
    # them and run again rather than report the examples as broken.
    def run_with_assets(workspace, db, specs, reports, prefix)
      run = run_all(workspace, db, specs, reports, prefix)
      return run unless run.examples.any? { |e| e.error.to_s.include?(MISSING_ASSETS) }

      workspace.compile_test_packs(db.env.merge(RSPEC_ENV))
      run_all(workspace, db, specs, reports, prefix)
    end

    # RSpec aborts a whole run when one spec file does not load. Re-run the
    # files that produced no example on their own, so one file that cannot
    # load does not hide the result for the others.
    def run_all(workspace, db, specs, reports, prefix, dry_run: false)
      run = run_rspec(workspace, db, specs, File.join(reports, "#{prefix}.json"), dry_run: dry_run)
      return run unless run.parsed? && run.load_errors.positive?

      missing = specs.reject { |path| run.loaded_with_error?(path) || run.for_file(path).any? }
      return run if missing.empty?

      retries = missing.each_with_index.map do |path, index|
        out = File.join(reports, "#{prefix}-#{index + 1}.json")
        run_rspec(workspace, db, [path], out, dry_run: dry_run)
      end
      Run.merge([run, *retries])
    end

    def run_rspec(workspace, db, specs, out_path, dry_run: false)
      args = ["bundle", "exec", "rspec", "--format", "json", "--out", out_path]
      args << "--dry-run" if dry_run
      started = Time.now
      result = workspace.run(*args, *specs, env: db.env.merge(RSPEC_ENV))
      elapsed = Time.now - started
      return Run.failed(output: output_tail(result), duration: elapsed) unless File.exist?(out_path)

      Run.parse(File.read(out_path), output: output_tail(result), duration: elapsed)
    rescue JSON::ParserError
      Run.failed(output: "#{output_tail(result)}\n#{out_path} is not valid JSON", duration: elapsed)
    end

    # full_description sets of the merge-base version of each spec file:
    # :all_new for files the branch adds, :unknown when the listing failed.
    def base_examples(workspace, db, specs, tmp, git)
      existing = specs.select { |path| !git.show(@merge_base, path).nil? }
      lists = specs.to_h { |path| [path, existing.include?(path) ? Set.new : :all_new] }
      return [lists, nil] if existing.empty?

      started = Time.now
      run = run_all(workspace, db, existing, tmp, "base-listing", dry_run: true)
      @base_listing_time = Time.now - started
      unless run.parsed? && run.load_errors.zero?
        return [lists.transform_values { :unknown },
                finding(:warn, "could not list the examples at the merge base: new examples are reported as " \
                               "unchanged, so no-bite specs in these files are missed",
                        hint: failure_tail(run.output))]
      end

      existing.each do |path|
        lists[path] = if run.loaded_with_error?(path)
                        :unknown
                      else
                        run.for_file(path).map(&:full_description).to_set
                      end
      end
      unknown = lists.select { |_, list| list == :unknown }.keys
      return [lists, nil] if unknown.empty?

      [lists, finding(:warn, "could not list the examples at the merge base of #{unknown.join(', ')}: " \
                             "new examples there are reported as unchanged, so no-bite specs are missed",
                      hint: failure_tail(run.output))]
    end

    def evaluate(specs, head_run, revert_run, base_lists)
      findings = []
      unless head_run.parsed?
        findings << finding(:error, "the specs did not run with the fix", hint: failure_tail(head_run.output))
        return findings
      end
      if head_run.load_errors.positive?
        findings << finding(:error, "#{head_run.load_errors} spec file(s) failed to load with the fix",
                            hint: failure_tail(head_run.output))
      end
      unless revert_run.parsed?
        findings << finding(:warn, "the specs did not run without the fix: nothing is proved",
                            hint: failure_tail(revert_run.output))
      end
      if revert_run.parsed?
        # Load errors of a changed spec file are reported with that file: the
        # spec cannot pass without the fix. Remaining ones are not attributable.
        attributed = specs.count { |path| revert_run.loaded_with_error?(path) }
        if revert_run.load_errors > attributed
          findings << finding(:warn, "#{revert_run.load_errors} spec file(s) failed to load without the fix: " \
                                     "examples that did not run are not proved",
                              hint: failure_tail(revert_run.output))
        end
      end

      findings + specs.flat_map { |path| file_findings(path, head_run, revert_run, base_lists[path]) }
    end

    def file_findings(path, head_run, revert_run, base_list)
      examples = head_run.for_file(path)
      if revert_run.loaded_with_error?(path)
        @results[path] = { counts: { bites: examples.size }, examples: [], load_error: revert_run.error_at(path) }
        return [load_error_summary(path, examples.size, revert_run.error_at(path))]
      end

      reverted = revert_run.index[path] || {}
      counts = Hash.new(0)
      findings = []

      examples.each do |example|
        new = self.class.new_example?(base_list, example.full_description)
        other = reverted[example.full_description]
        verdict = self.class.verdict(head: example, reverted: other, new: new, accepted: accepted?(path, example))
        counts[verdict] += 1
        counts[:flaky] += 1 if example.retried && example.status == "passed"
        (@results[path] ||= { counts: counts, examples: [] })[:examples] << {
          status: LABELS[verdict], location: example.line ? "#{path}:#{example.line}" : path,
          description: example.full_description,
          new: new, error: example.error, exception: example.exception,
          flaky: example.retried && example.status == "passed" ? example.first_error : nil
        }.compact
        findings.concat([example_finding(path, example, verdict, new, other), flaky_finding(path, example)].compact)
      end

      @results[path] ||= { counts: counts, examples: [] }
      [file_summary(path, examples.size, counts)] + findings
    end

    def accepted?(path, example)
      @accepted.include?("#{path}:#{example.line}") || @accepted.include?(example.full_description)
    end

    def flaky_finding(path, example)
      return nil unless example.retried && example.status == "passed"

      finding(:info, "failed once, passed on rerun (cold start or flaky): #{example.full_description}",
              path: path, line: example.line, hint: "First attempt: #{example.first_error}")
    end

    # Machine-readable result (`--format json`), read by `ofnreview brief`.
    def structured(report, elapsed)
      specs = @results.map do |path, r|
        LABELS.to_h { |key, label| [label.tr("-", "_"), r[:counts][key].to_i] }
          .merge("flaky" => r[:counts][:flaky].to_i, "file" => path, "load_error" => r[:load_error])
      end
      keys = LABELS.values.map { |label| label.tr("-", "_") } + ["flaky"]
      totals = keys.to_h { |key| [key, specs.sum { |row| row[key].to_i }] }
      interesting = @results.values.flat_map { |r| r[:examples] }
        .reject { |e| %w[unchanged bites].include?(e[:status]) && !e[:new] && !e[:flaky] }
      {
        "head" => @head_sha, "merge_base" => @merge_base, "base" => @base, "seconds" => elapsed.round,
        "totals" => totals, "specs" => specs,
        "examples" => interesting.map { |e| e.transform_keys(&:to_s) },
        "findings" => JSON.parse(report.json)["findings"]
      }
    end

    # true/false when the merge-base version of the file is known, nil when it
    # is not (the example is then reported as unchanged).
    def self.new_example?(base_list, description)
      case base_list
      when :all_new then true
      when :unknown, nil then nil
      else !base_list.include?(description)
      end
    end

    # The spec file needs code the fix adds just to load: every example needs it.
    def load_error_summary(path, total, error)
      finding(:info, "#{total} example(s): #{total} bites; it does not load without the fix (#{error})",
              path: path, hint: "The file references code only the branch adds.")
    end

    def file_summary(path, total, counts)
      parts = LABEL_ORDER.filter_map { |verdict| "#{counts[verdict]} #{LABELS[verdict]}" if counts[verdict].positive? }
      parts << "#{counts[:flaky]} passed only on rerun" if counts[:flaky].positive?
      finding(:info, "#{total} example(s): #{parts.empty? ? 'no example ran' : parts.join(', ')}", path: path)
    end

    def example_finding(path, example, verdict, new, reverted = nil)
      case verdict
      when :broken
        hint = "#{example.exception}: #{example.error}"
        if self.class.environmental?(example)
          hint += ". This kind of error often comes from the machine, but the example passes without the " \
                  "fix, so the change may cause it (a slower page, a new port bind). Rerun prove to confirm."
        end
        finding(:error, "fails with the fix: #{example.full_description}",
                path: path, line: example.line, hint: hint)
      when :environment
        finding(:warn, "could not run on this machine (#{ENVIRONMENT_ERRORS.fetch(example.exception.to_s, 'test assets missing')}), " \
                       "not a result about the PR: #{example.full_description}",
                path: path, line: example.line, hint: environment_hint(example))
      when :pre_existing
        finding(:warn, "fails without the PR too (same #{example.exception}): #{example.full_description}",
                path: path, line: example.line,
                hint: "Same error without the PR's code, so probably not caused by it; check on master or CI. " \
                      "With the fix: #{example.error} Without: #{reverted&.error}")
      when :accepted
        finding(:info, "passes without the fix, accepted by the author as a guard: #{example.full_description}",
                path: path, line: example.line)
      when :no_bite
        key = example.line ? "#{path}:#{example.line}" : "\"#{example.full_description}\""
        hint = "Make the example fail without the change, or drop it. If it guards behaviour that must " \
               "stay the same, accept it with --accept-no-bite #{key} and say why in the PR."
        if example.full_description.match?(/\b(404|401|403|not found|unauthori[sz]ed|forbidden)\b/i)
          hint = "Without the fix this request is refused too (a missing route also answers 404). " \
                 "Make it pass for the reason under test, e.g. pair it with an allowed request " \
                 "that the fix makes succeed, or assert the response body."
        end
        finding(:warn, "passes without the fix: it does not test the change: #{example.full_description}",
                path: path, line: example.line, hint: hint)
      when :unproven
        if self.class.environmental?(reverted)
          return finding(:warn, "not proved: without the fix it could not run on this machine " \
                                "(#{reverted.exception}): #{example.full_description}",
                         path: path, line: example.line, hint: environment_hint(reverted))
        end

        finding(:warn, "not proved: did not run without the fix: #{example.full_description}",
                path: path, line: example.line,
                hint: "The reverted run stopped before running it; see the load or setup errors in this report.")
      when :pending
        return nil unless new

        finding(:warn, "new example is pending: it tests nothing yet: #{example.full_description}",
                path: path, line: example.line)
      end
    end

    # For a busy port, say which process holds it.
    def environment_hint(example)
      text = "#{example.exception}: #{example.error}"
      port = example.error.to_s[/port (\d+)/, 1]
      holder = port && port_holder(port)
      holder ? "#{text}. Port #{port} is held by #{holder}; stop it and rerun." : text
    end

    def port_holder(port)
      line = Shell.run("ss", "-ltnpH", "sport = :#{port}").out.lines.first.to_s
      pid = line[/pid=(\d+)/, 1]
      return nil unless pid

      command = Shell.run("ps", "-o", "args=", "-p", pid).out[0, 80]
      cwd = File.readlink("/proc/#{pid}/cwd") rescue nil # rubocop:disable Style/RescueModifier
      cwd = cwd&.sub(Dir.home, "~")
      details = [command, cwd && "in #{cwd}"].reject { |d| d.nil? || d.empty? }.join(", ")
      details.empty? ? "pid #{pid}" : "pid #{pid} (#{details})"
    end

    def kept_note
      names = @databases.map(&:name).join(", ")
      paths = @worktrees.map(&:path).join(", ")
      finding(:info, "kept (--keep): databases #{names}; worktrees #{paths}")
    end

    def cleanup
      return if @keep

      @databases.reverse_each do |db|
        db.drop
      rescue StandardError => e
        @io.puts "ofnreview prove: could not drop #{db.name}: #{e.message}"
      end
      @worktrees.reverse_each do |ws|
        ws.remove
      rescue StandardError => e
        @io.puts "ofnreview prove: could not remove #{ws.path}: #{e.message}"
      end
    end

    def finding(severity, message, path: nil, line: nil, hint: nil)
      Finding.new(check: "prove", severity: severity, message: message, path: path, line: line, hint: hint)
    end

    def resolve(git, ref) = git.git!("rev-parse", "#{ref}^{commit}").strip

    def output_tail(result) = "#{result.stdout}\n#{result.stderr}".strip

    def failure_tail(output) = output.to_s.lines.last(8).join.strip

    def duration(seconds)
      seconds = seconds.to_f
      seconds < 60 ? "#{seconds.round(1)}s" : "#{(seconds / 60).floor}m#{(seconds % 60).round}s"
    end
  end
end
