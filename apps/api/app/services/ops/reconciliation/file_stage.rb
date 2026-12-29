module Reconciliation
  # Which stage an unfinished file is in, and since when the worker has been on it.
  # A nil started_at means it is still waiting its turn: no deadline applies.
  class FileStage
    ACTIVE_STATUSES = %w[pending processing].freeze

    Current = Struct.new(:name, :started_at, :scan, :fetch, keyword_init: true)

    def self.of(job)
      return nil unless ACTIVE_STATUSES.include?(job.status)

      scan = MalwareScan.where(job_id: job.id).order(:created_at, :id).last
      fetch = job.upload_acquisition || job.connector_ingestion
      name = if job.processing?
        "inspect"
      elsif fetch && !fetch.stored?
        "fetch"
      elsif scan&.clean?
        "inspect"
      else
        "scan"
      end

      Current.new(name: name, started_at: started_at(job, name, scan, fetch), scan: scan, fetch: fetch)
    end

    # The notice from the worker wins; without it, what the worker wrote proves that it started.
    def self.started_at(job, name, scan, fetch)
      return job.stage_started_at if job.stage_started_stage == name && job.stage_started_at

      case name
      when "inspect" then job.updated_at if job.processing?
      when "scan" then scan.updated_at if scan && (scan.scanning? || scan.error?)
      when "fetch" then fetch.updated_at if fetch.fetching?
      end
    end
    private_class_method :started_at
  end
end
