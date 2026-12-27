class ApplicationPolicy
  attr_reader :actor, :record, :organization

  def initialize(actor, record, organization: Current.organization)
    @actor = actor
    @record = record
    @organization = organization
  end

  def index?
    false
  end

  def show?
    false
  end

  def create?
    false
  end

  def update?
    false
  end

  def destroy?
    false
  end

  private

  def normalize_organization_id(org)
    if org.is_a?(Organization)
      org.id
    elsif org.present?
      org.to_s
    end
  end

  def active_organization_id
    return nil if actor.blank?

    normalize_organization_id(organization) || actor.organization_id
  end

  def active_membership_for(organization_id)
    target_org_id = normalize_organization_id(organization_id)
    current_org_id = active_organization_id.to_s
    return nil if actor.blank? || target_org_id.blank? || current_org_id.blank?
    return nil unless target_org_id == current_org_id

    actor.active_membership_for(target_org_id)
  end

  def active_membership_for?(organization_id)
    active_membership_for(organization_id).present?
  end

  def role_in?(organization_id, *roles)
    membership = active_membership_for(organization_id)
    membership.present? && roles.map(&:to_s).include?(membership.role)
  end

  def admin_in?(organization_id)
    role_in?(organization_id, :owner, :admin)
  end
end
