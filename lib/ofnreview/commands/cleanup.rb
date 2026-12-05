# frozen_string_literal: true

require "optparse"
require "fileutils"
require_relative "../throwaway_db"

module OfnReview
  module Commands
    # ofnreview cleanup: remove what ofnreview created and left behind.
    #
    # Only touches its own things: `ofnreview_*` databases and worktrees under
    # OFNREVIEW_HOME/worktrees. Template databases (`ofnreview_tpl_*`) and
    # worktrees are kept by default because they make the next run fast.
    class CleanupCommand
      def self.call(argv, config)
        options = { all: false, dry_run: false }
        OptionParser.new do |o|
          o.banner = "Usage: ofnreview cleanup [--all] [--dry-run]"
          o.on("--all", "Also drop template databases and remove worktrees") { options[:all] = true }
          o.on("--dry-run", "Show what would be removed") { options[:dry_run] = true }
        end.parse!(argv)

        databases(config).each do |name|
          next if name.start_with?("#{Config::DB_PREFIX}tpl_") && !options[:all]

          puts "drop database #{name}"
          ThrowawayDb.new(config, label: "x", name: name).drop unless options[:dry_run]
        end

        if options[:all]
          root = File.join(config.home, "worktrees")
          git = Git.new(config.ofn_dir)
          Dir[File.join(root, "*")].select { |p| File.directory?(p) }.each do |path|
            puts "remove worktree #{path}"
            next if options[:dry_run]

            git.git("worktree", "remove", "--force", path)
            FileUtils.rm_rf(path) if File.directory?(path)
          end
          git.git("worktree", "prune") unless options[:dry_run]
        end
        0
      end

      def self.databases(config)
        db = config.db
        result = Shell.run("psql", "-h", db[:host], "-p", db[:port], "-U", db[:username], "-d", "postgres", "-Atc",
                           "select datname from pg_database where datname like '#{Config::DB_PREFIX}%' order by 1",
                           env: { "PGPASSWORD" => db[:password] })
        result.stdout.split("\n").reject { |name| ThrowawayDb.unsafe?(name) }
      end
    end
  end
end
