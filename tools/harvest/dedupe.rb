# frozen_string_literal: true

require "yaml"
require "set"

module PubidTests
  module Flywheel
    # The dedupe layer: an attested string that the corpus (or a prior
    # flywheel round) already records is NEVER re-proposed. The known
    # set is assembled from the corpus rows (canonical human renderings,
    # aliases, debt/negative inputs, normalization spellings) and from
    # the committed candidate queue itself (proposed rows + the
    # reviewer-maintained _rejected ledger).
    module Dedupe
      STATE_FILE = "_status.yaml"
      REJECTED_FILE = "_rejected.yaml"

      module_function

      # The full known-input set over the corpus + the candidate queue.
      def known_inputs(tests_dir:, candidates_dir:)
        corpus_inputs(tests_dir).merge(candidate_inputs(candidates_dir))
      end

      # inputs: Enumerable of strings -> those not already known.
      def filter(inputs, known:)
        inputs.reject { |input| known.include?(input) }
      end

      # Per-flavor corpus accounting for the coverage matrix. Cases are
      # the recorded expectations: canonical rows + debt + negatives
      # (aliases and normalization spellings are extra surfaces of the
      # same cases, reported separately).
      def corpus_counts(tests_dir)
        flavors = Dir[File.join(tests_dir, "*")].select { |p| File.directory?(p) }.sort
        flavors.to_h do |flavor|
          counts = Hash.new(0)
          Dir[File.join(flavor, "*.yaml")].sort.each do |path|
            name = File.basename(path)
            next if name == STATE_FILE

            rows = YAML.safe_load_file(path) || []
            case name
            when "_negative.yaml"
              counts[:negatives] += rows.size
            when "_debt.yaml"
              counts[:debt] += rows.size
            when "_normalization.yaml"
              counts[:normalizations] += rows.size
            else
              rows.each do |row|
                next unless row.is_a?(Hash)

                counts[:canonical] += 1 if row["identifier"]
                if row["non_normalized_aliases"]
                  counts[:aliases] += row["non_normalized_aliases"].size
                end
              end
            end
          end
          counts[:cases] = counts[:canonical] + counts[:debt] + counts[:negatives]
          [File.basename(flavor),
           { "canonical" => counts[:canonical], "aliases" => counts[:aliases],
             "debt" => counts[:debt], "negatives" => counts[:negatives],
             "normalizations" => counts[:normalizations], "cases" => counts[:cases] }]
        end
      end

      def corpus_inputs(tests_dir)
        set = Set.new
        Dir[File.join(tests_dir, "*", "*.yaml")].sort.each do |path|
          next if File.basename(path) == STATE_FILE

          set.merge(string_inputs(YAML.safe_load_file(path) || []))
        end
        set
      end

      def candidate_inputs(candidates_dir)
        set = Set.new
        return set unless candidates_dir && File.directory?(candidates_dir)

        Dir[File.join(candidates_dir, "*.yaml")].sort.each do |path|
          doc = YAML.safe_load_file(path)
          # Round files are {schema:, rows: [...]} headers; anything else
          # (a bare array ledger, e.g. _rejected.yaml) is read as-is.
          rows = doc.is_a?(Hash) ? doc["rows"] : doc
          Array(rows).each do |row|
            next unless row.is_a?(Hash)

            input = row["input"]
            set << input if input.is_a?(String)
          end
        end
        set
      end

      # Every attested string in a corpus/candidate payload: "input",
      # "representations.human", "non_normalized_aliases[].spelling",
      # the from/to of a normalization pair.
      def string_inputs(payload)
        strings = []
        Array(payload).each do |row|
          next unless row.is_a?(Hash)

          strings << row["input"] if row["input"].is_a?(String)
          human = row.dig("representations", "human")
          strings << human if human.is_a?(String)
          Array(row["non_normalized_aliases"]).each do |alias_row|
            spelling = alias_row.is_a?(Hash) ? alias_row["spelling"] : nil
            strings << spelling if spelling.is_a?(String)
          end
          %w[from to].each do |key|
            strings << row[key] if row[key].is_a?(String)
          end
        end
        strings
      end
    end
  end
end
