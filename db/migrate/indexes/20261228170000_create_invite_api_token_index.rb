# Index for revoking an API token, which ends the open invitations created with
# it (Samedis-care/samedis-care-issues#3940, ApiToken#revoke!).
#
# Only the new index is created, by name: create_indexes would also build every
# other declared index that a deployment happens to lack.
class CreateInviteApiTokenIndex < Mongoid::Migration
  NAME = 'invite_api_tokens'.freeze

  def self.up
    spec = Invite.index_specifications.find { it.options[:name].eql?(NAME) }
    raise ArgumentError, "Invite declares no index #{NAME}" unless spec

    Invite.collection.indexes.create_one(spec.key, spec.options)
  end

  def self.down; end
end
