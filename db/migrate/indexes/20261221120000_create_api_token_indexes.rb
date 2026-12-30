# Indexes for tenant API tokens (Samedis-care/samedis-care-issues#3940): the key
# lookup at every exchange, the tenant list, the expiry reminders, revoking
# every access token of a key, and the token's account activity.
#
# On the two existing collections only the new index is created, by name.
# create_indexes would also build every other declared index that a deployment
# happens to lack, e.g. the TTL on oauth_access_tokens.revoked_at, which deletes.
class CreateApiTokenIndexes < Mongoid::Migration
  def self.up
    ApiToken.create_indexes
    create_declared_index(Doorkeeper::AccessToken, 'access_token_api_token')
    create_declared_index(AccountActivity, 'account_activity_api_token')
  end

  def self.down; end

  def self.create_declared_index(model, name)
    spec = model.index_specifications.find { it.options[:name].eql?(name) }
    raise ArgumentError, "#{model} declares no index #{name}" unless spec

    model.collection.indexes.create_one(spec.key, spec.options)
  end
  private_class_method :create_declared_index
end
