require 'rails_helper'

# What an API token may do in IM besides resolving itself
# (Samedis-care/samedis-care-issues#3940): invite staff into its own tenant,
# cancel these invitations and remove a user from the tenant.
RSpec.describe 'Invitations and removals with an API token' do
  include_context 'with an API token tenant'

  let!(:inviter_functionality) { api_token_functionality('invitations', 'writer') }
  let!(:inviter_role) { api_token_role('inviter', inviter_functionality) }
  let!(:inviter_group) { api_token_group('inviters', inviter_role) }
  let!(:other_tenant) { Actors::Tenant.create!(name: "apitok-other-#{sfx}", parent: im_app.container_tenants) }

  let!(:api_token) { create_api_token(role_ids: [inviter_role.id]) }
  let(:headers) { bearer(api_token.issue_access_token!) }
  let(:email) { "staff-#{sfx}@api-token-spec.test" }

  after { Invite.where(app: im_app.name).delete_all }

  def json = response.parsed_body
  def error_code = json.dig('meta', 'msg', 'error')
  def invites = Invite.where(app: im_app.name)
  def invitations_path(tenant_id = tenant.id) = "/api/v1/#{im_app.name}/#{tenant_id}/invitations"
  def user_path(user, tenant_id = tenant.id) = "/api/v1/access_control/tenant/#{tenant_id}/users/#{user.id}"

  def invite(headers: self.headers, tenant_id: tenant.id, **attributes)
    data = { invitable_type: 'tenant', invitable_id: tenant_id.to_s, auto_accept: true, email:,
             valid_until: 1.year.from_now.iso8601 }.merge(attributes)
    post invitations_path(tenant_id), params: { data: }, headers:, as: :json
  end

  def headers_without_the_cando
    bearer(create_api_token(role_ids: [writer_role.id], name: 'Writer').issue_access_token!)
  end

  def member?(user) = Actors::Mapping.where(tenant_id: tenant.id, user_id: user.id, deleted: false).exists?

  describe 'POST invitations' do
    it 'creates the auto-join and answers its token and expiry' do
      invite

      attributes = json.dig('data', 'attributes')
      expect([response.status, attributes['token'].present?]).to eq([200, true])
      expect(Time.zone.parse(attributes['valid_until'])).to be_within(1.minute).of(1.year.from_now)
      expect(invites.map { [it.token, it.email, it.tenant_id.to_s, it.auto_accept, it.api_token_id] })
        .to eq([[attributes['token'], email, tenant.id.to_s, true, api_token.id.to_s]])
    end

    it 'tells neither the tenant`s access groups nor whether the address has an account' do
      invite(email: reader.email)

      expect([response.status, json['meta'].key?('access_groups'), json.dig('data', 'attributes', 'has_account')])
        .to eq([200, false, nil])
    end

    it 'leaves no invitation when the key is revoked while it is being created' do
      headers
      allow(SuppressionList).to receive(:release_bounced) { ApiToken.find(api_token.id).set(revoked_at: Time.current) }
      invite

      expect([response.status, invites.count]).to eq([401, 0])
    end

    it 'takes what the SCB sends along' do
      invite(tenant_id: tenant.id, invited_by_id: 'x', inviting_user: { email: nil, username: 'Sync' })

      expect(response).to have_http_status(:ok)
    end

    it 'refuses a token without invitations.writer, also with access-control.writer' do
      invite(headers: headers_without_the_cando)

      expect([response.status, invites.count]).to eq([403, 0])
    end

    it 'refuses another tenant' do
      invite(tenant_id: other_tenant.id)

      expect([response.status, invites.count]).to eq([403, 0])
    end

    it 'refuses a revoked key even with an access token that still runs' do
      headers
      api_token.set(revoked_at: Time.current)
      invite

      expect([response.status, invites.count]).to eq([401, 0])
    end

    it 'refuses an expired key' do
      headers
      move_expiry(api_token, 1.minute.ago)
      invite

      expect([response.status, invites.count]).to eq([401, 0])
    end

    it 'refuses the token under another app' do
      other_app = Actors::App.create!(name: "apitok-b-#{sfx}")
      post "/api/v1/#{other_app.name}/#{tenant.id}/invitations", params: { data: { email: } }, headers:, as: :json

      expect([response.status, invites.count]).to eq([401, 0])
    ensure
      other_app&.delete
    end

    {
      'access groups' => { actions: { access_groups: ['admins'] } },
      'another type' => { invitable_type: 'access_control' },
      'a redirect' => { target_url: 'https://example.test' },
      'a user id instead of an email' => { email: nil, user_id: BSON::ObjectId.new.to_s },
      'another tenant in the body' => { invitable_id: BSON::ObjectId.new.to_s },
      'no auto-join' => { auto_accept: false }
    }.each do |what, attributes|
      it "refuses #{what}" do
        invite(**attributes)

        expect([response.status, error_code, invites.count]).to eq([400, 'api_token_invitation_invalid', 0])
      end
    end

    it 'leaves a person what they could invite before' do
      invite(headers: bearer(person_token(writer)), invitable_type: 'access_control',
             actions: { access_group_ids: [reader_group.id.to_s] })

      expect([response.status, json['meta'].key?('access_groups'), invites.pluck(:api_token_id)])
        .to eq([200, true, [nil]])
    end

    it 'still demands the OTP of a person who has not provided it' do
      token = person_token(writer)
      token.set(im_otp_required: true, im_otp_provided: false)
      invite(headers: bearer(token))

      expect([response.status, invites.count]).to eq([401, 0])
    end

    it 'still demands a login' do
      invite(headers: {})

      expect([response.status, invites.count]).to eq([401, 0])
    end
  end

  describe 'DELETE invitations' do
    def stored_invite(**attributes)
      Invite.create!({ app: im_app.name, tenant_id: tenant.id.to_s, email:, invitable_type: 'tenant',
                       auto_accept: true }.merge(attributes))
    end

    it 'cancels several auto-joins, also ones a person created' do
      tokens = [stored_invite(api_token_id: api_token.id.to_s), stored_invite].map(&:token)
      delete "#{invitations_path}/#{tokens.join(',')}", headers: headers

      expect([response.status, invites.count]).to eq([200, 0])
    end

    it 'leaves invitations into access groups alone' do
      kept = stored_invite(invitable_type: 'access_control')
      delete "#{invitations_path}/#{kept.token}", headers: headers

      expect(invites.pluck(:token)).to eq([kept.token])
    end

    it 'leaves another tenant`s invitation alone' do
      kept = stored_invite(tenant_id: other_tenant.id.to_s)
      delete "#{invitations_path}/#{kept.token}", headers: headers

      expect(invites.pluck(:token)).to eq([kept.token])
    end

    it 'refuses a token without invitations.writer, another tenant and a revoked key' do
      kept = stored_invite
      delete "#{invitations_path}/#{kept.token}", headers: headers_without_the_cando
      statuses = [response.status]
      delete "#{invitations_path(other_tenant.id)}/#{kept.token}", headers: headers
      statuses << response.status
      api_token.set(revoked_at: Time.current)
      delete "#{invitations_path}/#{kept.token}", headers: headers
      statuses << response.status

      expect([statuses, invites.count]).to eq([[403, 403, 401], 1])
    end
  end

  describe 'DELETE a user of the tenant' do
    it 'removes the access, answers no user data and leaves a trace' do
      delete user_path(reader), headers: headers

      expect([response.status, json.key?('data'), member?(reader)]).to eq([200, false, false])
      expect(AccountActivity.where(event: AccountActivity::EVENT_API_TOKEN_REMOVED_USER)
                            .where(api_token_id: api_token.id).pluck(:target_user_id, :user_id))
        .to eq([[reader.id, nil]])
    end

    it 'keeps somebody who manages the tenant`s access' do
      delete user_path(writer), headers: headers

      expect([response.status, error_code, member?(writer)]).to eq([403, 'api_token_protected_user', true])
    end

    it 'answers 404 for somebody who is not in the tenant' do
      delete user_path(api_token_user('stranger')), headers: headers

      expect(response).to have_http_status(:not_found)
    end

    it 'refuses a token without invitations.writer, another tenant and a revoked key' do
      delete user_path(reader), headers: headers_without_the_cando
      statuses = [response.status]
      delete user_path(reader, other_tenant.id), headers: headers
      statuses << response.status
      api_token.set(revoked_at: Time.current)
      delete user_path(reader), headers: headers
      statuses << response.status

      expect([statuses, member?(reader)]).to eq([[403, 403, 401], true])
    end

    it 'still lets a person remove an access manager' do
      second = api_token_user('second').tap { writer_group.map_into!(it) }
      delete user_path(second), headers: bearer(person_token(writer))

      expect([response.status, json.dig('data', 'id'), member?(second)]).to eq([200, second.id.to_s, false])
    end
  end

  describe 'everything else on these controllers' do
    it 'stays closed to the token' do
      statuses = [
        -> { get user_path(reader), headers: headers },
        -> { get user_path(reader).delete_suffix("/#{reader.id}"), headers: headers },
        lambda {
          put user_path(reader), params: { data: { access_group_ids: [writer_group.id.to_s] } }, headers:, as: :json
        }
      ].map { |request| request.call && response.status }

      expect(statuses).to eq([401, 401, 401])
    end
  end

  describe 'revoking the key' do
    let(:tokens_path) { "/api/v1/access_control/tenant/#{tenant.id}/api_tokens" }

    it 'ends its open invitations and names them, but not other ones' do
      invite
      open_invite = invites.first
      done = Invite.create!(app: im_app.name, tenant_id: tenant.id.to_s, email: 'done@api-token-spec.test',
                            invitable_type: 'tenant', done: true, api_token_id: api_token.id.to_s)
      by_person = Invite.create!(app: im_app.name, tenant_id: tenant.id.to_s, email:, invitable_type: 'tenant')

      delete "#{tokens_path}/#{api_token.id}", headers: bearer(person_token(writer))

      expect([response.status, json.dig('meta', 'cancelled_invitation_tokens')]).to eq([200, [open_invite.token]])
      expect(invites.pluck(:token)).to contain_exactly(done.token, by_person.token)
    end

    it 'finishes a revocation that failed midway when it is repeated' do
      invite
      api_token.set(revoked_at: Time.current)

      delete "#{tokens_path}/#{api_token.id}", headers: bearer(person_token(writer))

      expect([response.status, json.dig('meta', 'cancelled_invitation_tokens').size, invites.count]).to eq([200, 1, 0])
    end

    it 'names the same invitations again when it is repeated' do
      invite
      token = invites.first.token
      answers = Array.new(2) do
        delete "#{tokens_path}/#{api_token.id}", headers: bearer(person_token(writer))
        [response.status, json.dig('meta', 'cancelled_invitation_tokens')]
      end

      expect(answers).to eq([[200, [token]], [200, [token]]])
    end

    it 'answers an empty list without open invitations' do
      delete "#{tokens_path}/#{api_token.id}", headers: bearer(person_token(writer))

      expect(json.dig('meta', 'cancelled_invitation_tokens')).to eq([])
    end
  end
end
