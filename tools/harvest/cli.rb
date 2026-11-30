# frozen_string_literal: true

require "optparse"
require "json"
require "time"
require "tmpdir"

module PubidTests
  module Flywheel
    # The round runner: harvest -> normalize (docid strings only) ->
    # dedupe against the corpus + the queue -> the pubid-grammar
    # telemetry triage -> candidate rows in the review queue -> the
    # coverage-matrix export + the round summary for the review PR.
    #
    # Writes (all outside the corpus):
    #   candidates/<date>-<source>.yaml   the round's candidate rows
    #   candidates/_state/<source>.json   the per-source state
    #   coverage-matrix.json              the coverage export
    #   <work-dir>/{misses,triage}-*      scratch, never committed
    #
    # Never touches tests/; never merges anything.
    class CLI
      DEFAULT_WORK_DIR = File.join(Dir.tmpdir, "pubid-flywheel")

      def self.run(argv)
        new(argv).run
      end

      def initialize(argv)
        @options = parse_options(argv)
        @options[:repo_root] ||= File.expand_path("../..", __dir__)
        @options[:candidates_dir] ||= File.join(@options[:repo_root], "candidates")
        @options[:state_dir] ||= File.join(@options[:candidates_dir], "_state")
        @options[:work_dir] ||= DEFAULT_WORK_DIR
        @options[:grammar_dir] ||= File.expand_path("../pubid-grammar", @options[:repo_root])
        @options[:max_candidates] ||= 500
        @options[:seconds] ||= 900
        @options[:sources] ||= Sources.default_names
        @run_timestamp = Time.now.utc.iso8601
        @run_date = Time.now.utc.strftime("%F")
        @deadline = Time.now + @options[:seconds]
        @candidates_left = @options[:max_candidates]
      end

      attr_reader :options

      def run
        require "fileutils"
        FileUtils.mkdir_p(options[:work_dir])
        FileUtils.mkdir_p(options[:state_dir])

        known = Dedupe.known_inputs(tests_dir: tests_dir, candidates_dir: options[:candidates_dir])
        corpus_counts = Dedupe.corpus_counts(tests_dir)
        summaries = []
        partial = []

        options[:sources].each do |name|
          if Time.now >= @deadline
            partial << name
            summaries << { "source" => name, "status" => "skipped", "reason" => "round budget exhausted" }
            next
          end
          summaries << run_source(name, known)
        rescue BudgetExhausted
          partial << name
          summaries << { "source" => name, "status" => "partial", "reason" => "round budget exhausted mid-source" }
        rescue StandardError => e
          summaries << { "source" => name, "status" => "failed", "reason" => e.message }
        end

        summary = build_summary(summaries, partial)
        matrix = Coverage.build(corpus_counts: corpus_counts, source_summaries: summaries,
                                queue: CandidateRows.queue_counts(options[:candidates_dir]),
                                generated_at: @run_timestamp)
        matrix_path = if options[:skip_matrix]
                        "(skipped)"
                      else
                        Coverage.write(repo_root: options[:repo_root], matrix: matrix)
                      end
        summary_path = File.join(options[:work_dir], "summary.json")
        File.binwrite(summary_path, JSON.pretty_generate(summary) << "\n")
        write_pr_body(summary, matrix)

        print_summary(summary, matrix_path)
        # A genuinely failed source (clone error, bad ref) fails the run -
        # a red flywheel is a signal, never a silent skip. A budget-cut
        # round stays green: the state resumes it next night.
        exit 1 if summaries.any? { |s| s["status"] == "failed" }
        summary
      end

      private

      def run_source(name, known)
        cfg = Sources.fetch(name)
        logger = $stdout
        logger.puts "flywheel: #{name} (#{cfg[:kind]})"
        state = StateStore.load(options[:state_dir], name)
        harvested_at = @run_date

        batch = harvest_batch(name, cfg, state, harvested_at)
        return state_summary(name, state, "unchanged") if batch[:unchanged]

        rows = batch["rows"]
        provenance = rows.to_h do |r|
          [r["input"], { "source_url" => r["source_url"], "harvested_at" => r["harvested_at"] }]
        end
        pool_inputs = rows.map { |r| r["input"] }.uniq
        new_inputs = Dedupe.filter(pool_inputs, known: known)
        covered = pool_inputs.size - new_inputs.size

        result = if new_inputs.empty?
                   nil
                 else
                   Triage.run(new_inputs.map { |i| { "input" => i, "source" => name } },
                              grammar_dir: options[:grammar_dir], work_dir: options[:work_dir],
                              source: name, run_timestamp: @run_timestamp)
                 end

        summary = finish_round(name, cfg, state, batch, result,
                               pool_inputs, new_inputs, covered, provenance, known)
        state.save
        summary
      end

      # The per-source harvest: git datasets sync a shallow clone and
      # scan (delta when the previous head is still local, full
      # otherwise); crossref walks the newest pages.
      def harvest_batch(name, cfg, state, harvested_at)
        case cfg[:kind]
        when :relaton_data
          src = GitSource.new(repo: cfg[:repo], ref: cfg[:ref], work_dir: options[:work_dir])
          sync = src.sync(last_commit: state["last_commit"])
          return { unchanged: true } if sync.unchanged?

          files = sync.files.map { |f| f.start_with?("/") ? f : File.join(src.dir, f) }
          batch = RelatonData.harvest(files: files, repo: cfg[:repo], sha: sync.head_sha,
                                      harvested_at: harvested_at, deadline: @deadline)
          batch.merge(head_sha: sync.head_sha, scan_mode: sync.mode)
        when :crossref
          batch = Crossref.new(mailto: options[:crossref_mailto],
                               page_rows: options[:crossref_page_rows],
                               max_pages: options[:crossref_max_pages],
                               deadline: @deadline)
                     .harvest(state: state, harvested_at: harvested_at)
          batch.merge(head_sha: nil, scan_mode: "walk")
        else
          raise Error, "unknown source kind: #{cfg[:kind]}"
        end
      end

      # Classify, propose, account, and stamp the state.
      def finish_round(name, cfg, state, batch, result, pool_inputs, new_inputs,
                       covered, provenance, known)
        all_rows = result ? CandidateRows.build(result.candidates, source: name,
                                                provenance: provenance,
                                                commit: batch[:head_sha], ref: cfg[:ref]) : []
        proposals = all_rows.reject { |row| known.include?(row["input"]) }
        selected = []
        overflow = 0
        if @candidates_left.positive? && proposals.any?
          selected, overflow = CandidateRows.select(proposals, cap: @candidates_left)
          path = CandidateRows.write(candidates_dir: options[:candidates_dir], run_date: @run_date,
                                     source: name, rows: selected,
                                     scan_note: "scan: #{batch[:scan_mode]} @ #{(batch[:head_sha] || "").slice(0, 12)}")
          selected.each { |row| known << row["input"] }
          @candidates_left -= selected.size
          puts "    proposed #{selected.size} rows (overflow #{overflow}) -> #{File.basename(path)}"
        end

        by_flavor = all_rows.group_by { |r| r["flavor"] }
                            .to_h { |flavor, rs| [flavor, rs.size] }
        by_class = all_rows.group_by { |r| r["classification"] }
                           .to_h { |klass, rs| [klass, rs.size] }

        state.update(
          "kind" => cfg[:kind].to_s,
          "last_commit" => batch[:head_sha],
          "last_ref" => cfg[:ref],
          "complete" => true,
          "scan_mode" => batch[:scan_mode],
          "pool" => merge_pool(state["pool"], batch, by_flavor, pool_inputs.size, covered),
          "proposals" => add_counts(state["proposals"], {
                                      "total" => selected.size,
                                      "by_classification" => selected.group_by { |r| r["classification"] }
                                                                     .to_h { |k, rs| [k, rs.size] },
                                      "overflow" => overflow,
                                    }),
        )

        {
          "source" => name,
          "status" => "ok",
          "commit" => batch[:head_sha],
          "scan_mode" => batch[:scan_mode],
          "scanned" => batch["scanned"],
          "extract_errors" => batch["extract_errors"],
          # Pool accounting is the state's post-round view: a full scan
          # replaced it, a delta added to it.
          "pool_unique" => state["pool"]["unique"],
          "pool_by_flavor" => state["pool"]["by_flavor"],
          "covered" => state["pool"]["covered"],
          "new" => new_inputs.size,
          "classified" => by_class,
          "proposed" => selected.size,
          "proposed_by_flavor" => selected.group_by { |r| r["flavor"] }
                                          .to_h { |flavor, rs| [flavor, rs.size] },
          "overflow" => overflow,
        }
      end

      # The summary a source contributes on a night it did nothing (its
      # commit is unchanged): the persisted pool accounting keeps the
      # coverage matrix complete.
      def state_summary(name, state, status)
        pool = state["pool"].to_h
        {
          "source" => name,
          "status" => status,
          "scan_mode" => status,
          "pool_unique" => pool["unique"].to_i,
          "pool_by_flavor" => pool["by_flavor"].to_h,
          "covered" => pool["covered"].to_i,
          "classified" => {},
          "proposed" => 0,
        }
      end

      # The pool accounting: a full scan replaces the pool, a delta (or
      # a crossref walk) adds to it.
      def merge_pool(previous, batch, by_flavor, unique, covered)
        base = if batch[:scan_mode] == "full"
                 { "commit" => nil, "unique" => 0, "covered" => 0, "by_flavor" => {} }
               else
                 normalize_pool(previous)
               end
        base["commit"] = batch[:head_sha]
        base["unique"] += unique
        base["covered"] += covered
        by_flavor.each { |flavor, n| base["by_flavor"][flavor] = (base["by_flavor"][flavor] || 0) + n }
        base
      end

      def normalize_pool(previous)
        prev = previous.to_h
        {
          "commit" => prev["commit"],
          "unique" => prev["unique"].to_i,
          "covered" => prev["covered"].to_i,
          "by_flavor" => prev["by_flavor"].to_h,
        }
      end

      def add_counts(previous, delta)
        prev = previous.to_h
        prev["total"] = prev["total"].to_i + delta["total"]
        prev["overflow"] = prev["overflow"].to_i + delta["overflow"]
        prev["by_classification"] = prev["by_classification"].to_h
        delta["by_classification"].each do |k, n|
          prev["by_classification"][k] = (prev["by_classification"][k] || 0) + n
        end
        prev
      end

      def build_summary(summaries, partial)
        ok = summaries.select { |s| s["status"] == "ok" }
        {
          "schema" => "pubid-testsuite/flywheel-round/1",
          "round" => @run_date,
          "timestamp" => @run_timestamp,
          "sources" => summaries,
          "partial" => partial,
          "totals" => {
            "proposed" => ok.sum { |s| s["proposed"] },
            "overflow" => ok.sum { |s| s["overflow"] },
            "pool" => ok.sum { |s| s["pool_unique"] },
            "new" => ok.sum { |s| s["new"] },
            "parse_bugs" => ok.sum { |s| s["classified"]["parse_bug"].to_i },
          },
          "candidates_left" => @candidates_left,
        }
      end

      # The review-PR body (always rendered to a file; gh consumes it
      # via --body-file). References #131 and the umbrella pubid#809.
      def write_pr_body(summary, _matrix)
        path = options[:pr_body] || File.join(options[:work_dir], "pr-body.md")
        ok = summary["sources"].select { |s| s["status"] == "ok" }
        lines = [<<~HEADER.chomp]
          ## Flywheel round #{summary["round"]}

          Nightly harvest -> normalize (docid strings only) -> dedupe -> the pubid-grammar telemetry triage (`pubid-grammar-miss/v1`) -> candidate rows. Part of the attestation flywheel (#131, umbrella pubid/pubid#809); the triage pipeline is pubid/pubid-grammar#150.

          | source | scan | pool | covered | parses_clean | parse_bug | grammar_gap | new_flavor | proposed | overflow |
          |---|---|---|---|---|---|---|---|---|---|
        HEADER
        ok.each do |s|
          c = s["classified"]
          lines << "| #{s["source"]} | #{s["scan_mode"]} | #{s["pool_unique"]} | #{s["covered"]} | " \
                   "#{c["parses_clean"].to_i} | #{c["parse_bug"].to_i} | #{c["grammar_gap"].to_i} | " \
                   "#{c["new_flavor"].to_i} | #{s["proposed"]} | #{s["overflow"]} |"
        end
        summary["sources"].select { |s| s["status"] != "ok" }.each do |s|
          lines << "| #{s["source"]} | #{s["status"]} | | | | | | | | |"
        end
        lines << <<~FOOTER

          Every candidate row carries provenance: the dataset file's URL (pinned to the harvested commit) + the harvest date.

          **Review queue only.** This PR is NEVER auto-merged; candidates become corpus rows through the round mechanics after human review. Rejected rows go to `candidates/_rejected.yaml` (they are never re-proposed).

          The corpus gates never loosen: nothing here touches `tests/`.
        FOOTER
        File.binwrite(path, lines.join("\n"))
        path
      end

      def print_summary(summary, matrix_path)
        puts "flywheel round #{summary['round']}: " \
             "#{summary['totals']['new']} new of #{summary['totals']['pool']} pool rows, " \
             "#{summary['totals']['proposed']} proposed (#{summary['totals']['parse_bugs']} parse_bug signals)"
        puts "coverage matrix: #{matrix_path}"
        puts "partial sources: #{summary['partial'].join(', ')}" unless summary["partial"].empty?
      end

      def tests_dir
        @tests_dir ||= File.join(options[:repo_root], "tests")
      end

      def parse_options(argv)
        opts = {
          crossref_page_rows: 100,
          crossref_max_pages: 5,
          crossref_mailto: "contact@relaton.org",
        }
        OptionParser.new do |op|
          op.banner = "usage: ruby tools/harvest/run.rb [options]"
          op.on("--sources LIST", "comma-separated sources (default: the relaton-data-* set)") do |v|
            opts[:sources] = v.split(",").map(&:strip).reject(&:empty?)
          end
          op.on("--all", "the relaton set + the optional public source (crossref)") do
            opts[:sources] = Sources.default_names + ["crossref"]
          end
          op.on("--work-dir PATH", "scratch dir for clones + triage artifacts (default: #{DEFAULT_WORK_DIR})") { |v| opts[:work_dir] = v }
          op.on("--candidates-dir PATH", "the review queue (default: <repo>/candidates)") { |v| opts[:candidates_dir] = v }
          op.on("--repo-root PATH", "the testsuite repo root (default: derived)") { |v| opts[:repo_root] = v }
          op.on("--grammar-dir PATH", "the pubid-grammar checkout (default: sibling)") { |v| opts[:grammar_dir] = v }
          op.on("--max-candidates N", Integer, "candidate rows proposed per round (default: 500)") { |v| opts[:max_candidates] = v }
          op.on("--seconds N", Integer, "wall-clock budget for the whole round (default: 900)") { |v| opts[:seconds] = v }
          op.on("--crossref-mailto ADDR", "the polite-pool contact for the crossref source") { |v| opts[:crossref_mailto] = v }
          op.on("--crossref-max-pages N", Integer, "crossref pages per round (default: 5)") { |v| opts[:crossref_max_pages] = v }
          op.on("--crossref-page-rows N", Integer, "crossref rows per page (default: 100)") { |v| opts[:crossref_page_rows] = v }
          op.on("--pr-body PATH", "where to render the review-PR body (default: <work-dir>/pr-body.md)") { |v| opts[:pr_body] = v }
          op.on("--skip-matrix", "skip the coverage-matrix.json write (probe runs)") { |v| opts[:skip_matrix] = v }
        end.parse!(argv)
        opts
      end
    end
  end
end
