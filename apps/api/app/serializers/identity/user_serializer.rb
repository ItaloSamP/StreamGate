class UserSerializer < ApplicationSerializer
  def serializable_hash
    {
      id: record.id,
      email: record.email,
      full_name: record.full_name,
      organization_id: record.organization_id,
      # The membership decides the role; users.role is a v1 leftover. Without an active membership, the lowest one.
      role: record.role_in(record.organization_id) || "operator",
      status: record.status,
      created_at: record.created_at&.iso8601,
      updated_at: record.updated_at&.iso8601
    }
  end
end
