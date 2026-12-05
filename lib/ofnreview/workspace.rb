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
      self
    end

    def remove
      @git.git("worktree", "remove", "--force", @path)
      FileUtils.rm_rf(@path) if File.directory?(@path) && @path.start_with?(File.join(@config.home, "worktrees"))
    end

    def git = Git.new(@path)

    # Run a command inside the worktree with OFN's own bundle.
    def run(*cmd, env: {}) = Shell.run(*cmd, chdir: @path, env: env)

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
      return if File.exist?(target) || !node_modules_shared?

      File.symlink(File.join(@config.ofn_dir, "node_modules"), target)
    end
  end
end
