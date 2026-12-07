# frozen_string_literal: true

require "fileutils"

module OfnReview
  # A detached git worktree of the OFN checkout at a given ref.
  #
  # Lets ofnreview build base and head side by side without touching the
  # developer's checkout. Shares what is safe to share:
  # - node_modules (symlink; identical when yarn.lock is unchanged)
  # - .env files (copied, read-only use)
  # Gems come from the same Ruby installation (same Gemfile.lock most of the time).
  class Workspace
    attr_reader :path, :ref, :sha

    SHARED_ENV_FILES = %w[.env .env.development .env.test .env.development.local .env.test.local].freeze

    def initialize(config, ref:, label:)
      @config = config
      @ref = ref
      @git = Git.new(config.ofn_dir)
      @sha = @git.git!("rev-parse", "#{ref}^{commit}").strip
      @path = File.join(config.home, "worktrees", "#{label}-#{@sha[0, 10]}")
    end

    def create
      unless File.directory?(@path)
        FileUtils.mkdir_p(File.dirname(@path))
        @git.git!("worktree", "add", "--detach", "--force", @path, @sha)
      end
      share_files
      preflight!
      self
    end

    # Old refs can pin a Ruby or gems this machine does not have (OFN moved
    # from Ruby 3.4 to 4.0 in late 2026). Say so plainly instead of failing
    # later inside a schema load with a bundler backtrace.
    def preflight!
      want = File.read(File.join(@path, ".ruby-version")).strip
      have = run("ruby", "-e", "print RUBY_VERSION")
      unless have.ok? && have.out == want
        raise Error, "#{@ref} (#{@sha[0, 10]}) needs Ruby #{want}, not installed here. " \
                     "Use a ref based on current #{@config.base_ref}, or install that Ruby (rbenv install #{want})."
      end
      check = run("bundle", "check")
      return if check.ok?

      missing = "#{check.stdout}\n#{check.stderr}".lines.map(&:strip).reject(&:empty?).first(4).join(" ")
      raise Error, "#{@ref} (#{@sha[0, 10]}) needs gems that are not installed (`bundle check` in #{@path}): " \
                   "#{missing}"
    end

    def remove
      @git.git("worktree", "remove", "--force", @path)
      FileUtils.rm_rf(@path) if File.directory?(@path) && @path.start_with?(File.join(@config.home, "worktrees"))
    end

    def git = Git.new(@path)

    # Run a command inside the worktree with OFN's own bundle.
    def run(*cmd, env: {}) = Shell.run(*cmd, chdir: @path, env: env)

    # The first browser request of a fresh worktree compiles the test packs,
    # which takes minutes and outlasts Capybara's waits. Compile up front
    # instead, into the test env's public_output_path (config/shakapacker.yml).
    # `env` must point the app at a throwaway database (RAILS_ENV=test).
    def compile_test_packs(env)
      manifest = File.join(@path, "public", "packs-test", "manifest.json")
      return if File.exist?(manifest)

      warn "ofnreview: compiling test assets in #{@path} (once per tree, a few minutes)…"
      result = run("bundle", "exec", "rails", "shakapacker:compile", env: env)
      return if result.ok?

      output = "#{result.stdout}\n#{result.stderr}".lines.map(&:rstrip).reject(&:empty?)
      cause = output.find { |l| l.match?(/ERROR|Error|error/) } || output.last
      hint = node_modules_shared? ? "" : " (node_modules is shared from #{@config.ofn_dir}, whose yarn.lock differs)"
      raise Error, "asset compile failed in #{@path}: #{cause}#{hint}"
    end

    def node_modules_shared?
      main = File.join(@config.ofn_dir, "yarn.lock")
      mine = File.join(@path, "yarn.lock")
      File.exist?(main) && File.exist?(mine) && File.read(main) == File.read(mine)
    end

    private

    def share_files
      SHARED_ENV_FILES.each do |name|
        src = File.join(@config.ofn_dir, name)
        dst = File.join(@path, name)
        FileUtils.cp(src, dst) if File.exist?(src) && !File.exist?(dst)
      end

      target = File.join(@path, "node_modules")
      return if File.exist?(target) || File.symlink?(target)
      return File.symlink(File.join(@config.ofn_dir, "node_modules"), target) if node_modules_shared?

      install_node_modules(target)
    end

    # yarn.lock differs from the checkout's: install this tree's own packages
    # from yarn's offline cache, inside the worktree only (authorized by
    # Nicolas, 5 Dec 2026). If the cache lacks a package, fall back to sharing
    # the checkout's node_modules and say so.
    def install_node_modules(target)
      warn "ofnreview: yarn.lock differs from the checkout; installing JS packages offline in #{@path}…"
      result = run("yarn", "install", "--frozen-lockfile", "--offline", "--non-interactive", "--silent")
      return if result.ok?

      FileUtils.rm_rf(target) if File.directory?(target) && target.start_with?(File.join(@config.home, "worktrees"))
      warn "ofnreview: offline yarn install failed (#{result.stderr.lines.find { |l| l.include?('error') }&.strip}); " \
           "sharing the checkout's node_modules instead"
      File.symlink(File.join(@config.ofn_dir, "node_modules"), target)
    end
  end
end
