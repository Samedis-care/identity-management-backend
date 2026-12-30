# GET /api/v1/:app/user for an API token's access token
# (Samedis-care/samedis-care-issues#3940). Same document type and attribute
# names as AppUserSerializer, so a consumer reads both the same way and tells
# them apart by token_context.kind. There is no person behind it: no email, no
# actor, no OTP, and exactly one tenant with the token's own candos.
class ApiTokenPrincipalSerializer
  include JSONAPI::Serializer

  set_type :user

  attribute(:id) { |token| token.id.to_s }
  attribute(:actor_id) { nil }
  attribute(:active, &:active?)
  attribute(:email) { nil }
  attribute(:first_name, &:name)
  attribute(:last_name) { '' }
  attribute(:locale) { nil }
  attribute(:candos, &:candos)

  attribute :tenants do |token|
    [Actor.tenant_entry(token.tenant, token.candos)]
  end

  attribute(:recent_invite_tokens) { [] }
  attribute(:otp_enabled) { false }
  attribute(:otp_provided) { nil }
  attribute(:expires_at) { |token| token.expires_at&.iso8601 }

  attribute :token_context do |token|
    TokenContext.for_api_token(token)
  end
end
