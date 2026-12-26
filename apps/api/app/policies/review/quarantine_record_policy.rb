class QuarantineRecordPolicy < ApplicationPolicy
  def index?
    active_membership_for?(active_organization_id)
  end

  def resolve_quarantine?
    admin_in?(record.organization_id)
  end
end
