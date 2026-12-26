class UploadPolicy < ApplicationPolicy
  def index?
    active_membership_for?(active_organization_id)
  end

  def show?
    same_organization?
  end

  def create?
    active_membership_for?(active_organization_id)
  end

  private

  def same_organization?
    active_membership_for?(record.user&.organization_id)
  end
end
