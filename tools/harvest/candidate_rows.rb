# frozen_string_literal: true

require "yaml"

module PubidTests
  module Flywheel
    # Candidate corpus rows: the triage candidates merged with the
    # harvest provenance, written into the review queue (candidates/)
    # as YAML - the review format (attested + provenance). The corpus
    # gates never touch this directory; candidates become corpus rows
    # only through the round mechanics after human review, and the
    # candidate PR is NEVER auto-merged.
    #
    # Classification vocabulary: the flywheel names the triage verdicts
    # from the attestation side - a miss the reference grammar already
    # accepts is an ATTESTATION (parses_clean), not a consumer bug.
    module CandidateRows
      SCHEMA = "pubid-testsuite/flywheel-candidates/1"

      # triage classification -> the flywheel's attestation vocabulary
      CLASSIFICATION_MAP = {
        "consumer_bug" => "parses_clean",
        "parse_bug" => "parse_bug",
        "grammar_gap" => "grammar_gap",
        "new_flavor" => "new_flavor",
      }.freeze

      # Review priority: regressions first, then the shapes the grammar
      # does not cover, then attestations, then flavor-scoping work.
      PRIORITY = %w[parse_bug grammar_gap parses_clean new_flavor].freeze

      module_function

      # triage rows + provenance -> review rows. provenance: the
      # harvested input -> {source_url, harvested_at} map. Rows whose
      # provenance is missing (e.g. a duplicate fold) still carry the
      # source + round - a row is never written without provenance.
      def build(triage_rows, source:, provenance:, commit:, ref:)
        triage_rows.map do |row|
          input = row.fetch("input")
          attested = provenance[input] || {}
          {
            "input" => input,
            "kind" => row.fetch("kind"),
            "flavor" => row.fetch("flavor"),
            "classification" => CLASSIFICATION_MAP.fetch(row.fetch("classification")) do |k|
              raise "unmapped triage classification: #{k}"
            end,
            "occurrences" => row["occurrences"],
            "source" => source,
            "source_url" => attested["source_url"],
            "harvested_at" => attested["harvested_at"],
            "dataset_commit" => commit,
            "dataset_ref" => ref,
          }.compact
        end
      end

      # Priority-ordered selection under the round's candidate cap.
      # Returns [selected, overflow_count].
      def select(rows, cap:)
        ordered = rows.sort_by { |row| [PRIORITY.index(row["classification"]) || PRIORITY.size, row["input"]] }
        return [ordered, 0] if cap.nil? || ordered.size <= cap

        [ordered.first(cap), ordered.size - cap]
      end

      # Write/merge one round file: candidates/<date>-<source>.yaml.
      # A same-day rerun MERGES into the existing round file (rows are
      # unique by input). The source name must be a plain filename
      # component and the resolved path must stay inside the queue -
      # the harvesters never touch the corpus.
      def write(candidates_dir:, run_date:, source:, rows:, scan_note:)
        unless source.match?(/\A[A-Za-z0-9][A-Za-z0-9._-]*\z/)
          raise "unsafe candidate path (source name #{source.inspect})"
        end

        dir = File.expand_path(candidates_dir)
        path = File.join(dir, "#{run_date}-#{source}.yaml")
        unless File.expand_path(path).start_with?(dir + File::SEPARATOR)
          raise "unsafe candidate path (escapes the review queue)"
        end

        merged = existing_rows(path)
        seen = merged.to_h { |row| [row["input"], true] }
        rows.each do |row|
          next if seen[row["input"]]

          seen[row["input"]] = true
          merged << row
        end

        header = {
          "schema" => SCHEMA,
          "source" => source,
          "round" => run_date,
          "scan_note" => scan_note,
          "rows" => merged,
        }
        File.binwrite(path, YAML.dump(header))
        path
      end

      def existing_rows(path)
        return [] unless File.file?(path)

        doc = YAML.safe_load_file(path) || {}
        Array(doc["rows"])
      end

      # The standing queue: counts over every committed candidate file
      # (the coverage-matrix export carries these, so the site sees the
      # review backlog, not just the latest round).
      def queue_counts(candidates_dir)
        by_flavor = Hash.new(0)
        by_classification = Hash.new(0)
        total = 0
        Dir[File.join(candidates_dir, "*.yaml")].sort.each do |path|
          rows = existing_rows(path)
          total += rows.size
          rows.each do |row|
            by_flavor[row["flavor"]] += 1
            by_classification[row["classification"]] += 1
          end
        end
        { "rows" => total, "by_flavor" => by_flavor, "by_classification" => by_classification }
      end
    end
  end
end
