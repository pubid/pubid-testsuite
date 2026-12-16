# frozen_string_literal: true

require "tmpdir"
require_relative "../tools/oracle_lockfile"

RSpec.describe OracleLockfile do
  let(:lock_lines) do
    <<~LOCK.lines
      PATH
        remote: .
        specs:
          pubid (2.0.74)
            lutaml (~> 0.12.0)
            parsanol (~> 1.7)

      GEM
        remote: https://rubygems.org/
        specs:
          lutaml (0.12.11)
            parsanol (~> 1.7)
          parsanol (1.8.9.0-aarch64-linux)
          parsanol (1.8.9.0-x86_64-linux)
    LOCK
  end

  describe ".resolved_version" do
    it "drops the platform suffix of a native gem" do
      expect(described_class.resolved_version(lock_lines, "parsanol")).to eq("1.8.9.0")
    end

    it "reads the resolved spec entry, never a dependency constraint" do
      expect(described_class.resolved_version(lock_lines, "lutaml")).to eq("0.12.11")
    end

    it "keeps a prerelease version whole" do
      lines = ["    pubid (2.2.0.pre.alpha.2)\n"]
      expect(described_class.resolved_version(lines, "pubid")).to eq("2.2.0.pre.alpha.2")
    end

    it "returns nil for a gem the lock does not resolve" do
      expect(described_class.resolved_version(lock_lines, "lutaml-model")).to be_nil
    end
  end

  describe ".versions" do
    def versions_of(lines)
      Dir.mktmpdir do |dir|
        path = File.join(dir, "Gemfile.lock")
        File.write(path, lines.join)
        described_class.versions(path)
      end
    end

    it "records the engine and the serializer the oracle bundle resolved" do
      expect(versions_of(lock_lines)).to eq("parsanol_version" => "1.8.9.0", "lutaml_version" => "0.12.11")
    end

    it "records lutaml-model only when the lock still resolves it" do
      lines = lock_lines + ["    lutaml-model (0.8.211)\n"]
      expect(versions_of(lines)).to include("lutaml_model_version" => "0.8.211")
    end

    it "is empty without a lockfile" do
      expect(described_class.versions("/nonexistent/Gemfile.lock")).to eq({})
    end
  end
end
