# frozen_string_literal: true

require "open3"

module OfnReview
  # Runs external commands. Never goes through a shell: arguments are passed
  # as an array, so file names with spaces or quotes are safe.
  module Shell
    Result = Struct.new(:stdout, :stderr, :status, keyword_init: true) do
      def ok? = status.success?
      def out = stdout.strip
    end

    module_function

    # Variables that would make a child process use our Ruby or bundle
    # instead of the one the target directory asks for.
    # Same for Node: a tool run under `nodenv exec` (pi, for one) exports
    # NODENV_VERSION and puts one Node version first in PATH, which would
    # override OFN's .node-version.
    # rbenv and nodenv also export the directory they read the version file
    # from (RBENV_DIR, NODENV_DIR): left set, a worktree would get the Ruby of
    # the directory ofnreview was started from, not its own.
    LEAKY_ENV = %w[RBENV_VERSION RBENV_DIR NODENV_VERSION NODENV_DIR BUNDLE_GEMFILE BUNDLE_BIN_PATH RUBYOPT RUBYLIB
                   GEM_HOME GEM_PATH].freeze
    PINNED_PATH = %r{/\.(?:nodenv|rbenv)/(?:versions/[^/]+/bin|libexec)\z}

    def run(*cmd, chdir: Dir.pwd, env: {}, input: nil)
      child_env = LEAKY_ENV.to_h { |k| [k, nil] }.merge("PATH" => clean_path).merge(env)
      stdout, stderr, status = Open3.capture3(child_env, *cmd.flatten.map(&:to_s), chdir: chdir, stdin_data: input)
      Result.new(stdout: stdout, stderr: stderr, status: status)
    rescue Errno::ENOENT => e
      Result.new(stdout: "", stderr: e.message, status: FailedStatus.new)
    end

    def run!(*cmd, **opts)
      result = run(*cmd, **opts)
      return result if result.ok?

      raise Error, "command failed: #{cmd.flatten.join(' ')}\n#{result.stderr.strip}"
    end

    def clean_path
      ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).reject { |dir| dir.match?(PINNED_PATH) }
        .uniq.join(File::PATH_SEPARATOR)
    end

    def which(name)
      ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).map { |dir| File.join(dir, name) }
        .find { |path| File.executable?(path) && !File.directory?(path) }
    end

    # Stand-in for Process::Status when the command does not exist.
    class FailedStatus
      def success? = false
      def exitstatus = 127
    end
  end
end
