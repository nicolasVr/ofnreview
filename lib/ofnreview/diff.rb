# frozen_string_literal: true

module OfnReview
  # A parsed unified diff (`git diff --unified=0`).
  class Diff
    Line = Struct.new(:number, :text)

    # One file in the diff.
    class FileChange
      attr_reader :path, :old_path, :status, :added, :removed
      attr_accessor :untracked

      def initialize(path:, old_path:, status:)
        @path = path
        @old_path = old_path
        @status = status # :added, :modified, :deleted, :renamed
        @added = []      # Line, numbered in the new file
        @removed = []    # Line, numbered in the old file
        @untracked = false
      end

      def added? = status == :added
      def deleted? = status == :deleted
      def ext = File.extname(path)
      def ruby? = ext == ".rb" || path.end_with?("Gemfile", "Rakefile", ".rake")
      def spec? = path.match?(%r{(\A|/)spec/.+_spec\.rb\z}) || path.match?(%r{\Aspec/javascripts/.+_test\.js\z})
      def view? = path.match?(%r{/views/.+\.(haml|erb)\z}) || path.match?(%r{\Aapp/components/.+\.(haml|erb)\z})
      def migration? = path.match?(%r{\A(db/migrate|engines/[^/]+/db/migrate)/})

      # Application code whose behaviour specs should cover.
      def app_code?
        path.match?(%r{\A(app|lib|engines/[^/]+/(app|lib))/}) && !spec? && !path.start_with?("lib/tasks/")
      end
    end

    attr_reader :files

    def initialize(files)
      @files = files
    end

    def self.parse(text)
      files = []
      current = nil
      new_line = old_line = nil

      binary = false
      text.each_line(chomp: true) do |line|
        if binary && !line.start_with?("diff --git ")
          next # base85 payload lines can start with "+"
        end

        binary = false
        case line
        when /\Adiff --git a\/(.+) b\/(.+)\z/
          current = FileChange.new(path: Regexp.last_match(2), old_path: Regexp.last_match(1), status: :modified)
          files << current
        when /\AGIT binary patch/, /\ABinary files .* differ\z/ then binary = true
        when /\Anew file mode/ then current.instance_variable_set(:@status, :added)
        when /\Adeleted file mode/ then current.instance_variable_set(:@status, :deleted)
        when /\Arename from / then current.instance_variable_set(:@status, :renamed)
        when /\A--- /, /\A\+\+\+ /, /\Aindex /, /\Asimilarity index/, /\Arename to /, /\A(old|new) mode/
          next
        when /\A@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/
          old_line = Regexp.last_match(1).to_i
          new_line = Regexp.last_match(2).to_i
        when /\A\+/
          current.added << Line.new(new_line, line[1..])
          new_line += 1
        when /\A-/
          current.removed << Line.new(old_line, line[1..])
          old_line += 1
        when /\A /
          old_line += 1
          new_line += 1
        end
      end

      new(files)
    end

    # Treat an untracked file as entirely added.
    def add_untracked(path, content)
      change = FileChange.new(path: path, old_path: path, status: :added)
      change.untracked = true
      content.each_line(chomp: true).with_index(1) { |text, n| change.added << Line.new(n, text) }
      @files << change
    end

    def [](path) = files.find { |f| f.path == path }
    def paths = files.map(&:path)
    def select(&) = files.select(&)
    def empty? = files.empty?
  end
end
