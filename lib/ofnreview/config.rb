# frozen_string_literal: true

module OfnReview
  # Paths and settings, from environment variables with sensible defaults.
  #
  #   OFN_DIR          OFN checkout to inspect (default ~/ofn/openfoodnetwork)
  #   OFNREVIEW_HOME   working area for clones, worktrees and runs
  #                    (default ~/ofnreview/work)
  #   OFN_BASE_REF     ref a branch is compared with (default upstream/master)
  #   OFN_DB_HOST/PORT/USERNAME/PASSWORD  same variables as OFN's database.yml
  class Config
    attr_reader :ofn_dir, :home, :base_ref

    def initialize(env = ENV)
      @env = env
      @ofn_dir = File.expand_path(env.fetch("OFN_DIR", "~/ofn/openfoodnetwork"))
      @home = File.expand_path(env.fetch("OFNREVIEW_HOME", "~/ofnreview/work"))
      @base_ref = env.fetch("OFN_BASE_REF", "upstream/master")
    end

    # Ledger of recorded LLM usage, one JSON object per session and PR.
    def usage_file = File.join(@home, "usage.jsonl")

    def db
      {
        host: @env.fetch("OFN_DB_HOST", "localhost"),
        port: @env.fetch("OFN_DB_PORT", "5432"),
        username: @env.fetch("OFN_DB_USERNAME", "ofn"),
        password: @env.fetch("OFN_DB_PASSWORD", "f00d"),
      }
    end

    # Databases ofnreview must never write to (see ~/ofnreview/AGENTS.md).
    PROTECTED_DATABASES = %w[open_food_network_dev open_food_network_test open_food_network_prod].freeze

    # Every database ofnreview creates starts with this prefix, so it can tell
    # its own throwaway databases from anything else.
    DB_PREFIX = "ofnreview_"
  end
end
