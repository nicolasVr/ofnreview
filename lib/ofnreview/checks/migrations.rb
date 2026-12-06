# frozen_string_literal: true

module OfnReview
  module Checks
    # AP-003: never edit a migration that already exists upstream.
    class ModifiedMigration < Check
      describe id: "modified-migration",
               summary: "An existing migration file was changed instead of adding a new one",
               source: "GOAT antipatterns.md AP-003"

      def call
        diff.select { |f| f.migration? && !f.added? }.map do |f|
          finding(:error, "existing migration #{f.deleted? ? 'deleted' : 'modified'}", path: f.path,
                  hint: "Create a new migration instead; migrations already run on every OFN instance. " \
                        "Rare accepted exception: a maintainer fixing a migration that fails on deploy " \
                        "(e.g. #14667). Ask first.")
        end
      end
    end

    # A new constraint that existing production rows may not satisfy.
    #
    # The May 2026 S1 (variant edits failed on every instance, PR #14249):
    # `owner_id` was added as a nullable column with no backfill, then
    # `belongs_to :owner, optional: false`. Specs were green because the
    # factories only built valid new records.
    #
    # Safe cases, not reported (seen on merged PR #14294):
    # - NOT NULL column added with a default (PostgreSQL fills old rows);
    # - validation on a column this branch added with a default;
    # - conditional validation (`if:`/`unless:`) on a column this branch added.
    class DataMigrationNeeded < Check
      describe id: "data-migration",
               summary: "New constraint on existing data without a data migration or backfill",
               source: "S1 production incident May 2026 (PR #14249); Taler payment config rename, 2026"

      REQUIRED_ASSOCIATION = /belongs_to\s+:(\w+).*optional:\s*false/
      PRESENCE = /validates\s+:(\w+)(?:\s*,\s*:(\w+))*.*presence:\s*true/
      PRESENCE_OF = /validates_presence_of\s+:(\w+)/
      CONDITIONAL = /\b(if|unless):/

      # Migration code that touches existing rows. A column `default:` does not
      # count as a backfill: it is handled per column instead.
      BACKFILL = /update_all|find_each|in_batches|\bexecute\b|up_only|\.update!?\(|UPDATE\s/i

      Column = Struct.new(:name, :default, :null_false, :path, :line)

      def call
        @migrations = diff.select { |f| f.migration? && f.added? }
        @backfill_lines = @migrations.flat_map(&:added).select { |l| l.text.match?(BACKFILL) }.map(&:text)
        @added_columns = added_columns

        model_constraints + schema_constraints + renamed_preferences
      end

      private

      def model_constraints
        diff.select { |f| f.path.match?(%r{\A(app|engines/[^/]+/app)/models/.+\.rb\z}) }.flat_map do |file|
          file.added.filter_map do |line|
            attribute, what = constrained_attribute(line.text)
            next unless attribute

            column = @added_columns[attribute] || @added_columns["#{attribute}_id"]
            next if column&.default
            next if column && line.text.match?(CONDITIONAL)
            next if backfilled?(attribute)

            message = "#{what} on `#{attribute}`"
            message += column ? ", a column this branch adds without default or backfill" : " with no data migration in this branch"
            finding(:warn, message, path: file.path, line: line.number,
                    hint: "Rows created before this change may not satisfy it. Backfill them in a migration, " \
                          "and add a spec with a record created the old way.")
          end
        end
      end

      def constrained_attribute(text)
        if (m = text.match(REQUIRED_ASSOCIATION)) then [m[1], "association made required (`optional: false`)"]
        elsif (m = text.match(PRESENCE)) then [m[1], "presence validation added"]
        elsif (m = text.match(PRESENCE_OF)) then [m[1], "presence validation added"]
        end
      end

      def schema_constraints
        findings = @added_columns.values.select(&:null_false).reject(&:default).filter_map do |col|
          next if col.line.nil? || creates_table?(col)

          finding(:warn, "NOT NULL column `#{col.name}` added without a default", path: col.path, line: col.line,
                  hint: "The migration fails on instances that already have rows. Add a default or backfill first.")
        end

        @migrations.each do |file|
          file.added.each do |line|
            case line.text
            when /change_column_null\s+:\w+,\s*:(\w+),\s*false/
              next if backfilled?(Regexp.last_match(1))

              findings << finding(:warn, "column `#{Regexp.last_match(1)}` changed to NOT NULL without a backfill",
                                  path: file.path, line: line.number)
            when /rename_column\s+:\w+,\s*:(\w+)/, /remove_column\s+:\w+,\s*:(\w+)/
              findings << finding(:info, "column `#{Regexp.last_match(1)}` renamed or removed: check code, " \
                                         "reports and integrations that still read it",
                                  path: file.path, line: line.number)
            end
          end
        end
        findings
      end

      # A backfill only covers the column it names: `update_all(owner_id: …)`
      # for variants does not make an unrelated required association safe.
      def backfilled?(attribute)
        names = [attribute, "#{attribute}_id"]
        @backfill_lines.any? { |text| names.any? { |n| text.match?(/\b#{Regexp.escape(n)}\b/) } }
      end

      # Columns added by this branch's new migrations.
      def added_columns
        columns = {}
        @migrations.each do |file|
          file.added.each do |line|
            text = line.text
            name = text[/\bt\.(?:references|belongs_to)\s+:(\w+)/, 1]&.then { |n| "#{n}_id" } ||
                   text[/\badd_(?:reference|belongs_to)\s+:\w+,\s*:(\w+)/, 1]&.then { |n| "#{n}_id" } ||
                   text[/\bt\.\w+\s+:(\w+)/, 1] ||
                   text[/\badd_column\s+:\w+,\s*:(\w+)/, 1]
            next unless name

            columns[name] = Column.new(name, text.match?(/default:/), text.match?(/null:\s*false/), file.path, line.number)
          end
        end
        columns
      end

      # A NOT NULL column inside a create_table block belongs to a new table: no old rows.
      def creates_table?(col)
        file = diff[col.path]
        opener = file.added.select { |l| l.number < col.line && l.text.match?(/create_table|change_table/) }.last
        opener&.text&.include?("create_table")
      end

      # Spree-style preferences are stored by key: renaming one orphans saved values.
      def renamed_preferences
        diff.files.filter_map do |file|
          removed = file.removed.filter_map { |l| l.text[/preference\s+:(\w+)/, 1] }
          added = file.added.filter_map { |l| l.text[/preference\s+:(\w+)/, 1] }
          gone = removed - added
          next if gone.empty? || added.empty?

          finding(:warn, "preference renamed or removed (#{gone.join(', ')}): saved values become unreachable",
                  path: file.path, hint: "Migrate stored preferences, or keep reading the old key.")
        end
      end
    end
  end
end
