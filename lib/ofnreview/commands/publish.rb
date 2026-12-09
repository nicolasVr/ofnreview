# frozen_string_literal: true

require "optparse"
require "fileutils"
require "tmpdir"
require "net/http"
require "json"
require_relative "../publish"

module OfnReview
  module Commands
    # ofnreview publish: host an evidence pack's screenshots in a public gist
    # and write a copy of the pack that GitHub renders with its images.
    #
    # It writes to GitHub in one place only: a gist of the logged-in user,
    # one per PR (found again by its description). It never comments, never
    # edits a PR or an issue: it prints the `gh pr comment` command, which the
    # author runs, or asks an agent to run, once they have read the text.
    class PublishCommand
      # The gh token as git credential, for these commands only: no change to
      # the user's git config, and no SSH host key needed for gist.github.com.
      GIT = ["git", "-c", "credential.helper=", "-c", "credential.helper=!gh auth git-credential"].freeze

      def self.call(argv, config)
        options = {}
        parser = OptionParser.new do |o|
          o.banner = "Usage: ofnreview publish PACK --pr N [--out FILE] [--dry-run]"
          o.on("--pr N", Integer, "PR the pack is for (one gist per PR)") { |v| options[:pr] = v }
          o.on("--out FILE", "Where to write the GitHub copy (default: PACK with .github.md)") { |v| options[:out] = v }
          o.on("--dry-run", "Show what would be uploaded; touch nothing") { options[:dry_run] = true }
        end
        parser.parse!(argv)
        pack = argv.shift or raise Error, parser.banner
        raise Error, "--pr is required" unless options[:pr]

        new(config, pack, **options).run
      end

      def initialize(config, pack, pr:, out: nil, dry_run: false)
        @config = config
        @pack = File.expand_path(pack)
        @pr = pr
        @out = out || @pack.sub(/\.md\z/, "") + ".github.md"
        @dry_run = dry_run
      end

      def run
        publish = Publish.new(File.read(@pack, encoding: "UTF-8"), dir: File.dirname(@pack))
        images = publish.images
        local = publish.local_paths(@config.home, Dir.home)
        unless local.empty?
          lines = local.map { |number, line| "  #{number}: #{line[0, 100]}" }.join("\n")
          raise Error, "the pack shows paths of this machine; remove them first:\n#{lines}"
        end
        raise Error, "the pack links no local image: post it as it is" if images.empty?

        puts "#{images.size} image(s): #{images.map(&:name).join(', ')}"
        return 0 if @dry_run

        owner = gh!("api", "user", "--jq", ".login").strip
        gist_id = find_gist || create_gist
        push(gist_id, images)
        check(owner, gist_id, images)
        File.write(@out, publish.rewrite(owner: owner, gist_id: gist_id, images: images))
        puts "gist: https://gist.github.com/#{gist_id}", "GitHub copy: #{@out}", "",
             "Post it once the author has read it:",
             "  gh pr comment #{@pr} -R #{GitHub::REPO} --body-file #{@out}"
        0
      end

      private

      def description = Publish.description(GitHub::REPO, @pr)

      def find_gist
        gists = JSON.parse(gh!("api", "gists", "--paginate", "--slurp")).flatten(1)
        gists.find { |gist| gist["description"] == description }&.fetch("id")
      end

      # `gh gist create` needs a file: a README naming the PR.
      def create_gist
        Dir.mktmpdir("ofnreview-gist") do |dir|
          readme = File.join(dir, "README.md")
          File.write(readme, "Screenshots for https://github.com/#{GitHub::REPO}/pull/#{@pr}, " \
                             "generated with https://github.com/nicolasVr/ofnreview.\n")
          url = gh!("gist", "create", "--public", "-d", description, readme).lines.last.strip
          url.split("/").last
        end
      end

      def push(gist_id, images)
        Dir.mktmpdir("ofnreview-gist") do |dir|
          clone = File.join(dir, gist_id)
          Shell.run!(*GIT, "clone", "-q", "https://gist.github.com/#{gist_id}.git", clone)
          images.each { |image| FileUtils.cp(image.path, File.join(clone, image.name)) }
          Shell.run!("git", "add", "-A", chdir: clone)
          return if Shell.run("git", "diff", "--cached", "--quiet", chdir: clone).ok?

          Shell.run!("git", "commit", "-q", "-m", "Screenshots for #{GitHub::REPO}##{@pr}", chdir: clone)
          Shell.run!(*GIT, "push", "-q", "origin", "HEAD", chdir: clone)
        end
      end

      # A link that does not load renders as a broken image in the comment.
      def check(owner, gist_id, images)
        broken = images.reject do |image|
          response = Net::HTTP.get_response(URI(Publish.raw_url(owner, gist_id, image.name)))
          response.is_a?(Net::HTTPSuccess) && response["content-type"].to_s.start_with?("image/")
        end
        raise Error, "not served as images yet: #{broken.map(&:name).join(', ')}" unless broken.empty?
      end

      def gh!(*args)
        result = Shell.run("gh", *args)
        return result.stdout if result.ok?

        hint = result.stderr.include?("gist") ? " (does the gh token have the gist scope? gh auth refresh -s gist)" : ""
        raise Error, "gh #{args.first(2).join(' ')} failed: #{result.stderr.strip}#{hint}"
      end
    end
  end
end
