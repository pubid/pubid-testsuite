# frozen_string_literal: true

module PubidTests
  # The attestation flywheel (pubid/pubid-testsuite#131, umbrella
  # pubid/pubid#809): nightly harvests of real-world identifiers ->
  # the pubid-grammar telemetry triage -> candidate corpus rows -> the
  # review queue.
  #
  #   harvest -> normalize (docid strings only) -> dedupe against the
  #   corpus -> triage (pubid-grammar-miss/v1) -> candidate rows ->
  #   review PR (label "flywheel", NEVER auto-merged)
  #
  # Layout:
  #   - Sources: the relaton-data-* datasets (ours) first; Crossref is
  #     the optional public non-github source (rate-limited-open).
  #   - Every harvested row carries provenance: the source file's URL
  #     (pinned to the harvested commit) + the harvest date.
  #   - State per source: candidates/_state/<source>.json (last commit,
  #     scan mode, pool accounting) - the nightly never re-proposes.
  #   - The harvesters NEVER write into tests/: output goes to the
  #     candidates/ review queue only; the corpus gates never loosen.
  module Flywheel
    Error = Class.new(StandardError)
    # Raised when a run's time budget runs out mid-source: the round
    # stays partial (state.complete = false), the next nightly resumes.
    BudgetExhausted = Class.new(Error)

    autoload :CLI,           "#{__dir__}/harvest/cli.rb"
    autoload :Sources,       "#{__dir__}/harvest/sources.rb"
    autoload :StateStore,    "#{__dir__}/harvest/state_store.rb"
    autoload :GitSource,     "#{__dir__}/harvest/git_source.rb"
    autoload :RelatonData,   "#{__dir__}/harvest/relaton_data.rb"
    autoload :Crossref,      "#{__dir__}/harvest/crossref.rb"
    autoload :Dedupe,        "#{__dir__}/harvest/dedupe.rb"
    autoload :Triage,        "#{__dir__}/harvest/triage.rb"
    autoload :CandidateRows, "#{__dir__}/harvest/candidate_rows.rb"
    autoload :Coverage,      "#{__dir__}/harvest/coverage.rb"
  end
end
