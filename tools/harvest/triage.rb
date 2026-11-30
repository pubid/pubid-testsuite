# frozen_string_literal: true

require "json"
require "open3"

module PubidTests
  module Flywheel
    # The triage wiring: the pipeline emits its pool as
    # pubid-grammar-miss/v1 JSONL ({input, consumer, context, timestamp}
    # - docs/TELEMETRY-INTAKE.md in pubid-grammar) and runs the
    # committed classifier, scripts/telemetry-triage.rb, over it. The
    # script pins parsanol like the specs do (PARSANOL_VERSION) so the
    # parse verdicts match the committed contracts.
    #
    # The engine is the grammar repo's own entrypoint - never a copy:
    # the flywheel always classifies with the inventory the grammar repo
    # actually ships.
    class Triage
      SCRIPT = "scripts/telemetry-triage.rb"
      DEFAULT_PARSANOL_VERSION = "1.5.1.0" # the fleet pin (telemetry-triage.rb's default)

      Result = Data.define(:report, :candidates) do
        def by_input
          @by_input ||= candidates.to_h { |row| [row["input"], row] }
        end
      end

      # miss rows: [{input:, source:}] -> runs the classifier, returns
      # the parsed report + candidate rows. run_timestamp is the miss
      # timestamp (ISO8601; the intake contract wants offset or Z).
      # Raises (fail-closed) when the classifier itself fails.
      def self.run(misses, grammar_dir:, work_dir:, source:,
                   run_timestamp:, parsanol_version: DEFAULT_PARSANOL_VERSION)
        miss_path = File.join(work_dir, "misses-#{source}.jsonl")
        File.binwrite(miss_path, misses.map { |m| JSON.generate(miss(m, run_timestamp)) }
                                  .join("\n") << "\n")

        report_path = File.join(work_dir, "triage-#{source}.report.json")
        candidates_path = File.join(work_dir, "triage-#{source}.candidates.jsonl")
        ok, err = run_script(miss_path, report_path, candidates_path, grammar_dir, parsanol_version)
        raise "telemetry triage failed for #{source}: #{err.lines.last(3).join.strip}" unless ok

        Result.new(
          report: JSON.parse(File.read(report_path)),
          candidates: File.readlines(candidates_path, chomp: true)
                         .reject(&:empty?)
                         .map { |line| JSON.parse(line) }
        )
      end

      # One pubid-grammar-miss/v1 record. `input` is EXACTLY as
      # harvested - never cleaned up; `context` names the source; the
      # run timestamp carries the harvest moment.
      def self.miss(row, run_timestamp)
        {
          "input" => row.fetch("input"),
          "consumer" => "pubid-testsuite-flywheel",
          "context" => row.fetch("source"),
          "timestamp" => run_timestamp,
        }
      end

      # The classifier runs OUT OF PROCESS with the ambient gem env, not
      # this process's bundler one: the flywheel stays gem-free and the
      # engine is whatever the grammar checkout's own pin resolves.
      BUNDLER_ENV_KEYS = %w[BUNDLE_GEMFILE BUNDLE_BIN_PATH BUNDLE_LOCKFILE
                            BUNDLE_SETUP BUNDLER_SETUP BUNDLER_VERSION
                            RUBYOPT RUBYLIB].freeze

      def self.run_script(miss_path, report_path, candidates_path, grammar_dir, parsanol_version)
        env = ENV.to_h
        # nil values UNSET the vars: a spawn env hash patches the parent's
        # environment, deletions would just be absent from the patch.
        BUNDLER_ENV_KEYS.each { |key| env[key] = nil }
        env["PARSANOL_VERSION"] = parsanol_version.to_s
        # chdir: the rubygems bundler plugin activates any Gemfile in the
        # CWD - a clean cwd keeps the classifier on the ambient gem env.
        out, err, status = Open3.capture3(env, RbConfig.ruby,
                                          File.join(grammar_dir, SCRIPT),
                                          miss_path, "--report", report_path,
                                          "--candidates", candidates_path,
                                          chdir: File.dirname(miss_path))
        [status.success?, status.success? ? out : err]
      end
    end
  end
end
