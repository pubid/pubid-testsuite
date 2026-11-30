# frozen_string_literal: true

require "json"
require "net/http"
require "time"

module PubidTests
  module Flywheel
    # The optional public non-github source: the Crossref works API over
    # standards-adjacent DOIs (filter=type:standard). Rate-limited-open:
    # the polite pool is honored (a declared mailto, one page per
    # poll-interval, Retry-After respected on 429). The walk is
    # newest-first and budgeted (a bounded number of pages per run);
    # incrementality comes from the dedupe layer - DOIs already in the
    # corpus or the queue are never re-proposed.
    class Crossref
      API = "https://api.crossref.org/works"
      # Newest first so a nightly walk sees what appeared since the
      # last one without ever paging the whole 400k-strong history.
      QUERY = { "filter" => "type:standard", "sort" => "created", "order" => "desc" }.freeze
      RATE_LIMIT_SECONDS = 1.0 # the polite pool: max ~1 request/second

      # options: mailto:, page_rows:, max_pages:, deadline:, logger:
      def initialize(mailto:, **options)
        @mailto = mailto
        @page_rows = options.fetch(:page_rows, 100)
        @max_pages = options.fetch(:max_pages, 5)
        @deadline = options[:deadline]
        @logger = options.fetch(:logger, $stdout)
      end

      # state: the source's StateStore (accounting only - the walk is
      # always newest-first). Returns
      # {rows:, extract_errors:, scanned:, complete:}.
      def harvest(state:, harvested_at:, deadline: @deadline)
        rows = []
        cursor = "*"
        complete = false
        pages = 0

        while pages < @max_pages
          raise BudgetExhausted, "crossref walk out of budget" if deadline && Time.now >= deadline

          body = get(cursor)
          items = body.dig("message", "items") || []
          items.each do |item|
            doi = item["DOI"]
            next unless doi.is_a?(String) && !doi.empty?

            rows << {
              "input" => doi,
              "source_url" => "https://doi.org/#{doi}",
              "harvested_at" => harvested_at,
              "occurrences" => 1,
            }
          end
          pages += 1
          next_cursor = body.dig("message", "next-cursor")
          if next_cursor.nil? || items.empty?
            complete = true
            break
          end
          cursor = next_cursor
          sleep RATE_LIMIT_SECONDS
        end

        @logger.puts "    crossref: #{pages} pages, #{rows.size} DOIs " \
                     "(source drained: #{complete})" if @logger
        { "rows" => rows, "extract_errors" => 0, "scanned" => pages, "complete" => complete }
      end

      private

      def get(cursor)
        uri = URI(API)
        uri.query = URI.encode_www_form(QUERY.merge(
                                          "rows" => @page_rows,
                                          "cursor" => cursor,
                                          "mailto" => @mailto,
                                        ))
        res = nil
        loop do
          req = Net::HTTP::Get.new(uri)
          req["User-Agent"] = "pubid-flywheel/1.0 (pubid/pubid-testsuite#131; mailto:#{@mailto})"
          res = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true) { |http| http.request(req) }
          retry_after = res["Retry-After"]
          if res.code == "429" && retry_after
            sleep(Float(retry_after))
            next
          end
          break
        end
        raise "crossref returned #{res.code}" unless res.code == "200"

        JSON.parse(res.body)
      end
    end
  end
end
