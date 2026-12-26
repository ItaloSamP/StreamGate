module Artifacts
  class DownloadUrlService < ApplicationService
    Result = Struct.new(:artifact, :download_url, :expires_at, :reason, keyword_init: true) do
      def success?
        reason.nil?
      end
    end

    def initialize(artifact:, actor:, organization: Current.organization)
      @artifact = artifact
      @actor = actor
      @organization = organization
    end

    def call
      org_id = resolved_organization_id
      return Result.new(reason: :access_denied) unless authorized?(org_id)
      return Result.new(reason: :malware_detected) if artifact.job.malware_detected?
      return Result.new(reason: :invalid_state) unless artifact.available?

      expires_in = Rails.application.config.x.artifact_download_url_ttl_seconds
      result = Uploads::StorageClient.new.presigned_get_for_object(storage_key: artifact.storage_key, expires_in: expires_in)
      return Result.new(reason: result.reason || :dependency_unavailable) unless result.success?

      AuditEvent.create!(
        actor: actor,
        auditable: artifact,
        action: "artifact.download_url_created",
        metadata: { job_id: artifact.job_id, artifact_type: artifact.artifact_type },
        occurred_at: Time.current,
        request_id: Current.request_id || artifact.request_id || artifact.trace_id,
        trace_id: Current.trace_id || artifact.trace_id
      )

      Result.new(artifact: artifact, download_url: result.upload_url, expires_at: result.expires_at)
    end

    private

    attr_reader :artifact, :actor, :organization

    def resolved_organization_id
      if organization.is_a?(Organization)
        organization.id
      elsif organization.present?
        organization.to_s
      else
        actor&.organization_id
      end
    end

    def authorized?(org_id)
      artifact_org_id = artifact.job.organization_id
      return false if actor.blank? || org_id.blank? || artifact_org_id.blank?
      return false unless org_id == artifact_org_id
      return false unless actor.active_membership_for?(org_id)
      return actor.has_real_data_access?(org_id) if artifact.real_data?

      true
    end
  end
end
