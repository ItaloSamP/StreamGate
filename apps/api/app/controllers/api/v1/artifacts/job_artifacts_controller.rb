module Api
  module V1
    class JobArtifactsController < ApplicationController
      before_action :authenticate_request!

      def index
        job = Job.for_organization(current_organization.id).find(params[:job_id])
        return render_api_error(code: "access_denied", message: "Acesso negado para este recurso.", status: :forbidden) unless JobPolicy.new(current_actor, job, organization: current_organization).read_job_artifacts?

        render_success(data: job.job_artifacts.order(created_at: :desc).map { |artifact| JobArtifactSerializer.new(artifact).serializable_hash })
      end

      def download_url
        job = Job.for_organization(current_organization.id).find(params[:job_id])
        artifact = job.job_artifacts.find(params[:artifact_id] || params[:id])
        unless JobPolicy.new(current_actor, job, organization: current_organization).download_job_artifact?(artifact)
          return render_api_error(code: "access_denied", message: "Acesso negado para este recurso.", status: :forbidden)
        end

        result = Artifacts::DownloadUrlService.call(
          artifact: artifact,
          actor: current_actor,
          organization: current_organization
        )
        unless result.success?
          status = result.reason == :access_denied ? :forbidden : :unprocessable_entity
          message = result.reason == :access_denied ? "Acesso negado para este recurso." : "Nao foi possivel gerar URL de download."
          return render_api_error(code: result.reason.to_s, message: message, status: status)
        end

        render_success(
          data: {
            artifact_id: artifact.id,
            download_url: result.download_url,
            expires_at: result.expires_at.iso8601
          }
        )
      end
    end
  end
end
