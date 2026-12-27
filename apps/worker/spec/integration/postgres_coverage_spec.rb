# frozen_string_literal: true

require "spec_helper"

# Runs without a database, so it fails in every run of the suite.
RSpec.describe "Postgres coverage of the worker" do
  let(:lib) { File.expand_path("../../lib/sg_worker", __dir__) }
  let(:specs) { File.expand_path("postgres", __dir__) }
  let(:postgres_call) { /\.(?:(?:a?sync_)?(?:exec|query|prepare)(?:_params|_prepared)?|send_query\w*|send_prepare|copy_data)\b/ }
  let(:files_with_sql) { Dir.glob("**/*.rb", base: lib).select { |file| code_without_comments(File.join(lib, file)).match?(postgres_call) } }

  it "has a spec in spec/integration/postgres, at the same path, for every file that runs SQL in Postgres" do
    missing = files_with_sql.reject { |file| postgres_spec?(file) }

    expect(missing).to be_empty, "without a :postgres spec in spec/integration/postgres: #{missing.join(", ")}"
  end

  def code_without_comments(path)
    File.read(path).lines.reject { |line| line.match?(/^\s*#/) }.join
  end

  def postgres_spec?(file)
    spec = File.join(specs, file.sub(/\.rb\z/, "_spec.rb"))
    return false unless File.exist?(spec)

    body = code_without_comments(spec)
    body.match?(/^RSpec\.describe .*:postgres\b/) &&
      body.match?(/^\s*include PostgresDatabase\b/) &&
      body.match?(/^\s*it\b/)
  end
end
