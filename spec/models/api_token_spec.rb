require 'rails_helper'

RSpec.describe ApiToken do
  include_context 'with an API token tenant'

  describe 'the key' do
    it 'is kept as SHA-256 digest only' do
      api_token = create_api_token
      stored = described_class.collection.find(_id: api_token.id).first

      expect(stored.values.map(&:to_s)).not_to include(api_token.key)
      expect(stored['key_digest']).to eq(OpenSSL::Digest::SHA256.hexdigest(api_token.key))
    end

    it 'is not readable from a loaded token' do
      expect(described_class.find(create_api_token.id).key).to be_nil
    end

    it 'finds the token by its key' do
      api_token = create_api_token

      expect(described_class.find_by_key(api_token.key)).to eq(api_token)
    end
  end

  describe 'the access token' do
    it 'stores no refresh_token field' do
      # the unique index on refresh_token is sparse: a stored null would clash from the second token on
      access_token = create_api_token.issue_access_token!

      expect(Doorkeeper::AccessToken.collection.find(_id: access_token.id).first).not_to have_key('refresh_token')
    end
  end

  describe 'the group' do
    it 'takes a change of roles for a token whose name has no letters' do
      api_token = described_class.find(create_api_token(name: '***').id)
      api_token.role_ids = [reader_role.id]
      api_token.save!

      expect(Actors::ApiTokenGroup.find(api_token.group_id).role_ids).to eq([reader_role.id])
    end

    it 'follows the name of the token and keeps its roles' do
      api_token = described_class.find(create_api_token.id)
      api_token.update!(name: 'Renamed sync')

      group = Actors::ApiTokenGroup.find(api_token.group_id)
      expect([group.title, group.role_ids.map(&:to_s)]).to eq(['Renamed sync', api_token.role_ids])
    end
  end

  describe '#candos' do
    let(:api_token) { described_class.find(create_api_token(role_ids: [sync_role.id, reader_role.id]).id) }
    let(:candos) { described_class.find(api_token.id).candos }

    before { api_token }

    it 'come from the roles of the token' do
      expect(candos).to eq(["#{im_app.name}/access-control.reader", "#{im_app.name}/inventories.reader"])
    end

    it 'lose a role that was taken from the tenant' do
      sync_group.set(role_ids: [])

      expect(candos).to eq(["#{im_app.name}/access-control.reader"])
    end

    it 'lose a role whose last group in the tenant was deleted' do
      sync_group.set(deleted: true)

      expect(candos).to eq(["#{im_app.name}/access-control.reader"])
    end

    it 'are empty without an organization' do
      organization.set(deleted: true)

      expect(candos).to eq([])
    end
  end

  describe 'OTP' do
    let(:api_token) { create_api_token }

    it 'gives the access token of an API token no OTP duty' do
      access_token = api_token.issue_access_token!

      expect([access_token.im_otp_required, access_token.otp_satisfied?]).to eq([false, true])
    end

    it 'saves the access token of an API token without a user' do
      access_token = api_token.issue_access_token!
      access_token.im_otp_required = nil

      expect { access_token.update_attributes!(expires_in: -1) }.not_to raise_error
      expect(access_token.reload.im_otp_required).to be(false)
    end

    it 'keeps the OTP duty of a person with OTP' do
      writer.set(otp_enabled: true)

      expect(person_token(writer).im_otp_required).to be(true)
    end
  end

  describe '.due_for_reminder' do
    let(:now) { Time.current }
    # this tenant only, whatever else the test database holds
    let(:own_tokens) { described_class.for_tenant(tenant.id, im_app.name) }

    def token_expiring_in(duration)
      move_expiry(create_api_token(expires_at: 30.days.from_now), now + duration)
    end

    it 'picks a token for the 14-day reminder within 14 but beyond 3 days' do
      api_token = token_expiring_in(10.days)

      expect(own_tokens.due_for_reminder(14, now:).to_a).to eq([api_token])
      expect(own_tokens.due_for_reminder(3, now:).to_a).to be_empty
    end

    it 'picks only the 3-day reminder for a token expiring within 3 days' do
      api_token = token_expiring_in(2.days)

      expect(own_tokens.due_for_reminder(14, now:).to_a).to be_empty
      expect(own_tokens.due_for_reminder(3, now:).to_a).to eq([api_token])
    end

    it 'skips revoked and expired tokens' do
      token_expiring_in(2.days).revoke!
      token_expiring_in(-1.day)

      expect(own_tokens.due_for_reminder(3, now:).to_a).to be_empty
    end

    it 'sends no reminder whose day had passed when the token was created' do
      api_token = create_api_token(expires_at: 5.days.from_now)

      expect([api_token.reminder_14_sent_at.present?, api_token.reminder_3_sent_at]).to eq([true, nil])
    end
  end
end
