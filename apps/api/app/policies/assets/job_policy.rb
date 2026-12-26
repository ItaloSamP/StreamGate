class JobPolicy < ApplicationPolicy
  def index?
    active_membership_for?(active_organization_id)
  end

  def show?
    same_organization?
  end

  def retry?
    retry_job?
  end

  def retry_job?
    same_organization?
  end

  def read_job_artifacts?
    same_organization?
  end

  def download_job_artifact?(artifact = nil)
    return false unless read_job_artifacts?
    return true unless artifact&.real_data?

    actor.has_real_data_access?(record.organization_id)
  end

  private

  def same_organization?
    active_membership_for?(record.organization_id)
  end
end
