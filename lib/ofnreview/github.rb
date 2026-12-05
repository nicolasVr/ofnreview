# frozen_string_literal: true

require "json"

module OfnReview
  # Read-only access to GitHub through the `gh` CLI.
  # ofnreview never posts, comments or edits anything on GitHub.
  class GitHub
    REPO = "openfoodfoundation/openfoodnetwork"

    def initialize(config, repo: REPO)
      @config = config
      @repo = repo
    end

    def available? = !Shell.which("gh").nil?

    def api(path, paginate: false)
      args = ["gh", "api", path]
      args.push("--paginate", "--slurp") if paginate
      result = Shell.run(*args)
      raise Error, "gh api #{path} failed: #{result.stderr.strip}" unless result.ok?

      data = JSON.parse(result.stdout)
      paginate ? data.flatten(1) : data # --slurp returns an array of pages
    end

    def pr(number)
      fields = "number,title,body,author,headRefName,headRefOid,baseRefName,url,labels,state,createdAt,mergedAt,isCrossRepository,headRepositoryOwner"
      result = Shell.run("gh", "pr", "view", number.to_s, "--repo", @repo, "--json", fields)
      raise Error, "gh pr view #{number} failed: #{result.stderr.strip}" unless result.ok?

      JSON.parse(result.stdout)
    end

    def issue(number)
      result = Shell.run("gh", "issue", "view", number.to_s, "--repo", @repo, "--json", "number,title,body,labels,url,state")
      return nil unless result.ok?

      JSON.parse(result.stdout)
    end

    def merged_prs(limit:)
      fields = "number,title,author,createdAt,mergedAt,labels,url,additions,deletions,changedFiles"
      result = Shell.run("gh", "pr", "list", "--repo", @repo, "--state", "merged", "--limit", limit.to_s, "--json", fields)
      raise Error, "gh pr list failed: #{result.stderr.strip}" unless result.ok?

      JSON.parse(result.stdout)
    end

    def timeline(number) = api("repos/#{@repo}/issues/#{number}/timeline?per_page=100", paginate: true)

  end
end
