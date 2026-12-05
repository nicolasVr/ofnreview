# frozen_string_literal: true

require "securerandom"

module OfnReview
  # A PostgreSQL database that ofnreview creates for one run and then drops.
  #
  # Safety rules (see ~/ofnreview/AGENTS.md, "Throwaway databases"):
  # - every name starts with Config::DB_PREFIX ("ofnreview_");
  # - protected databases (dev, test, prod) can never be created, written or dropped;
  # - only databases with the prefix can be dropped.
  #
  # The app is pointed at it with DATABASE_URL, which Rails merges over
  # database.yml, so OFN's config files are never edited.
  class ThrowawayDb
    attr_reader :name

    def self.unsafe?(name)
      Config::PROTECTED_DATABASES.include?(name) || !name.start_with?(Config::DB_PREFIX)
    end

    def initialize(config, label:, name: nil)
      @config = config
      slug = label.to_s.downcase.gsub(/[^a-z0-9]+/, "_").slice(0, 30)
      @name = name || "#{Config::DB_PREFIX}#{slug}_#{SecureRandom.hex(3)}"
      raise Error, "refusing unsafe database name #{@name}" if self.class.unsafe?(@name)
    end

    # A template database holding the schema of one OFN commit, reused across
    # runs: `create(template: tpl.name)` copies it in about a second, where
    # `db:schema:load` takes ~16 s. Built on first use from the workspace's
    # db/schema.rb; nobody connects to it afterwards, so it can be copied.
    def self.template_for(config, workspace)
      tpl = new(config, label: "tpl", name: "#{Config::DB_PREFIX}tpl_#{workspace.sha[0, 12]}")
      return tpl if tpl.exists?

      tpl.create
      result = workspace.run("bundle", "exec", "rails", "db:schema:load",
                             env: tpl.env.merge("RAILS_ENV" => "test", "DISABLE_SPRING" => "1"))
      unless result.ok?
        tpl.drop
        lines = "#{result.stdout}\n#{result.stderr}".lines.map(&:rstrip)
        cause = lines.find { |l| l.match?(/Could not find|Error|error:|ActiveRecord::|PG::/) && !l.lstrip.start_with?("from ") }
        raise Error, "schema load failed for #{workspace.ref}: #{cause || lines.last(3).join(' ')}"
      end
      tpl
    end

    def exists?
      psql_admin("select 1 from pg_database where datname = '#{@name}'").out == "1"
    end

    # Create empty, or as a copy of `template` (fast: file-level copy).
    # The template is only read; PostgreSQL requires that nobody is connected to it.
    def create(template: nil)
      args = ["createdb", *conn, @name]
      args.insert(1, "-T", template) if template
      Shell.run!(*args, env: pg_env)
      self
    end

    def drop
      raise Error, "refusing to drop #{@name}" if self.class.unsafe?(@name)

      Shell.run("dropdb", *conn, "--if-exists", "--force", @name, env: pg_env)
    end

    def url
      db = @config.db
      "postgres://#{db[:username]}:#{db[:password]}@#{db[:host]}:#{db[:port]}/#{@name}"
    end

    # Environment for an OFN process that must use this database only.
    def env = { "DATABASE_URL" => url }

    def psql(sql) = Shell.run("psql", *conn, "-d", @name, "-Atc", sql, env: pg_env)

    # Drop every ofnreview database left by crashed runs.
    def self.cleanup(config)
      db = config.db
      list = Shell.run("psql", "-h", db[:host], "-p", db[:port], "-U", db[:username], "-d", "postgres", "-Atc",
                       "select datname from pg_database where datname like '#{Config::DB_PREFIX}%'",
                       env: { "PGPASSWORD" => db[:password] })
      list.stdout.split("\n").reject { |n| unsafe?(n) }.each do |name|
        Shell.run("dropdb", "-h", db[:host], "-p", db[:port], "-U", db[:username], "--if-exists", "--force", name,
                  env: { "PGPASSWORD" => db[:password] })
      end
    end

    private

    def psql_admin(sql) = Shell.run("psql", *conn, "-d", "postgres", "-Atc", sql, env: pg_env)

    def conn = ["-h", @config.db[:host], "-p", @config.db[:port], "-U", @config.db[:username]]
    def pg_env = { "PGPASSWORD" => @config.db[:password] }
  end
end
