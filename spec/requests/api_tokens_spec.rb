require 'rails_helper'

# Tenant API tokens for sync integrations (Samedis-care/samedis-care-issues#3940):
# managed in access control, exchanged for a short-lived access token that
# resolves at GET /:app/user to the token's tenant and candos only.
RSpec.describe 'Tenant API tokens' do
  include_context 'with an API token tenant'

  let(:tokens_path) { "/api/v1/access_control/tenant/#{tenant.id}/api_tokens" }

  def json = response.parsed_body

  def create_request(user, **attributes)
    data = { name: 'Staff sync', expires_at: 90.days.from_now.iso8601, role_ids: [sync_role.id.to_s] }.merge(attributes)
    post tokens_path, params: { data: }, headers: bearer(person_token(user)), as: :json
  end

  def error_message = json.dig('meta', 'msg', 'message')

  def model_error(attribute, key, **)
    I18n.t("mongoid.errors.models.api_token.attributes.#{attribute}.#{key}", locale: :de, **)
  end

  def exchange(key, app_name: im_app.name)
    post "/api/v1/#{app_name}/oauth/token", params: { grant_type: 'api_key', api_key: key }
  end

  def access_token_for(api_token_key)
    exchange(api_token_key)
    json['access_token']
  end

  describe 'managing tokens in access control' do
    it 'lets an access control writer create a token and shows the key once' do
      create_request(writer)

      attributes = json.dig('data', 'attributes')
      api_token = ApiToken.find(attributes['id'])
      expect([response.status, attributes['key']&.start_with?(ApiToken::KEY_PREFIX)]).to eq([200, true])
      expect(api_token.key_digest).to eq(ApiToken.digest(attributes['key']))
      expect(attributes['prefix']).to eq(attributes['key'][0, ApiToken::PREFIX_LENGTH])

      get "#{tokens_path}/#{api_token.id}", headers: bearer(person_token(writer))
      expect(json.dig('data', 'attributes')).not_to have_key('key')
    end

    it 'stores the roles on the token`s own group, not on the token' do
      create_request(writer)
      api_token = ApiToken.find(json.dig('data', 'attributes', 'id'))

      expect(api_token.attributes).not_to have_key('role_ids')
      expect([api_token.group.class, api_token.group.role_ids, api_token.group.parent_id])
        .to eq([Actors::ApiTokenGroup, [sync_role.id], tenant.id])
    end

    it 'writes the creation to the account activity' do
      create_request(writer)

      expect(AccountActivity.where(api_token_id: json.dig('data', 'attributes', 'id')).pluck(:event, :by_user_id))
        .to eq([[AccountActivity::EVENT_API_TOKEN_CREATED, writer.id]])
    end

    it 'hides tokens from a user who only reads access control' do
      create_api_token

      get tokens_path, headers: bearer(person_token(reader))
      expect(response).to have_http_status(:forbidden)
      create_request(reader)
      expect(response).to have_http_status(:forbidden)
    end

    it 'refuses a token without expiry' do
      create_request(writer, expires_at: nil)

      expect(error_message).to include(model_error(:expires_at, :blank))
      expect([response.status, ApiToken.where(app: im_app.name).count]).to eq([400, 0])
    end

    it 'refuses an expiry more than two years ahead' do
      create_request(writer, expires_at: (2.years.from_now + 2.days).iso8601)

      expect(error_message).to include(model_error(:expires_at, :too_far, years: 2))
      expect([response.status, ApiToken.where(app: im_app.name).count]).to eq([400, 0])
    end

    it 'accepts an expiry on the last day of the two years' do
      create_request(writer, expires_at: 2.years.from_now.iso8601)

      expect(response).to have_http_status(:ok)
    end

    it 'refuses a token without roles' do
      create_request(writer, role_ids: [])

      expect(error_message).to include(model_error(:role_ids, :blank))
      expect(response).to have_http_status(:bad_request)
    end

    it 'refuses a role that no profile of the tenant may have' do
      create_request(writer, role_ids: [foreign_role.id.to_s])

      expect(error_message).to include(model_error(:role_ids, :not_available))
      expect([response.status, ApiToken.where(app: im_app.name).count]).to eq([400, 0])
    end

    it 'lets the creator grant a role they do not hold themselves' do
      create_request(writer, role_ids: [sync_role.id.to_s])

      expect(User.find(writer.id).global_candos(im_app.name)).not_to include(sync_functionality.cando)
      expect(response).to have_http_status(:ok)
    end

    it 'changes the roles of an existing token and answers with the roles before' do
      api_token = create_api_token
      patch "#{tokens_path}/#{api_token.id}", params: { data: { role_ids: [reader_role.id.to_s] } },
                                              headers: bearer(person_token(writer)), as: :json

      expect([response.status, json.dig('meta', 'role_ids_before'), json.dig('data', 'attributes', 'role_ids')])
        .to eq([200, [sync_role.id.to_s], [reader_role.id.to_s]])
    end

    it 'keeps the expiry when an update sends one' do
      api_token = create_api_token
      patch "#{tokens_path}/#{api_token.id}", params: { data: { expires_at: 700.days.from_now.iso8601 } },
                                              headers: bearer(person_token(writer)), as: :json

      expect(api_token.reload.expires_at).to be_within(1.second).of(api_token.expires_at)
    end

    it 'revokes a token, its access tokens and its group, and stops listing it' do
      api_token = create_api_token
      live_access_token = access_token_for(api_token.key)
      delete "#{tokens_path}/#{api_token.id}", headers: bearer(person_token(writer))

      expect(response).to have_http_status(:ok)
      expect(Doorkeeper::AccessToken.by_token(live_access_token)).to be_revoked
      expect(Actors::ApiTokenGroup.find(api_token.group_id).deleted).to be(true)
      get tokens_path, headers: bearer(person_token(writer))
      expect(json['data']).to be_empty
      expect(AccountActivity.where(api_token_id: api_token.id, event: AccountActivity::EVENT_API_TOKEN_REVOKED)
                            .pluck(:by_user_id, :ip)).to eq([[writer.id, '127.0.0.1']])
    end

    it 'does not list the token group as a profile or among the tenant`s groups' do
      api_token = create_api_token

      expect(AccessControl.for_tenant(tenant.id).map(&:id)).not_to include(api_token.group_id.to_s)
      expect(tenant.descendants.groups.pluck(:_id)).not_to include(api_token.group_id)
    end

    it 'does not show the token group in the actor tree a tenant member can read' do
      api_token = create_api_token
      get "/api/v1/user/tenant/#{tenant.id}", params: { include: 'children' }, headers: bearer(person_token(reader))

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(api_token.group_id.to_s)
    end

    it 'finds tokens by name with the quickfilter' do
      create_api_token(name: 'Payroll import')
      create_api_token(name: 'Staff sync')
      get tokens_path, params: { quickfilter: 'payroll' }, headers: bearer(person_token(writer))

      expect(json['data'].map { it.dig('attributes', 'name') }).to eq(['Payroll import'])
    end

    it 'does not widen the roles the tenant`s profiles may have' do
      expect { create_api_token(role_ids: [sync_role.id]) }
        .not_to(change { Actors::Tenant.find(tenant.id).available_role_ids.sort })
    end

    it 'never lets a user be mapped into the token group' do
      api_token = create_api_token
      mapping = Actors::Mapping.new(parent: api_token.group, map_actor: reader.actor)

      expect(mapping).not_to be_valid
      expect { api_token.group.map_into!(reader) }.to raise_error(ArgumentError)
    end

    it 'does not let a user pick the token group as an access group' do
      api_token = create_api_token
      reader.tenant_context = tenant.id.to_s
      reader.send(:set_access_group_ids=, [reader_group.id.to_s, api_token.group_id.to_s])

      expect(Actors::Mapping.where(parent_id: api_token.group_id).count).to eq(0)
    end
  end

  describe 'exchanging the key' do
    let!(:api_token) { create_api_token }

    it 'issues an access token of at most one hour without a refresh token' do
      exchange(api_token.key)
      issued = Doorkeeper::AccessToken.by_token(json['access_token'])

      expect([response.status, json.key?('refresh_token'), issued.refresh_token, issued.resource_owner_id])
        .to eq([200, false, nil, nil])
      expect(issued.expires_in).to be <= 1.hour.to_i
      expect(json['token_context']).to eq('kind' => 'api_token', 'tenant_id' => tenant.id.to_s,
                                          'origin' => { 'type' => 'api_token', 'id' => api_token.id.to_s })
    end

    it 'never outlives the key' do
      move_expiry(api_token, 10.minutes.from_now)
      exchange(api_token.key)

      expect(json['expires_in']).to be <= 10.minutes.to_i
    end

    it 'records the use and the last use' do
      exchange(api_token.key)

      expect(AccountActivity.where(api_token_id: api_token.id, event: AccountActivity::EVENT_API_TOKEN_USED).count)
        .to eq(1)
      expect(api_token.reload.last_used_at).to be_within(5.seconds).of(Time.current)
    end

    it 'rejects an unknown key' do
      exchange("#{ApiToken::KEY_PREFIX}doesnotexist")

      expect([response.status, json.dig('meta', 'msg', 'error')]).to eq([401, 'api_key_invalid'])
    end

    it 'rejects a revoked key' do
      api_token.revoke!(by: writer)
      exchange(api_token.key)

      expect(response).to have_http_status(:unauthorized)
    end

    it 'rejects an expired key' do
      move_expiry(api_token, 1.minute.ago)
      exchange(api_token.key)

      expect(response).to have_http_status(:unauthorized)
    end

    it 'rejects the key under another app' do
      exchange(api_token.key, app_name: 'identity-management')

      expect(response).to have_http_status(:unauthorized)
    end

    it 'keeps working after the creator left the tenant' do
      writer_group.unmap_from!(writer)
      writer.delete
      exchange(api_token.key)

      expect(response).to have_http_status(:ok)
    end
  end

  describe 'the Doorkeeper grant flows' do
    let!(:api_token) { create_api_token }

    it 'stay password and refresh_token' do
      expect(Doorkeeper.configuration.token_grant_types.uniq).to contain_exactly('password', 'refresh_token')
    end

    it 'do not turn the access token into a 30-day token through the refresh grant' do
      access_token = access_token_for(api_token.key)

      expect do
        post "/api/v1/#{im_app.name}/oauth/token", params: { grant_type: 'refresh_token', refresh_token: access_token }
      end.not_to(change { Doorkeeper::AccessToken.count })
      expect(response).to have_http_status(:unauthorized)
    end

    it 'do not extend the access token through the OTP step' do
      access_token = access_token_for(api_token.key)
      post '/api/v1/user/authenticate_otp', params: { otp: '123456' }, headers: bearer(access_token)

      expect(response).to have_http_status(:unauthorized)
      expect(Doorkeeper::AccessToken.by_token(access_token).expires_in).to be <= 1.hour.to_i
    end

    it 'keep the password grant working' do
      post "/api/v1/#{im_app.name}/oauth/token",
           params: { grant_type: 'password', username: writer.email, password:, app: im_app.name }

      expect([response.status, json['refresh_token'].present?, json.dig('data', 'attributes', 'token_context', 'kind')])
        .to eq([200, true, 'user'])
    end
  end

  describe 'GET /:app/user' do
    let!(:api_token) { create_api_token }

    it 'answers for the token with its tenant and candos only' do
      get "/api/v1/#{im_app.name}/user", headers: bearer(access_token_for(api_token.key))

      attributes = json.dig('data', 'attributes')
      expect([response.status, attributes['token_context']['kind'], attributes['email']])
        .to eq([200, 'api_token', nil])
      expect(attributes['tenants'].map { [it['id'], it['candos']] })
        .to eq([[tenant.id.to_s, [sync_functionality.cando]]])
      expect(attributes['candos']).to eq([sync_functionality.cando])
    end

    it 'still demands the OTP of a person who has not provided it' do
      writer.set(otp_enabled: true)
      get "/api/v1/#{im_app.name}/user", headers: bearer(person_token(writer))

      expect([response.status, json.dig('meta', 'msg', 'error'), json.dig('data', 'attributes')])
        .to eq([401, 'otp_required', nil])
    end

    it 'still demands a login without a token' do
      get "/api/v1/#{im_app.name}/user"

      expect(response).to have_http_status(:unauthorized)
    end

    it 'answers a person with their own account' do
      get "/api/v1/#{im_app.name}/user", headers: bearer(person_token(writer))

      expect([response.status, json.dig('data', 'attributes', 'email'),
              json.dig('data', 'attributes', 'token_context', 'kind')]).to eq([200, writer.email, 'user'])
    end

    it 'applies a change of roles without a new token' do
      access_token = access_token_for(api_token.key)
      api_token.role_ids = [reader_role.id]
      api_token.save!
      get "/api/v1/#{im_app.name}/user", headers: bearer(access_token)

      expect(json.dig('data', 'attributes', 'candos')).to eq([reader_functionality.cando])
    end

    it 'rejects the access token at once when the key is revoked' do
      access_token = access_token_for(api_token.key)
      ApiToken.find(api_token.id).revoke!(by: writer)
      get "/api/v1/#{im_app.name}/user", headers: bearer(access_token)

      expect(response).to have_http_status(:unauthorized)
    end

    it 'rejects the access token at once when the key expires' do
      access_token = access_token_for(api_token.key)
      move_expiry(api_token, 1.minute.ago)
      get "/api/v1/#{im_app.name}/user", headers: bearer(access_token)

      expect(response).to have_http_status(:unauthorized)
    end

    it 'marks a person`s token as kind user' do
      get "/api/v1/#{im_app.name}/user", headers: bearer(person_token(writer))

      expect(json.dig('data', 'attributes', 'token_context'))
        .to eq('kind' => 'user', 'tenant_id' => nil, 'origin' => nil)
    end
  end

  describe 'the access token anywhere else in IM' do
    let!(:api_token) { create_api_token(role_ids: [writer_role.id]) }
    let(:access_token) { access_token_for(api_token.key) }

    it 'cannot manage access control even with access-control.writer' do
      get tokens_path, headers: bearer(access_token)

      expect(response).to have_http_status(:unauthorized)
    end

    it 'cannot change the user' do
      put "/api/v1/#{im_app.name}/user", params: { data: { first_name: 'X' } }, headers: bearer(access_token), as: :json

      expect(response).to have_http_status(:unauthorized)
    end

    it 'cannot delete the user' do
      delete "/api/v1/#{im_app.name}/user", headers: bearer(access_token)

      expect(response).to have_http_status(:unauthorized)
    end

    it 'gets no token info' do
      get "/api/v1/#{im_app.name}/oauth/token/info", headers: bearer(access_token)

      expect(response).to have_http_status(:unauthorized)
    end
  end
end
