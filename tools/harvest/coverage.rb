# frozen_string_literal: true

require "json"

module PubidTests
  module Flywheel
    # The coverage-matrix export: the machine-readable which-flavors-are-
    # thin report. Corpus cases per flavor vs the harvest pool attributed
    # to that flavor (the triage's flavor detection over the attested
    # pool), plus what the corpus already covers and what the queue has
    # proposed. Written to coverage-matrix.json at the repo root - the
    # site consumes the artifact, the review PR carries the diff.
    module Coverage
      SCHEMA = "pubid-testsuite/coverage-matrix/1"
      OUTPUT = "coverage-matrix.json"

      module_function

      # corpus_counts: Dedupe.corpus_counts(tests_dir)
      # source_summaries: the run's per-source summaries (see CLI).
      # queue: CandidateRows.queue_counts - the standing review backlog.
      def build(corpus_counts:, source_summaries:, queue:, generated_at:)
        flavors = corpus_counts.map do |flavor, counts|
          pool = source_summaries.sum { |s| s.dig("pool_by_flavor", flavor).to_i }
          proposed = source_summaries.sum { |s| s.dig("proposed_by_flavor", flavor).to_i }
          cases = counts["cases"].to_i
          {
            "flavor" => flavor,
            "cases" => cases,
            "canonical" => counts["canonical"].to_i,
            "debt" => counts["debt"].to_i,
            "negatives" => counts["negatives"].to_i,
            "harvest_pool" => pool,
            "proposed" => proposed,
            "queue" => queue["by_flavor"].to_h[flavor].to_i,
            # Thin: the attested real-world pool attributed to this
            # flavor is bigger than the corpus records for it.
            "thin" => pool > cases,
            "sources" => source_summaries.filter_map do |s|
              n = s.dig("pool_by_flavor", flavor)
              next if n.nil?

              { "source" => s["source"], "pool" => n,
                "proposed" => s.dig("proposed_by_flavor", flavor).to_i }
            end,
          }
        end
        {
          "format" => SCHEMA,
          "generated_at" => generated_at,
          "generator" => "tools/harvest (the attestation flywheel, pubid/pubid-testsuite#131)",
          "corpus" => {
            "flavors" => corpus_counts.size,
            "cases" => corpus_counts.values.sum { |c| c["cases"].to_i },
          },
          "queue" => queue.slice("rows", "by_classification"),
          "sources" => source_summaries.map do |s|
            s.slice("source", "status", "scan_mode", "pool_unique", "covered",
                    "classified", "proposed", "overflow", "extract_errors")
          end,
          "flavors" => flavors,
          "thin_flavors" => flavors.select { |f| f["thin"] }.map { |f| f["flavor"] },
        }
      end

      def write(repo_root:, matrix:)
        path = File.join(repo_root, OUTPUT)
        # Only the content carries: a night where nothing but the
        # timestamp moved leaves the artifact alone (no commit churn).
        if File.file?(path)
          previous = begin
            JSON.parse(File.read(path))
          rescue StandardError
            nil
          end
          content_keys = %w[corpus queue sources flavors thin_flavors]
          if previous && content_keys.all? { |key| previous[key] == matrix[key] }
            return path
          end
        end
        File.binwrite(path, JSON.pretty_generate(matrix) << "\n")
        path
      end
    end
  end
end
