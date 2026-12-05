# frozen_string_literal: true

require "optparse"

module OfnReview
  module Commands
    # ofnreview doctor: does the dev environment tell the truth?
    #
    # Each item comes from a time an environment problem was mistaken for a
    # product bug or a flaky test (GOAT-NOTES), or blocked AI pilot participants.
    class DoctorCommand
      Item = Struct.new(:status, :name, :detail, :fix)

      def self.call(argv, config)
        options = { format: :text }
        OptionParser.new do |o|
          o.banner = "Usage: ofnreview doctor [--format text|json]"
          o.on("--format FORMAT", %w[text json]) { |v| options[:format] = v.to_sym }
        end.parse!(argv)

        items = new(config).items
        if options[:format] == :json
          puts JSON.pretty_generate(items.map(&:to_h))
        else
          items.each do |i|
            puts format("%-4s %-22s %s", { ok: "ok", warn: "WARN", fail: "FAIL" }[i.status], i.name, i.detail)
            puts "     → #{i.fix}" if i.fix && i.status != :ok
          end
        end
        items.any? { |i| i.status == :fail } ? 1 : 0
      end

      def initialize(config)
        @config = config
        @dir = config.ofn_dir
        @git = Git.new(@dir)
      end

      def items
        return [Item.new(:fail, "checkout", "#{@dir} is not a git checkout", "Set OFN_DIR")] unless @git.repo?

        [ruby, node, upstream, behind, postgres, schema, seeds, node_modules, chrome, redis, timezone, disk].compact
      end

      private

      def item(status, name, detail, fix = nil) = Item.new(status, name, detail, fix)

      def ruby
        want = File.read(File.join(@dir, ".ruby-version")).strip
        have = Shell.run("ruby", "-e", "print RUBY_VERSION", chdir: @dir).out
        return item(:ok, "ruby", have) if have == want

        item(:fail, "ruby", "#{have}, OFN wants #{want}", "rbenv install #{want}")
      end

      def node
        file = File.join(@dir, ".node-version")
        return nil unless File.exist?(file)

        want = File.read(file).strip
        have = Shell.run("node", "-v", chdir: @dir).out.delete_prefix("v")
        return item(:ok, "node", have) if have == want

        item(:warn, "node", "#{have}, OFN pins #{want}", "nodenv install #{want}")
      end

      def upstream
        return item(:ok, "upstream remote", @config.base_ref) if @git.ref_exists?(@config.base_ref)

        item(:fail, "upstream remote", "#{@config.base_ref} not found",
             "git remote add upstream https://github.com/openfoodfoundation/openfoodnetwork && git fetch upstream")
      end

      def behind
        return nil unless @git.ref_exists?(@config.base_ref)

        fetched = File.join(@dir, ".git", "FETCH_HEAD")
        age = File.exist?(fetched) ? ((Time.now - File.mtime(fetched)) / 86_400).round(1) : nil
        n = @git.behind(@config.base_ref)
        detail = "#{n} commit(s) behind #{@config.base_ref}#{age ? ", last fetch #{age} day(s) ago" : ''}"
        status = n > 50 || (age && age > 7) ? :warn : :ok
        item(status, "branch freshness", detail, "git fetch upstream && git rebase #{@config.base_ref}")
      end

      def postgres
        result = psql("select 1", db: "postgres")
        return item(:ok, "postgres", "reachable as #{@config.db[:username]}@#{@config.db[:host]}") if result.ok?

        item(:fail, "postgres", result.stderr.lines.first.to_s.strip, "sudo systemctl start postgresql")
      end

      # Dev DB behind the code: specs and pages fail in ways that look like bugs.
      def schema
        latest_file = Dir[File.join(@dir, "db/migrate/*.rb")].map { |f| File.basename(f)[/\A\d+/] }.max
        result = psql("select max(version) from schema_migrations", db: "open_food_network_dev")
        return item(:warn, "dev database", "cannot read schema_migrations", "bin/rails db:prepare") unless result.ok?

        applied = result.out
        return item(:ok, "dev database", "migrated to #{applied}") if applied.to_i >= latest_file.to_i

        item(:warn, "dev database", "at #{applied}, code has #{latest_file}",
             "bin/rails db:migrate (routine catch-up after pulling master)")
      end

      def seeds
        result = psql("select count(*) from spree_countries", db: "open_food_network_dev")
        return nil unless result.ok?
        return item(:ok, "seed data", "#{result.out} countries") if result.out.to_i.positive?

        item(:warn, "seed data", "no countries: many specs and pages fail", "bin/rails db:seed && bin/rake ofn:sample_data")
      end

      # Stale node_modules made system specs raise Ferrum::JavaScriptError,
      # mistaken for flakiness three times (GOAT-NOTES).
      def node_modules
        integrity = File.join(@dir, "node_modules", ".yarn-integrity")
        return item(:fail, "node_modules", "missing", "yarn install") unless File.exist?(integrity)

        stale = %w[package.json yarn.lock].select { |f| File.mtime(File.join(@dir, f)) > File.mtime(integrity) }
        return item(:ok, "node_modules", "newer than package.json and yarn.lock") if stale.empty?

        item(:warn, "node_modules", "older than #{stale.join(' and ')}", "yarn install")
      end

      def chrome
        path = %w[google-chrome chromium chromium-browser].filter_map { |c| Shell.which(c) }.first
        return item(:ok, "chrome", path) if path

        item(:fail, "chrome", "not found (system specs and scenarios need it)", "install google-chrome")
      end

      def redis
        return item(:ok, "redis", "PONG") if Shell.run("redis-cli", "ping").out == "PONG"

        item(:warn, "redis", "not answering", "sudo systemctl start redis-server")
      end

      # GETTING_STARTED: machine time zone should match TIMEZONE in .env, or date specs fail.
      def timezone
        env = %w[.env.test.local .env.test .env].map { |f| File.join(@dir, f) }.find { |f| File.exist?(f) && File.read(f).include?("TIMEZONE") }
        return nil unless env

        tz = File.read(env)[/TIMEZONE="?([^"\n]+)/, 1]
        item(:ok, "timezone", "OFN uses #{tz} (from #{File.basename(env)}); CI runs specs with TIMEZONE=UTC")
      end

      def disk
        avail = Shell.run("df", "-Pk", @dir).stdout.lines.last.split[3].to_i / 1024 / 1024.0
        status = avail < 5 ? :warn : :ok
        item(status, "disk space", format("%.1f GB free", avail),
             "free space: worktrees, assets and throwaway databases need ~5 GB")
      end

      def psql(sql, db:)
        Shell.run("psql", "-h", @config.db[:host], "-p", @config.db[:port], "-U", @config.db[:username],
                  "-d", db, "-Atc", sql, env: { "PGPASSWORD" => @config.db[:password] })
      end
    end
  end
end
