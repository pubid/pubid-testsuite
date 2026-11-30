# frozen_string_literal: true

require "yaml"
require "json"
require "fileutils"
require "tmpdir"

# Tool-guard specs for the attestation flywheel (pubid/pubid-testsuite#131).
# All offline: fixtures live in tmp dirs; the classification engine is
# NOT invoked (the triage wiring is exercised by the nightly round).

module PubidTests
  autoload :Flywheel, File.expand_path("../tools/harvest.rb", __dir__)
end

RSpec.describe PubidTests::Flywheel::StateStore do
  let(:state_dir) { Dir.mktmpdir }
  let(:store) { described_class.load(state_dir, "relaton-data-iec") }

  after { FileUtils.rm_rf(state_dir) }

  it "stamps its schema and source on a fresh state" do
    store.save
    stored = JSON.parse(File.read(store.path))
    expect(stored["schema"]).to eq("pubid-testsuite/flywheel-state/1")
    expect(stored["source"]).to eq("relaton-data-iec")
    expect(stored["complete"]).to be(false)
  end

  it "keeps unknown keys across a load (forward compatibility)" do
    File.write(File.join(state_dir, "relaton-data-iec.json"), JSON.generate("future_key" => 1))
    store = described_class.load(state_dir, "relaton-data-iec")
    expect(store["future_key"]).to eq(1)
  end

  it "updates and round-trips the pool accounting" do
    store.update("last_commit" => "abc123", "complete" => true)
    store.save
    reloaded = described_class.load(state_dir, "relaton-data-iec")
    expect(reloaded["last_commit"]).to eq("abc123")
    expect(reloaded["complete"]).to be(true)
  end
end

RSpec.describe PubidTests::Flywheel::RelatonData do
  it "takes every non-URN docidentifier string as the harvest" do
    expect(described_class.identifier_string(
             { "content" => "CISPR 1:1961", "type" => "IEC", "primary" => true }
           )).to eq("CISPR 1:1961")
    expect(described_class.identifier_string(
             { "content" => "AWI IWA 47", "type" => "ISO" }
           )).to eq("AWI IWA 47")
  end

  it "skips URN identifiers and non-strings" do
    expect(described_class.identifier_string(
             { "content" => "urn:iec:std:cispr:1:1961", "type" => "URN" }
           )).to be_nil
    expect(described_class.identifier_string(
             { "content" => "urn:iso:std:iso:iwa:47", "type" => "iso-undated" }
           )).to be_nil
    expect(described_class.identifier_string({ "content" => 12_345 })).to be_nil
    expect(described_class.identifier_string("junk")).to be_nil
  end

  it "pins provenance to the harvested commit" do
    url = described_class.source_url("relaton/relaton-data-iec", "deadbeef",
                                     "data/cispr-1-1961.yaml")
    expect(url).to eq("https://github.com/relaton/relaton-data-iec/blob/deadbeef/data/cispr-1-1961.yaml")
  end
end

RSpec.describe PubidTests::Flywheel::Dedupe do
  let(:tests_dir) do
    dir = File.join(Dir.mktmpdir, "tests")
    FileUtils.mkdir_p(File.join(dir, "iec"))
    File.write(File.join(dir, "iec", "canonical.yaml"), YAML.dump([
      { "id" => "iec.x.1", "identifier" => { "_type" => "pubid:iec:iso", "number" => 1 },
        "representations" => { "human" => "ISO/IEC 17025:2017" },
        "non_normalized_aliases" => [{ "spelling" => "ISO/IEC 17025:2017 (E)" }] },
      { "id" => "iec.x.2", "input" => "IEC 60050-802/COR1/FRAGC1 ED1", "expect" => { "error" => { "code" => "parse_failed" } } },
    ]))
    File.write(File.join(dir, "iec", "_negative.yaml"), YAML.dump(
      [{ "id" => "iec.neg.1", "input" => "IEC BAD", "expect" => { "error" => { "code" => "parse_failed" } } }]
    ))
    File.write(File.join(dir, "iec", "_normalization.yaml"), YAML.dump(
      [{ "from" => "IEC/FDAM 60038-1", "to" => "IEC 60038-1/FDAM 1" }]
    ))
    dir
  end

  let(:candidates_dir) do
    dir = File.join(Dir.mktmpdir, "candidates")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "2026-11-30-relaton-data-iec.yaml"), YAML.dump(
      "schema" => "pubid-testsuite/flywheel-candidates/1", "rows" => [
        { "input" => "CISPR 14-1/FRAGF ED7", "classification" => "grammar_gap" },
      ]
    ))
    File.write(File.join(dir, "_rejected.yaml"), YAML.dump(
      [{ "input" => "IEC REJECTED" }]
    ))
    dir
  end

  after do
    FileUtils.rm_rf(tests_dir)
    FileUtils.rm_rf(candidates_dir)
  end

  it "knows every attested string surface of the corpus" do
    known = described_class.known_inputs(tests_dir: tests_dir, candidates_dir: candidates_dir)
    ["ISO/IEC 17025:2017", "ISO/IEC 17025:2017 (E)", "IEC 60050-802/COR1/FRAGC1 ED1",
     "IEC BAD", "IEC/FDAM 60038-1", "IEC 60038-1/FDAM 1"].each do |input|
      expect(known).to include(input)
    end
  end

  it "never re-proposes the queue or the rejected ledger" do
    known = described_class.known_inputs(tests_dir: tests_dir, candidates_dir: candidates_dir)
    expect(known).to include("CISPR 14-1/FRAGF ED7")
    expect(known).to include("IEC REJECTED")
  end

  it "filters the pool against the known set" do
    known = described_class.known_inputs(tests_dir: tests_dir, candidates_dir: candidates_dir)
    fresh = described_class.filter(["CISPR 1:1961", "ISO/IEC 17025:2017"], known: known)
    expect(fresh).to eq(["CISPR 1:1961"])
  end

  it "counts cases per flavor as canonical + debt + negatives" do
    counts = described_class.corpus_counts(tests_dir)
    expect(counts["iec"]).to eq(
      "negatives" => 1, "debt" => 0, "normalizations" => 1,
      "canonical" => 1, "aliases" => 1, "cases" => 2
    )
  end
