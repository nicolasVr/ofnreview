# frozen_string_literal: true

module OfnReview
  # Turns an evidence pack whose screenshots are local files into one that
  # GitHub can render: the images go to a public gist, their links point at
  # the gist's raw URLs.
  #
  # GitHub only uploads images (`gh pr comment --attach`) for people with write
  # access to the repository; contributors work from forks. A gist is a git
  # repository any user can push to, and its raw files render in comments.
  #
  # This class is pure (text in, text out) so it can be tested without the
  # network; `commands/publish.rb` does the gist and git work.
  class Publish
    # `![alt](path.png)` with a relative path, as `brief` and hand edits write them.
    IMAGE = /!\[([^\]]*)\]\(([^)\s]+\.(?:png|jpe?g|gif|webp))\)/i
    # Header written by `brief`: "Base `abc` (upstream/master) → head `def`."
    HEAD = /→ head `([0-9a-f]{7,40})`/

    Image = Struct.new(:link, :path, :name, keyword_init: true)

    def self.description(repo, pr) = "ofnreview evidence pack: #{repo}##{pr}"

    def self.raw_url(owner, gist_id, name) = "https://gist.githubusercontent.com/#{owner}/#{gist_id}/raw/#{name}"

    def initialize(text, dir:)
      @text = text
      @dir = dir
    end

    def head_sha = @text[HEAD, 1]&.slice(0, 10)

    # The local images the pack links, each once. Gist files are flat, so the
    # name is the file's base name, prefixed with the head commit: a raw URL
    # without a commit id serves the latest version, and a later pack for a
    # new commit must not change the screenshots of an earlier comment.
    def images
      @text.scan(IMAGE).map { |_, link| link }.uniq.reject { |link| link.match?(%r{\A[a-z]+://}i) }.map do |link|
        path = File.expand_path(link, @dir)
        raise Error, "image not found: #{link} (looked for #{path})" unless File.file?(path)

        Image.new(link: link, path: path, name: [head_sha, File.basename(link)].compact.join("-"))
      end
    end

    # Lines that still show a path of this machine: meaningless to reviewers.
    def local_paths(*roots)
      roots = roots.compact.map { |root| File.expand_path(root) }.uniq
      @text.each_line.with_index(1).filter_map do |line, number|
        [number, line.strip] if roots.any? { |root| line.include?(root) }
      end
    end

    # The pack with every local image link replaced by its raw gist URL, and a
    # first line saying where the pack comes from.
    def rewrite(owner:, gist_id:, images:)
      urls = images.to_h { |image| [image.link, self.class.raw_url(owner, gist_id, image.name)] }
      body = @text.gsub(IMAGE) do
        alt = Regexp.last_match(1)
        link = Regexp.last_match(2)
        urls.key?(link) ? "![#{alt}](#{urls[link]})" : Regexp.last_match(0)
      end
      commit = head_sha ? " for commit `#{head_sha}`" : ""
      "_Evidence pack generated with [ofnreview](https://github.com/nicolasVr/ofnreview)#{commit}. " \
        "Screenshots hosted in [this gist](https://gist.github.com/#{gist_id})._\n\n#{body}"
    end
  end
end
