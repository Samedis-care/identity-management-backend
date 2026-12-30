class AccountActivity < ApplicationDocument
  include Mongoid::Document
  include Mongoid::Timestamps
  include Mongoid::Search

  # Events of a tenant's API token (Samedis-care/samedis-care-issues#3940).
  # A person's login rows carry no event.
  EVENT_API_TOKEN_CREATED = 'api_token_created'.freeze
  EVENT_API_TOKEN_USED = 'api_token_used'.freeze
  EVENT_API_TOKEN_REVOKED = 'api_token_revoked'.freeze
  EVENT_API_TOKEN_REMOVED_USER = 'api_token_removed_user'.freeze
  API_TOKEN_EVENTS = [
    EVENT_API_TOKEN_CREATED, EVENT_API_TOKEN_USED, EVENT_API_TOKEN_REVOKED, EVENT_API_TOKEN_REMOVED_USER
  ].freeze

  field :user_id, type: BSON::ObjectId
  field :token_id, type: String
  field :ip, type: String
  field :app, type: String
  field :navigator, type: String
  field :location, type: String
  field :device, type: String

  # API token rows: no user_id, so they stay out of every person's own
  # activity list (Api::V1::User::AccountActivityController lists by user_id).
  field :event, type: String
  field :api_token_id, type: BSON::ObjectId
  field :tenant_id, type: BSON::ObjectId
  # The person who created or revoked the API token.
  field :by_user_id, type: BSON::ObjectId
  # The person whose access to the tenant the API token removed.
  field :target_user_id, type: BSON::ObjectId

  QUICKFILTER_COLUMNS = [:app, :navigator]
  search_in *QUICKFILTER_COLUMNS

  has_one :user, inverse_of: :account_activities, class_name: User
  has_one :token, class_name: Doorkeeper::AccessToken

  index user_id: 1
  index token_id: 1
  # partial, not sparse: a compound sparse index would still hold every login row, as all have a created_at
  index({ api_token_id: 1, created_at: -1 },
        { partial_filter_expression: { api_token_id: { '$exists': true } }, name: 'account_activity_api_token' })

  def self.log_api_token!(api_token, event, by: nil, access_token: nil, target_user: nil, ip: nil, navigator: nil)
    raise ArgumentError, "unknown API token event #{event}" unless API_TOKEN_EVENTS.include?(event)

    create!(
      event:,
      api_token_id: api_token.id,
      tenant_id: api_token.tenant_id,
      app: api_token.app,
      by_user_id: by&.id,
      target_user_id: target_user&.id,
      token_id: access_token&.id&.to_s,
      ip:,
      navigator:
    )
  end

end