end

RSpec.describe PubidTests::Flywheel::CandidateRows do
  let(:triage_rows) do
    [
      { "input" => "CISPR 14-1/FRAGF ED7", "kind" => "accept", "flavor" => "iec",
        "classification" => "grammar_gap", "occurrences" => 1 },
      { "input" => "CISPR 1:1961", "kind" => "accept", "flavor" => "iec",
        "classification" => "consumer_bug", "occurrences" => 2 },
      { "input" => "MYSTERY DOC 1", "kind" => "accept", "flavor" => "unknown",
        "classification" => "new_flavor", "occurrences" => 1 },
    ]
  end

  let(:provenance) do
    { "CISPR 14-1/FRAGF ED7" => { "source_url" => "https://example/u1", "harvested_at" => "2026-11-30" },
      "CISPR 1:1961" => { "source_url" => "https://example/u2", "harvested_at" => "2026-11-30" },
      "MYSTERY DOC 1" => { "source_url" => "https://example/u3", "harvested_at" => "2026-11-30" } }
  end

  it "translates the triage verdicts into the attestation vocabulary" do
    rows = described_class.build(triage_rows, source: "relaton-data-iec",
                                 provenance: provenance, commit: "abc", ref: "v2")
    expect(rows.map { |r| r["classification"] }).to eq(%w[grammar_gap parses_clean new_flavor])
  end

  it "raises on an unmapped classification (fail-closed)" do
    rows = triage_rows + [{ "input" => "X", "kind" => "accept", "flavor" => "iec",
                            "classification" => "brand_new", "occurrences" => 1 }]
    expect { described_class.build(rows, source: "s", provenance: {}, commit: "abc", ref: "v2") }
      .to raise_error(/unmapped triage classification/)
  end

  it "orders by review priority then input, and caps" do
    rows = described_class.build(triage_rows, source: "s", provenance: provenance, commit: "abc", ref: "v2")
    selected, overflow = described_class.select(rows, cap: 2)
    expect(selected.map { |r| r["input"] }).to eq(["CISPR 14-1/FRAGF ED7", "CISPR 1:1961"])
    expect(overflow).to eq(1)
  end

  it "writes the review file with provenance and merges same-day reruns" do
    dir = Dir.mktmpdir
    begin
      rows = described_class.build(triage_rows, source: "relaton-data-iec",
                                   provenance: provenance, commit: "abc", ref: "v2")
      described_class.write(candidates_dir: dir, run_date: "2026-11-30",
                            source: "relaton-data-iec", rows: rows.first(2), scan_note: "scan: full @ abc")
      described_class.write(candidates_dir: dir, run_date: "2026-11-30",
                            source: "relaton-data-iec", rows: rows, scan_note: "scan: full @ abc")
      doc = YAML.safe_load_file(File.join(dir, "2026-11-30-relaton-data-iec.yaml"))
      expect(doc["schema"]).to eq("pubid-testsuite/flywheel-candidates/1")
      expect(doc["rows"].size).to eq(3)
      expect(doc["rows"].first["source_url"]).to eq("https://example/u1")
    ensure
      FileUtils.rm_rf(dir)
    end
  end

  it "refuses to write outside the review queue" do
    expect do
      described_class.write(candidates_dir: "candidates", run_date: "2026-11-30",
                            source: "../../tests/iec/evil", rows: [], scan_note: "")
    end.to raise_error(/unsafe candidate path/)
    expect do
      described_class.write(candidates_dir: "candidates", run_date: "2026-11-30",
                            source: "../..", rows: [], scan_note: "")
    end.to raise_error(/unsafe candidate path/)
  end

  it "counts the standing queue across committed round files" do
    dir = Dir.mktmpdir
    begin
      rows = described_class.build(triage_rows, source: "s", provenance: provenance, commit: "abc", ref: "v2")
      described_class.write(candidates_dir: dir, run_date: "2026-11-30", source: "a", rows: rows, scan_note: "n")
      counts = described_class.queue_counts(dir)
      expect(counts["rows"]).to eq(3)
      expect(counts["by_flavor"]).to eq("iec" => 2, "unknown" => 1)
      expect(counts["by_classification"]).to eq("grammar_gap" => 1, "parses_clean" => 1, "new_flavor" => 1)
    ensure
      FileUtils.rm_rf(dir)
    end
  end
