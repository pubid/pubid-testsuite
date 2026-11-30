# frozen_string_literal: true

require "yaml"

module PubidTests
  module Flywheel
    # The relaton-data-* extractor: the docidentifier strings ARE the
    # harvest. Every non-URN docidentifier content of every data file
    # becomes one attested row (the ISO datasets carry several real
    # spellings per document - the dated, the reference and the
    # undated forms are all attested identifiers).
    #
    # Each row carries provenance: the dataset file's URL pinned to the
    # harvested commit + the harvest date. A file that does not parse
    # is counted and reported - never silently dropped.
    module RelatonData
      module_function

      # rows: array of {input, source_url, harvested_at, path};
      # returns a Harvest::Batch-style hash:
      #   {rows:, duplicates:, extract_errors:, scanned:}
      def harvest(files:, repo:, sha:, harvested_at:, deadline: nil, logger: $stdout)
        rows = []
        errors = 0
        scanned = 0
        seen = {}

        files.each do |file|
          raise BudgetExhausted, "relaton scan out of budget" if deadline && Time.now >= deadline

          scanned += 1
          begin
            doc = YAML.safe_load_file(file, aliases: true)
          rescue StandardError
            errors += 1
            next
          end
          Array(doc.is_a?(Hash) && doc["docidentifier"]).each do |di|
            input = identifier_string(di)
            next if input.nil?

            first = seen[input]
            if first
              first["occurrences"] += 1
              next
            end
            row = {
              "input" => input,
              "source_url" => source_url(repo, sha, relative_path(file)),
              "harvested_at" => harvested_at,
              "occurrences" => 1,
            }
            seen[input] = row
            rows << row
          end
        end
        logger.puts "    relaton-data: #{scanned} files, #{rows.size} unique docids, " \
                    "#{errors} extract errors" if logger

        { "rows" => rows, "extract_errors" => errors, "scanned" => scanned }
      end

      # The docid string of one docidentifier entry, or nil when the
      # entry is not an identifier string (URNs, structured ids, junk).
      def identifier_string(di)
        return nil unless di.is_a?(Hash)

        content = di["content"]
        return nil unless content.is_a?(String)
        return nil if content.empty?
        return nil if di["type"] == "URN"
        return nil if content.match?(/\Aurn:/i)

        content
      end

      def source_url(repo, sha, rel_path)
        "https://github.com/#{repo}/blob/#{sha}/#{rel_path}"
      end

      def relative_path(file)
        # Delta scans hand us repo-relative paths; full scans hand us
        # absolute ones. Normalize both to the repo-relative form.
        file.sub(/\A.*\/data\//, "data/")
      end
    end
  end
end
