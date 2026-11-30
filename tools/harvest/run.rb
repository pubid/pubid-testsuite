#!/usr/bin/env ruby
# frozen_string_literal: true

# The attestation flywheel round runner (pubid/pubid-testsuite#131,
# umbrella pubid/pubid#809). One invocation = one round:
#
#   ruby tools/harvest/run.rb                       # the relaton-data-* set
#   ruby tools/harvest/run.rb --sources relaton-data-iec --max-candidates 200
#   ruby tools/harvest/run.rb --all                 # + the crossref source
#
# Gem-free (stdlib only): the classification engine is pubid-grammar's
# committed scripts/telemetry-triage.rb, run out-of-process against the
# --grammar-dir checkout (default: the ../pubid-grammar sibling).
#
# Writes: candidates/<date>-<source>.yaml, candidates/_state/<source>.json,
# coverage-matrix.json. NEVER writes into tests/.

module PubidTests
  autoload :Flywheel, File.expand_path("../harvest.rb", __dir__)
end

PubidTests::Flywheel::CLI.run(ARGV.dup)
