# frozen_string_literal: true

require "json"

module PubidTests
  module Flywheel
    # Per-source harvest state: candidates/_state/<source>.json. The
    # state is what makes the flywheel incremental - the nightly knows
    # the commit each source was last read at, how the pool was scanned
    # (full vs delta) and what it accounted, so nothing is ever
    # re-proposed and an unchanged source is a no-op.
    class StateStore
      SCHEMA = "pubid-testsuite/flywheel-state/1"

      DEFAULTS = {
        "schema" => SCHEMA,
        "source" => nil,
        "kind" => nil,
        "last_commit" => nil,
        "last_ref" => nil,
        "complete" => false,
        "scan_mode" => nil, # "full" | "delta"
        "pool" => {},       # unique, covered, by_flavor (full scans only)
        "proposals" => {},  # cumulative counts: proposed, by_classification
        "updated_at" => nil,
      }.freeze

      attr_reader :path, :data

      def self.load(state_dir, source)
        path = File.join(state_dir, "#{source}.json")
        stored = File.file?(path) ? JSON.parse(File.read(path)) : {}
        # Unknown keys survive (forward compatibility); missing keys take
        # the defaults so a schema bump never resets accumulated state.
        new(path, source: source, data: DEFAULTS.merge(stored))
      end

      def initialize(path, source:, data:)
        @path = path
        @data = data
        @data["source"] = source
      end

      def [](key)
        @data[key]
      end

      def []=(key, value)
        @data[key] = value
      end

      def update(hash)
        @data.update(hash)
        self
      end

      def save
        @data["updated_at"] = Time.now.utc.iso8601
        File.binwrite(@path, JSON.pretty_generate(@data) << "\n")
        self
      end
    end
  end
end
