module Api
  module V1
    class DlqReplayRequestsController < ApplicationController
      include IdempotentOperation

      before_action :authenticate_request!

      rescue_from Messaging::DlqInspector::InspectionError do
        render_api_error(code: "dependency_unavailable", message: "Nao foi possivel consultar a DLQ no momento.", status: :service_unavailable)
      end

      def create
        return render_api_error(code: "access_denied", message: "Acesso negado para esta operacao.", status: :forbidden) unless DlqReplayRequestPolicy.new(current_actor, DlqReplayRequest, organization: current_organization).request_dlq_replay?

        reason = OperationalReason.parse(operation_params[:reason])
        return render_reason_error(reason.reason) unless reason.success?

        with_idempotency!(scope: "dlq_replay.request:#{params[:message_id]}", payload: operation_params.to_h) do
          result = DlqReplayRequests::CreateService.call(
            actor: current_actor,
            organization: current_organization,
            message_id: params[:message_id],
            reason: reason.value
          )
          result.success? ? [ 201, { data: DlqReplayRequestSerializer.new(result.request).serializable_hash } ] : service_error(result.reason)
        end
      end

      def approve
        replay_request = DlqReplayRequest.for_organization(current_organization.id).find(params[:id])
        return render_api_error(code: "access_denied", message: "Acesso negado para esta operacao.", status: :forbidden) unless DlqReplayRequestPolicy.new(current_actor, replay_request, organization: current_organization).approve_dlq_replay?

        reason = OperationalReason.parse(operation_params[:reason])
        return render_reason_error(reason.reason) unless reason.success?

        with_idempotency!(scope: "dlq_replay.approve:#{replay_request.id}", payload: operation_params.to_h) do
          result = DlqReplayRequests::ApproveService.call(request: replay_request, actor: current_actor, reason: reason.value)
          result.success? ? [ 200, { data: DlqReplayRequestSerializer.new(result.request).serializable_hash } ] : service_error(result.reason)
        end
      end

      def execute
        replay_request = DlqReplayRequest.for_organization(current_organization.id).find(params[:id])
        return render_api_error(code: "access_denied", message: "Acesso negado para esta operacao.", status: :forbidden) unless DlqReplayRequestPolicy.new(current_actor, replay_request, organization: current_organization).execute_dlq_replay?

        reason = OperationalReason.parse(operation_params[:reason])
        return render_reason_error(reason.reason) unless reason.success?

        with_idempotency!(scope: "dlq_replay.execute:#{replay_request.id}", payload: operation_params.to_h) do
          result = DlqReplayRequests::ExecuteService.call(request: replay_request, actor: current_actor, reason: reason.value)
          result.success? ? [ 202, { data: DlqReplayRequestSerializer.new(result.request).serializable_hash } ] : service_error(result.reason)
        end
      end

      private

      def operation_params
        params.fetch(:operation, ActionController::Parameters.new).permit(:reason, payload: {})
      end

      def render_reason_error(reason)
        render_api_error(code: "validation_failed", message: "Motivo operacional invalido.", status: :unprocessable_entity, details: [ { field: "reason", reason: reason.to_s } ])
      end

      def service_error(reason)
        if reason == :not_found
          return [ 404, { error: { code: "not_found", message: "O recurso solicitado nao foi encontrado.", request_id: Current.request_id, trace_id: Current.trace_id, correlation_id: Current.correlation_id } } ]
        end

        if %i[access_denied participant_authorization_revoked].include?(reason)
          code = reason == :access_denied ? "access_denied" : reason.to_s
          return [ 403, { error: { code: code, message: "Acesso negado para esta operacao.", request_id: Current.request_id, trace_id: Current.trace_id, correlation_id: Current.correlation_id } } ]
        end

        [ 422, { error: { code: reason.to_s, message: "Operacao de replay invalida.", request_id: Current.request_id, trace_id: Current.trace_id, correlation_id: Current.correlation_id } } ]
      end
    end
  end
end
