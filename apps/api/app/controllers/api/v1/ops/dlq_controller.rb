module Api
  module V1
    class DlqController < ApplicationController
      include OperationalFilters

      ALLOWED_SORT_COLUMNS = %w[retry_count dead_letter_reason event_id occurred_at].freeze

      before_action :authenticate_request!

      def index
        return render_api_error(code: "access_denied", message: "Acesso negado para este recurso.", status: :forbidden) unless DlqReplayRequestPolicy.new(current_actor, DlqReplayRequest, organization: current_organization).index_dlq?
        return render_invalid_filter!("page", "unsupported_for_dlq") if normalized_page > 1

        per_page = normalized_per_page
        fetch_limit = [ per_page * 5, 200 ].max
        result = Messaging::DlqInspector.upload_received(limit: fetch_limit)

        records = filter_by_organization(result.messages)
        records = apply_filters(records)

        sorted = apply_array_sort!(records)
        return if sorted.nil?

        records, sort_by, sort_order = sorted
        total_count = records.size
        page_records = records.first(per_page)

        render_success(
          data: page_records.map { |record| sanitize_record(record) },
          meta: {
            pagination: {
              page: 1,
              per_page: per_page,
              total_count: total_count,
              total_pages: 1
            },
            queue: {
              name: Rails.application.config.x.broker_upload_received_dlq,
              queue_depth: total_count
            },
            filters: {
              dead_letter_reason: params[:dead_letter_reason].presence,
              event_name: params[:event_name].presence,
              trace_id: params[:trace_id].presence,
              job_id: params[:job_id].presence,
              sort_by: sort_by,
              sort_order: sort_order
            }
          }
        )
      rescue Messaging::DlqInspector::InspectionError => error
        render_api_error(
          code: "dependency_unavailable",
          message: "Nao foi possivel consultar a DLQ no momento.",
          status: :service_unavailable,
          details: [ { field: "dlq", reason: error.message } ]
        )
      end

      private

      def filter_by_organization(messages)
        job_ids = messages.filter_map do |message|
          payload = message[:payload]
          next unless payload.is_a?(Hash)

          payload["job_id"].to_s.presence
        end.uniq
        return [] if job_ids.empty?

        org_jobs = Job.for_organization(current_organization.id).where(id: job_ids).pluck(:id, :upload_id).to_h

        messages.select do |message|
          payload = message[:payload]
          next false unless payload.is_a?(Hash)

          job_id = payload["job_id"].to_s
          next false unless org_jobs.key?(job_id)

          upload_id = payload["upload_id"].to_s.presence
          upload_id.nil? || upload_id == org_jobs[job_id]
        end
      end

      def apply_filters(messages)
        messages = filter_by(messages, params[:dead_letter_reason]) { |message, value| message[:dead_letter_reason].to_s == value }
        messages = filter_by(messages, params[:event_name]) { |message, value| message.dig(:payload, "event_name").to_s == value }
        messages = filter_by(messages, params[:trace_id]) { |message, value| message.dig(:payload, "trace_id").to_s == value }
        filter_by(messages, params[:job_id]) { |message, value| message.dig(:payload, "job_id").to_s == value }
      end

      def filter_by(messages, raw_value)
        value = raw_value.to_s.strip
        return messages if value.blank?

        messages.select { |message| yield(message, value) }
      end

      def apply_array_sort!(records)
        sort_by = params[:sort_by].to_s.strip
        sort_by = "retry_count" if sort_by.blank?
        return render_invalid_filter!("sort_by", "invalid") unless ALLOWED_SORT_COLUMNS.include?(sort_by)

        sort_order = params[:sort_order].to_s.strip.downcase
        sort_order = "desc" if sort_order.blank?
        return render_invalid_filter!("sort_order", "invalid") unless %w[asc desc].include?(sort_order)

        sorted = records.sort_by { |record| normalize_sort_value(sort_value(record, sort_by)) }
        sorted.reverse! if sort_order == "desc"
        [ sorted, sort_by, sort_order ]
      end

      def sort_value(record, sort_by)
        case sort_by
        when "retry_count"
          record[:retry_count]
        when "dead_letter_reason"
          record[:dead_letter_reason]
        when "event_id"
          record.dig(:payload, "event_id")
        when "occurred_at"
          record.dig(:payload, "occurred_at")
        else
          record[:retry_count]
        end
      end

      def normalize_sort_value(value)
        return "" if value.nil?

        value.is_a?(String) ? value.downcase : value
      end

      def sanitize_record(record)
        record.merge(
          payload: OperationalPayloadSanitizer.sanitize(record[:payload]),
          headers: OperationalPayloadSanitizer.sanitize(record[:headers])
        )
      end
    end
  end
end
