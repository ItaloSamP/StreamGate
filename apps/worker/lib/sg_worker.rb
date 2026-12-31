# frozen_string_literal: true

# Upper bound, in seconds, for one regular expression match.
Regexp.timeout = 30

require_relative "sg_worker/runtime/config"
require_relative "sg_worker/runtime/logger"
require_relative "sg_worker/runtime/id"
require_relative "sg_worker/runtime/errors"
require_relative "sg_worker/runtime/db_client"
require_relative "sg_worker/storage/storage_client"
require_relative "sg_worker/inspect/artifact_writer"
require_relative "sg_worker/runtime/operational_notifier"
require_relative "sg_worker/runtime/realtime_event_writer"
require_relative "sg_worker/projector/job_snapshot"
require_relative "sg_worker/projector/clickhouse_client"
require_relative "sg_worker/projector/clickhouse_warehouse_loader"
require_relative "sg_worker/projector/clickhouse_backfill"
require_relative "sg_worker/runtime/public_link_fetcher"
require_relative "sg_worker/connectors/connector_lease_client"
require_relative "sg_worker/scan/malware_scanner"
require_relative "sg_worker/scan/scan_verdict"
require_relative "sg_worker/connectors/google_drive_access_provider"
require_relative "sg_worker/connectors/google_drive_client"
require_relative "sg_worker/connectors/connector_fetcher"
require_relative "sg_worker/inspect/csv_zip_parser"
require_relative "sg_worker/scan/upload_scan_requested_processor"
require_relative "sg_worker/runtime/upload_received_processor"
require_relative "sg_worker/runtime/public_link_requested_processor"
require_relative "sg_worker/connectors/connector_requested_processor"
require_relative "sg_worker/runtime/consumer"

module SgWorker
  class Error < StandardError; end

  def self.run!
    Runtime::Consumer.new(logger: SgWorker.logger).run
  end
end
