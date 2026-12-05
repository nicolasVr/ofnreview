# frozen_string_literal: true

module OfnReview
  # Base class for a deterministic pre-flight check.
  #
  # A check looks at the branch diff (and may read files from the checkout)
  # and returns findings. It must be fast, need no network and no LLM, and
  # cite where its rule comes from (`source`), so a reader can judge it.
  class Check
    Context = Struct.new(:diff, :git, :config, :pr_body, keyword_init: true)

    class << self
      attr_reader :id, :summary, :source

      def describe(id:, summary:, source:)
        @id = id
        @summary = summary
        @source = source
      end

      def all = @all ||= []
      def inherited(klass)
        super
        Check.all << klass
      end
    end

    def initialize(context)
      @ctx = context
    end

    def diff = @ctx.diff
    def git = @ctx.git

    def call
      raise NotImplementedError
    end

    private

    def finding(severity, message, path: nil, line: nil, hint: nil)
      Finding.new(check: self.class.id, severity: severity, message: message, path: path, line: line,
                  hint: hint, source: self.class.source)
    end

    # Added lines of matching files, skipping comments.
    def added_lines(files)
      files.flat_map do |file|
        file.added.reject { |l| comment?(file, l.text) }.map { |l| [file, l] }
      end
    end

    def comment?(file, text)
      stripped = text.strip
      case file.ext
      when ".rb", ".rake", ".yml", ".yaml" then stripped.start_with?("#")
      when ".js", ".ts" then stripped.start_with?("//", "/*", "*")
      when ".haml" then stripped.start_with?("-#", "/")
      else false
      end
    end
  end
end

Dir[File.join(__dir__, "checks", "*.rb")].sort.each { |f| require f }
