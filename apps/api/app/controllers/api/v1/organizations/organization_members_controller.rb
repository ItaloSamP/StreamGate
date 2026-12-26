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

        change_membership({ status: "suspended" })
      end

      private

      # The organization lock serializes role changes, so two owners cannot remove each other at once.
      def change_membership(attributes)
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
          yield membership if block_given?
        end
        return render_denial(denial) if denial

        render_success(data: OrganizationMembershipSerializer.new(membership).serializable_hash)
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

        current_organization.organization_memberships.owner.active
          .where.not(id: membership.id)
          .joins(:user).merge(User.active.where(organization_id: current_organization.id))
          .none?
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
