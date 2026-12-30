# Who is behind a bearer token, for the answer to GET /api/v1/:app/user
# (Samedis-care/samedis-care-issues#3940, shared with the MCP server in #4185).
#
# Consumers (SCB) decide by `kind` where a token may be used: a person's token
# everywhere, an API token only on the sync host, an MCP token (later) only on
# the MCP endpoint. A new token kind adds a value here, not a new field.
#
#   kind:      'user' or 'api_token'
#   tenant_id: the only tenant the token acts in; nil for a person's token,
#              whose tenants are its memberships
#   origin:    { type:, id: } of what issued the token; nil for a person's login
module TokenContext
  KIND_USER = 'user'.freeze
  KIND_API_TOKEN = 'api_token'.freeze
  KINDS = [KIND_USER, KIND_API_TOKEN].freeze

  module_function

  # Kind of a Doorkeeper::AccessToken. Tokens issued before this field existed
  # are a person's login.
  def kind_of(access_token)
    access_token.try(:im_token_kind).presence || KIND_USER
  end

  def user_token?(access_token)
    kind_of(access_token) == KIND_USER
  end

  def for_user
    { kind: KIND_USER, tenant_id: nil, origin: nil }
  end

  def for_api_token(api_token)
    {
      kind: KIND_API_TOKEN,
      tenant_id: api_token.tenant_id.to_s,
      origin: { type: KIND_API_TOKEN, id: api_token.id.to_s }
    }
  end
end
