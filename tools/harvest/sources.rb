# frozen_string_literal: true

module PubidTests
  module Flywheel
    # The harvest sources. The relaton-data-* datasets are ours (the
    # relaton org) - the docidentifiers ARE the harvest. Crossref is the
    # optional public non-github source (rate-limited-open; polite pool
    # via a mailto contact), off unless explicitly requested.
    #
    # relaton-data-bsi is named by issue #131 but the dataset is not
    # published yet; it stays registered so the night it lands the
    # flywheel picks it up. A source whose clone fails (missing repo,
    # renamed ref) is skipped with a loud note - never a silent drop and
    # never a red nightly on someone else's rename.
    module Sources
      REGISTRY = {
        "relaton-data-iec"  => { kind: :relaton_data, repo: "relaton/relaton-data-iec",  ref: "v2" },
        "relaton-data-iso"  => { kind: :relaton_data, repo: "relaton/relaton-data-iso",  ref: "v2" },
        "relaton-data-ieee" => { kind: :relaton_data, repo: "relaton/relaton-data-ieee", ref: "v2" },
        "relaton-data-itu"  => { kind: :relaton_data, repo: "relaton/relaton-data-itu",  ref: "main" },
        "relaton-data-iala" => { kind: :relaton_data, repo: "relaton/relaton-data-iala", ref: "main" },
        "relaton-data-wmo"  => { kind: :relaton_data, repo: "relaton/relaton-data-wmo",  ref: "main" },
        "relaton-data-bsi"  => { kind: :relaton_data, repo: "relaton/relaton-data-bsi",  ref: "main" },
        "crossref"          => { kind: :crossref },
      }.freeze

      # The nightly default: the relaton datasets that exist today.
      DEFAULT_SOURCES = %w[
        relaton-data-iec
        relaton-data-iso
        relaton-data-ieee
        relaton-data-itu
        relaton-data-iala
        relaton-data-wmo
      ].freeze

      def self.default_names
        DEFAULT_SOURCES
      end

      def self.fetch(name)
        REGISTRY.fetch(name) do
          raise KeyError, "unknown flywheel source: #{name} (registered: #{REGISTRY.keys.join(', ')})"
        end
      end
    end
  end
end
