class DlqReplayRequestPolicy < ApplicationPolicy
  def index_dlq?
    admin_in?(active_organization_id)
  end

  def request_dlq_replay?
    admin_in?(active_organization_id)
  end

  def approve_dlq_replay?
    admin_in?(record.organization_id) && record.requested_by_id != actor&.id
  end

  def execute_dlq_replay?
    admin_in?(record.organization_id)
  end
end
