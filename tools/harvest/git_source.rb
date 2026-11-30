# frozen_string_literal: true

require "open3"

module PubidTests
  module Flywheel
    # A git-hosted dataset source. Owns the throwaway clone under the
    # run's work dir (NEVER inside the repo): first run is a shallow
    # clone, later runs a shallow fetch + the previous head is compared
    # so the harvest can be delta (only the files the new commit
    # touched). When the old commit is no longer local (shallow fetch
    # window), the run falls back to a full scan - dedupe keeps that
    # honest, nothing re-proposes.
    class GitSource
      Result = Data.define(:head_sha, :files, :mode, :changed_files) do
        # mode: "unchanged" | "full" | "delta"
        def delta?
          mode == "delta"
        end

        def unchanged?
          mode == "unchanged"
        end
      end

      def initialize(repo:, ref:, work_dir:, logger: $stdout)
        @repo = repo
        @ref = ref
        @dir = File.join(work_dir, repo.tr("/", "-"))
        @logger = logger
      end

      attr_reader :repo, :ref, :dir

      # Bring the clone to @ref's head and decide the scan mode against
      # +last_commit+ (the state's previous head).
      def sync(last_commit:)
        if File.directory?(File.join(@dir, ".git"))
          fetch_shallow
        else
          clone_shallow
        end
        head = rev_parse
        return Result.new(head_sha: head, files: [], mode: "unchanged", changed_files: []) if head == last_commit

        files = if last_commit && commit_present?(last_commit)
                  changed_since(last_commit)
                else
                  data_files
                end
        mode = last_commit && commit_present?(last_commit) ? "delta" : "full"
        Result.new(head_sha: head, files: files, mode: mode, changed_files: files)
      end

      private

      def clone_shallow
        require "fileutils"
        FileUtils.mkdir_p(File.dirname(@dir))
        run("git", "clone", "--quiet", "--depth", "1", "--branch", @ref,
            "https://github.com/#{@repo}.git", @dir)
      end

      def fetch_shallow
        run("git", "-C", @dir, "fetch", "--quiet", "--depth", "2", "origin", @ref)
        run("git", "-C", @dir, "reset", "--quiet", "--hard", "FETCH_HEAD")
      end

      def rev_parse
        out, = capture("git", "-C", @dir, "rev-parse", "HEAD")
        out.strip
      end

      def commit_present?(sha)
        _, status = Open3.capture2e("git", "-C", @dir, "cat-file", "-e", "#{sha}^{commit}")
        status.success?
      end

      def changed_since(sha)
        out, = capture("git", "-C", @dir, "diff", "--name-only", sha, "HEAD", "--", "data")
        out.split("\n").map(&:strip).reject(&:empty?).sort
      end

      def data_files
        Dir[File.join(@dir, "data", "**", "*.yaml")].sort
      end

      def run(*cmd)
        out, err, status = Open3.capture3(*cmd)
        return out if status.success?

        raise "git command failed (#{status.exitstatus}): #{cmd.join(' ')}\n#{err}"
      end

      def capture(*cmd)
        out, status = Open3.capture2(*cmd)
        raise "git command failed: #{cmd.join(' ')}" unless status.success?

        out
      end
    end
  end
end
