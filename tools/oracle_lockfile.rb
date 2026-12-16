# frozen_string_literal: true

module OracleLockfile
  ORACLE_ENVIRONMENT_GEMS = %w[parsanol lutaml lutaml-model].freeze

  module_function

  def resolved_version(lines, name)
    spec_entry = lines.find { |line| line.match?(/\A {4}#{Regexp.escape(name)} \([^)]+\)/) }
    spec_entry&.match(/\(([^)]+)\)/)&.[](1)&.split('-', 2)&.first
  end

  def versions(lock_path)
    return {} unless File.exist?(lock_path)

    lines = File.readlines(lock_path)
    ORACLE_ENVIRONMENT_GEMS.to_h { |name| ["#{name.tr('-', '_')}_version", resolved_version(lines, name)] }.compact
  end
end
