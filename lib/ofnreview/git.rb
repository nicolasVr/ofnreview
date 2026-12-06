# frozen_string_literal: true

module OfnReview
  # Read-only git access to an OFN checkout.
  class Git
    attr_reader :dir

    def initialize(dir)
      @dir = dir
    end

    def git(*args) = Shell.run("git", *args, chdir: dir)
    def git!(*args) = Shell.run!("git", *args, chdir: dir).stdout

    def repo? = git("rev-parse", "--git-dir").ok?
    def head = git!("rev-parse", "HEAD").strip
    def branch = git!("rev-parse", "--abbrev-ref", "HEAD").strip
    def ref_exists?(ref) = git("rev-parse", "--verify", "--quiet", "#{ref}^{commit}").ok?
    def merge_base(a, b) = git!("merge-base", a, b).strip

    # Commits in `ref` that HEAD does not have.
    def behind(ref) = git!("rev-list", "--count", "HEAD..#{ref}").strip.to_i

    # Changes of the current branch since it left `base_ref`.
    #
    # working: true  includes uncommitted and untracked files (author side)
    # working: false compares commits only (base...head)
    def branch_diff(base_ref, head: "HEAD", working: true)
      base = merge_base(base_ref, head)
      args = ["diff", "--unified=0", "--no-color", "--no-ext-diff", "-M"]
      args += working && head == "HEAD" ? [base] : [base, head]
      diff = Diff.parse(git!(*args))
      return diff unless working && head == "HEAD"

      untracked.each do |path|
        full = File.join(dir, path)
        next unless File.file?(full) && File.size(full) < 1_000_000

        diff.add_untracked(path, File.read(full, encoding: "UTF-8", invalid: :replace))
      end
      diff
    end

    # Merge and editor leftovers: never part of a change.
    LEFTOVER = /(\.orig|\.rej|\.bak|\.swp|\.swo|~)\z|(\A|\/)\.#/

    def untracked = git!("ls-files", "--others", "--exclude-standard").split("\n").grep_v(LEFTOVER)

    # Uncommitted changes that count: modified tracked files and untracked
    # files that are not leftovers.
    def dirty_files
      git!("status", "--porcelain").lines.map { |l| l[3..].strip }.grep_v(LEFTOVER)
    end

    # Content of a file at a ref, or nil when it does not exist there.
    def show(ref, path)
      result = git("show", "#{ref}:#{path}")
      result.ok? ? result.stdout : nil
    end

  end
end
