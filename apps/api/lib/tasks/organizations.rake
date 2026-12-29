namespace :streamgate do
  namespace :organizations do
    desc "Reissue a pending invite and print its token (not available in production)"
    task :reissue_invite, [ :invite_id ] => :environment do |_task, args|
      token = Organizations::ReissueInviteService.call(invite_id: args[:invite_id])
      puts "invite reissued token=#{token}"
    rescue Organizations::CommandRefused => error
      abort "refused: #{error.message}"
    end

    desc "Name the owner of an organization that has no active owner"
    task :assign_owner, [ :organization_id, :email ] => :environment do |_task, args|
      membership = Organizations::AssignOwnerService.call(organization_id: args[:organization_id], email: args[:email])
      puts "owner assigned organization_id=#{membership.organization_id} membership_id=#{membership.id}"
    rescue Organizations::CommandRefused => error
      abort "refused: #{error.message}"
    end
  end
end
