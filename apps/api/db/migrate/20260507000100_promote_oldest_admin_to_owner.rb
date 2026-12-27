class PromoteOldestAdminToOwner < ActiveRecord::Migration[8.1]
  ACTION = "organization.owner_promoted".freeze

  # Each promotion leaves an audit event, which is also what `down` reads to undo only these rows.
  def up
    execute <<~SQL
      WITH candidates AS (
        SELECT DISTINCT ON (memberships.organization_id) memberships.id
        FROM organization_memberships memberships
        JOIN users ON users.id = memberships.user_id
        WHERE memberships.role = 'admin'
          AND memberships.status = 'active'
          AND users.status = 'active'
          AND NOT EXISTS (
            SELECT 1
            FROM organization_memberships owners
            WHERE owners.organization_id = memberships.organization_id
              AND owners.role = 'owner'
          )
        ORDER BY memberships.organization_id, COALESCE(memberships.joined_at, memberships.created_at), memberships.id
      ), promoted AS (
        UPDATE organization_memberships
        SET role = 'owner', updated_at = NOW()
        FROM candidates
        WHERE organization_memberships.id = candidates.id
        RETURNING organization_memberships.id, organization_memberships.organization_id
      )
      INSERT INTO audit_events
        (id, action, auditable_type, auditable_id, request_id, trace_id, occurred_at, metadata, created_at, updated_at)
      SELECT
        concat('audit_', replace(gen_random_uuid()::text, '-', '')),
        '#{ACTION}',
        'OrganizationMembership',
        promoted.id,
        'migration_20260507000100',
        'migration_20260507000100',
        NOW(),
        jsonb_build_object('organization_id', promoted.organization_id),
        NOW(),
        NOW()
      FROM promoted
    SQL
  end

  def down
    execute <<~SQL
      UPDATE organization_memberships
      SET role = 'admin', updated_at = NOW()
      WHERE role = 'owner'
        AND id IN (
          SELECT auditable_id
          FROM audit_events
          WHERE action = '#{ACTION}' AND auditable_type = 'OrganizationMembership'
        )
    SQL

    execute <<~SQL
      DELETE FROM audit_events
      WHERE action = '#{ACTION}' AND auditable_type = 'OrganizationMembership'
    SQL
  end
end