end

RSpec.describe PubidTests::Flywheel::Triage do
  it "emits exact pubid-grammar-miss/v1 records" do
    miss = described_class.miss({ "input" => "CISPR 1:1961", "source" => "relaton-data-iec" },
                                "2026-11-30T05:00:00Z")
    expect(miss).to eq(
      "input" => "CISPR 1:1961",
      "consumer" => "pubid-testsuite-flywheel",
      "context" => "relaton-data-iec",
      "timestamp" => "2026-11-30T05:00:00Z"
    )
  end

  it "runs the grammar repo's committed classifier end to end" do
    grammar_dir = File.expand_path("../../pubid-grammar", __dir__)
    skip "sibling pubid-grammar checkout not present" unless File.file?(File.join(grammar_dir, "scripts/telemetry-triage.rb"))

    work = Dir.mktmpdir
    begin
      result = described_class.run(
        [{ "input" => "CISPR 1:1961", "source" => "relaton-data-iec" }],
        grammar_dir: grammar_dir, work_dir: work, source: "spec",
        run_timestamp: "2026-11-30T05:00:00Z"
      )
      expect(result.report["format"]).to eq("pubid-grammar-telemetry-triage/v1")
      expect(result.candidates.first["input"]).to eq("CISPR 1:1961")
    ensure
      FileUtils.rm_rf(work)
    end
  end
end

RSpec.describe PubidTests::Flywheel::Coverage do
  it "marks flavors thin when the attested pool exceeds the corpus" do
    matrix = described_class.build(
      corpus_counts: { "iec" => { "cases" => 100, "canonical" => 90, "debt" => 5, "negatives" => 5 },
                       "iso" => { "cases" => 5, "canonical" => 5, "debt" => 0, "negatives" => 0 } },
      source_summaries: [
        { "source" => "relaton-data-iec", "status" => "ok", "scan_mode" => "full",
          "pool_by_flavor" => { "iec" => 500, "iso" => 3 }, "covered" => 40,
          "classified" => { "parses_clean" => 400 }, "proposed" => 10, "overflow" => 0,
          "extract_errors" => 0 },
      ],
      queue: { "rows" => 10, "by_flavor" => { "iec" => 10 }, "by_classification" => { "grammar_gap" => 10 } },
      generated_at: "2026-11-30T00:00:00Z"
    )
    expect(matrix["format"]).to eq("pubid-testsuite/coverage-matrix/1")
    expect(matrix["corpus"]).to eq("flavors" => 2, "cases" => 105)
    iec = matrix["flavors"].find { |f| f["flavor"] == "iec" }
    expect(iec["harvest_pool"]).to eq(500)
    expect(iec["queue"]).to eq(10)
    expect(iec["thin"]).to be(true)
    iso = matrix["flavors"].find { |f| f["flavor"] == "iso" }
    expect(iso["thin"]).to be(false)
    expect(matrix["thin_flavors"]).to eq(["iec"])
  end

  it "keeps the artifact when only the timestamp moved (no commit churn)" do
    repo = Dir.mktmpdir
    begin
      build = lambda do |t|
        described_class.build(corpus_counts: { "iec" => { "cases" => 1, "canonical" => 1,
                                                          "debt" => 0, "negatives" => 0 } },
                              source_summaries: [], queue: { "rows" => 0 },
                              generated_at: t)
      end
      path = described_class.write(repo_root: repo, matrix: build.call("2026-11-30T00:00:00Z"))
      before = File.binread(path)
      path2 = described_class.write(repo_root: repo, matrix: build.call("2026-11-30T05:00:00Z"))
      expect(path2).to eq(path)
      expect(File.binread(path)).to eq(before) # the old timestamp stands

      changed = described_class.build(corpus_counts: { "iec" => { "cases" => 2, "canonical" => 2,
                                                                  "debt" => 0, "negatives" => 0 } },
                                      source_summaries: [], queue: { "rows" => 0 },
                                      generated_at: "2026-11-30T06:00:00Z")
      described_class.write(repo_root: repo, matrix: changed)
      expect(JSON.parse(File.read(path))["corpus"]["cases"]).to eq(2)
    ensure
      FileUtils.rm_rf(repo)
    end
  end
end

RSpec.describe PubidTests::Flywheel::Sources do
  it "registers the datasets issue #131 names" do
    %w[relaton-data-iec relaton-data-iso relaton-data-ieee relaton-data-itu
       relaton-data-bsi relaton-data-iala relaton-data-wmo crossref].each do |name|
      expect { described_class.fetch(name) }.not_to raise_error
    end
  end

  it "raises on an unknown source (typo protection)" do
    expect { described_class.fetch("relaton-data-iecx") }.to raise_error(KeyError, /unknown flywheel source/)
  end
end
