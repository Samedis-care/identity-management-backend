# Indexes for tenant API tokens (Samedis-care/samedis-care-issues#3940): the key
# lookup at every exchange, the tenant list, the expiry reminders, revoking
# every access token of a key, and the token's account activity.
class CreateApiTokenIndexes < Mongoid::Migration
  def self.up
    ApiToken.create_indexes
    Doorkeeper::AccessToken.create_indexes
    AccountActivity.create_indexes
  end

  def self.down; end
end
