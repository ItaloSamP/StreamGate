module Api
  module V1
    class OrganizationMembersController < ApplicationController
      before_action :authenticate_request!

      def index
        render_success(data: memberships.map { |membership| OrganizationMembershipSerializer.new(membership).serializable_hash })
      end

      def update
        return unless require_admin!

        change_membership(member_params) do |membership|
          user = membership.user
          next unless user.organization_id == current_organization.id

          user.update!(role: membership.legacy_user_role)
          # The account status is shared, so it only follows the membership when there is no other one.
          user.update!(status: membership.status) if user.organization_memberships.where.not(id: membership.id).none?
        end
      end

      def destroy
        return unless require_admin!

        change_membership({ status: "suspended" }, removal: true)
      end

      private

      # The organization lock serializes role changes, so two owners cannot remove each other at once.
      def change_membership(attributes, removal: false)
        membership = nil
        denial = nil
        ApplicationRecord.transaction do
          current_organization.lock!
          membership = memberships.lock.find(params[:id])
          attributes.each do |attribute, value|
            membership.public_send("#{attribute}=", value)
          end
          membership.validate!
          denial = denial_for(membership)
          next if denial

          membership.save!
          record_change(membership, removal: removal)
          yield membership if block_given?
        end
        return render_denial(denial) if denial

        render_success(data: OrganizationMembershipSerializer.new(membership).serializable_hash)
      end

      def record_change(membership, removal:)
        return unless membership.saved_changes?

        AuditEvent.create!(
          actor: current_actor,
          auditable: membership,
          action: removal ? "member.removed" : change_action(membership),
          request_id: Current.request_id,
          trace_id: Current.trace_id,
          occurred_at: Time.current,
          metadata: {
            organization_id: membership.organization_id,
            previous_role: membership.role_before_last_save,
            role: membership.role,
            previous_status: membership.status_before_last_save,
            status: membership.status
          }
        )
      end

      # Losing access is the change that matters most when role and status change together.
      def change_action(membership)
        return "member.suspended" if membership.saved_change_to_status? && !membership.active?

        membership.saved_change_to_role? ? "member.role_changed" : "member.reactivated"
      end

      def denial_for(membership)
        policy = OrganizationMembershipPolicy.new(current_actor, membership, organization: current_organization)
        allowed = ApplicationRecord.uncached { policy.manage_roles?(membership.role_was, membership.role) }
        return :access_denied unless allowed

        :last_owner_required if removes_last_owner?(membership)
      end

      def removes_last_owner?(membership)
        return false unless membership.role_was == "owner" && membership.status_was == "active"
        return false if membership.owner? && membership.active?

        current_organization.acting_memberships.owner.where.not(id: membership.id).none?
      end

      def render_denial(reason)
        if reason == :last_owner_required
          return render_api_error(code: "last_owner_required", message: "A organizacao precisa de ao menos um proprietario ativo.", status: :unprocessable_entity)
        end

        render_api_error(code: "access_denied", message: "Acesso negado para esta operacao.", status: :forbidden)
      end

      def memberships
        current_organization.organization_memberships.includes(:user).order(:created_at)
      end

      def member_params
        raw = params.require(:membership)
        {
          role: raw[:role],
          status: raw[:status]
        }.compact.transform_values { |value| value.is_a?(String) ? value : "" }
      end
    end
  end
end
