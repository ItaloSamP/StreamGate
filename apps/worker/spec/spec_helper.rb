# frozen_string_literal: true

require "sg_worker"

RSpec.configure do |config|
  # Specs tagged :postgres need a Postgres with the Rails schema. With the variable set, a missing database or an empty run is a failure.
  if ENV["WORKER_DB_SPECS"] == "required"
    config.fail_if_no_examples = true
  else
    config.filter_run_excluding :postgres
  end

  # Enable flags like --only-failures and --next-failure
  config.example_status_persistence_file_path = ".rspec_status"

  # Disable RSpec exposing methods globally on `Module` and `main`
  config.disable_monkey_patching!

  config.expect_with :rspec do |c|
    c.syntax = :expect
  end
end
