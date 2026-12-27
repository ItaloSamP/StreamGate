module Permissions
  class Matrix
    DEFAULTS = {
      "owner" => %w[
        dashboard.read
        dashboard.export
        realtime.read
        alerts.review
        alerts.dismiss
        connectors.manage
        permissions.manage
        retention.manage
      ],
      "admin" => %w[
        dashboard.read
        dashboard.export
        realtime.read
        alerts.review
        alerts.dismiss
        connectors.manage
        permissions.manage
        retention.manage
      ],
      "reviewer" => %w[
        dashboard.read
        dashboard.export
        realtime.read
        alerts.review
      ],
      "operator" => %w[
        dashboard.read
        dashboard.export
        realtime.read
        alerts.review
      ],
      "service_account" => %w[
        realtime.read
      ]
    }.freeze

    def self.allowed?(actor, capability, organization_id: nil)
      new(actor, capability, organization_id: organization_id).allowed?
    end

    def initialize(actor, capability, organization_id: nil)
      @actor = actor
      @capability = capability.to_s
      @organization_id = organization_id
    end

    def allowed?
      return false if actor.blank?
      return false if organization_id.present? && !actor.active_membership_for?(organization_id)
      return false if effective_role.blank?

      rule = explicit_rule
      return rule.enabled? unless rule.nil?

      default_allowed?
    end

    private

    attr_reader :actor, :capability, :organization_id

    def effective_role
      @effective_role ||= organization_id.present? ? actor.role_in(organization_id) : actor.role
    end

    def target_organization_id
      return organization_id.id if organization_id.is_a?(Organization)

      organization_id.presence || actor.organization_id
    end

    def explicit_rule
      return nil unless Rails.application.config.x.permission_matrix_enabled

      PermissionRule
        .where(role: effective_role, capability: capability)
        .where(organization_id: [ target_organization_id, nil ])
        .order(Arel.sql("organization_id IS NULL ASC"))
        .first
    end

    def default_allowed?
      DEFAULTS.fetch(effective_role, []).include?(capability)
    end
  end
end
