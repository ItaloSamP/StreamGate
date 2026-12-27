class OrganizationMembershipPolicy < ApplicationPolicy
  OWNER_MANAGED_ROLES = %w[owner admin].freeze

  # Receives every role the change grants or removes.
  def manage_roles?(*roles)
    return role_in?(active_organization_id, :owner) if roles.map(&:to_s).intersect?(OWNER_MANAGED_ROLES)

    admin_in?(active_organization_id)
  end
end
