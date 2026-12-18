require 'rails_helper'

RSpec.describe 'Social Auth Endpoint', type: :request do
  let(:rsa_key) { OpenSSL::PKey::RSA.generate(2048) }
  let(:kid) { 'test-key-id-123' }

  let(:jwks_json) do
    jwk = JWT::JWK.new(rsa_key, kid:)
    { 'keys' => [jwk.export] }.to_json
  end

  let(:valid_claims) do
    {
      'sub' => '123456789',
      'email' => "socialuser_#{SecureRandom.hex(4)}@example.com",
      'email_verified' => true,
      'name' => 'Social User',
      'given_name' => 'Social',
      'family_name' => 'User',
      'iss' => 'accounts.google.com',
      'aud' => 'test-google-client-id',
      'exp' => 1.hour.from_now.to_i,
      'iat' => Time.current.to_i
    }
  end

  def build_token(claims)
    JWT.encode(claims, rsa_key, 'RS256', { kid: })
  end

  before do
    # Stub JWKS HTTP fetch at the Net::HTTP level (works in request specs)
    jwks_body = jwks_json
    http_response = instance_double(Net::HTTPSuccess, body: jwks_body, is_a?: true)
    allow(http_response).to receive(:is_a?).with(Net::HTTPSuccess).and_return(true)
    allow(Net::HTTP).to receive(:get_response).and_return(http_response)

    # Ensure cache doesn't interfere between examples
    Rails.cache.clear

    ENV['GOOGLE_OAUTH_CLIENT_ID'] = 'test-google-client-id'
    ENV['GOOGLE_IOS_CLIENT_ID'] = nil
    ENV['GOOGLE_ANDROID_CLIENT_ID'] = nil
  end

  describe 'POST /api/v1/:app/auth/social' do
    let(:url) { '/api/v1/identity-management/auth/social' }
    let(:json_headers) { { 'Content-Type' => 'application/json' } }

    it 'returns 400 when provider is missing' do
      post url, params: { id_token: 'abc' }.to_json, headers: json_headers
      expect(response.status).to eq(400)
    end

    it 'returns 400 when id_token is missing' do
      post url, params: { provider: 'google' }.to_json, headers: json_headers
      expect(response.status).to eq(400)
    end

    it 'returns 401 for an unsupported provider' do
      post url, params: { provider: 'facebook', id_token: 'abc' }.to_json, headers: json_headers
      expect(response.status).to eq(401)
    end

    it 'returns 401 for a malformed token' do
      post url, params: { provider: 'google', id_token: 'not.a.valid.jwt' }.to_json, headers: json_headers
      expect(response.status).to eq(401)
    end

    context 'with a valid Google id_token' do
      let(:id_token) { build_token(valid_claims) }

      it 'creates a user and returns Doorkeeper tokens' do
        post url, params: { provider: 'google', id_token: }.to_json, headers: json_headers

        expect(response.status).to eq(200)
        body = JSON.parse(response.body)
        expect(body['access_token']).to be_present
        expect(body['refresh_token']).to be_present
        expect(body['token_type']).to eq('Bearer')
        expect(body['expires_in']).to be_present

        # User created with correct provider mapping
        user = User.where(email: valid_claims['email']).first
        expect(user).not_to be_nil
        expect(user.provider).to eq('google_oauth2')
        expect(user.uid).to eq('123456789')
      end

      it 'reuses an existing user with matching email' do
        email = valid_claims['email']
        User.create!(
          email:,
          password: 'TestPassword123!',
          password_confirmation: 'TestPassword123!',
          first_name: 'Existing',
          last_name: 'User',
          confirmed_at: Time.current
        )

        post url, params: { provider: 'google', id_token: }.to_json, headers: json_headers

        expect(response.status).to eq(200)
        expect(User.where(email:).count).to eq(1)
      end
    end

    # Samedis-care/samedis-care-issues#2572: the blacklist is now enforced when a user is
    # created, and from_omniauth used to save! -- a blacklisted domain raised a 500 instead of
    # reaching the controller's own errors check
    context 'with an email on a blacklisted domain' do
      let(:domain) { "blocked-sso-#{SecureRandom.hex(4)}.test" }
      let(:claims) { valid_claims.merge('email' => "someone@#{domain}") }
      let(:id_token) { build_token(claims) }

      before { EmailBlacklist.create!(domain:, active: true) }

      after { EmailBlacklist.where(domain:).delete_all }

      it 'answers 422 with the blacklist message instead of raising' do
        post url, params: { provider: 'google', id_token: }.to_json, headers: json_headers

        expect(response.status).to eq(422)
        expect(response.body).to include(I18n.t('errors.email.blacklisted'))
      end

      it 'does not create a user' do
        post url, params: { provider: 'google', id_token: }.to_json, headers: json_headers

        expect(User.where(email: claims['email']).first).to be_nil
      end

      # Apple only sends the name on the very first sign-in, i.e. exactly the new-user case:
      # the name block used to save! the rejected, unsaved user and raise
      context 'when Apple sends the name with the first sign-in' do
        let(:ec_key) { OpenSSL::PKey::EC.generate('prime256v1') }
        let(:apple_claims) { claims.merge('iss' => 'https://appleid.apple.com', 'aud' => 'test-apple-client-id') }
        let(:apple_token) { JWT.encode(apple_claims, ec_key, 'ES256', { kid: }) }

        before do
          jwks = { 'keys' => [JWT::JWK.new(ec_key, kid:).export] }.to_json
          response_double = instance_double(Net::HTTPSuccess, body: jwks)
          allow(response_double).to receive(:is_a?).with(Net::HTTPSuccess).and_return(true)
          allow(Net::HTTP).to receive(:get_response).and_return(response_double)
          ENV['APPLE_CLIENT_ID'] = 'test-apple-client-id'
        end

        after { ENV['APPLE_CLIENT_ID'] = nil }

        it 'answers 422 instead of raising' do
          post url,
               params: { provider: 'apple', id_token: apple_token, name: { first: 'Ap', last: 'Ple' } }.to_json,
               headers: json_headers

          expect(response.status).to eq(422)
          expect(response.body).to include(I18n.t('errors.email.blacklisted'))
        end
      end
    end

    # Samedis-care/samedis-care-issues#2369 (nOAuth): any Entra tenant can sign a token whose
    # email is someone else's address
    context 'with a Microsoft id_token' do
      let(:sfx) { SecureRandom.hex(4) }
      let(:email) { "victim-#{sfx}@customer-#{sfx}.test" }
      let(:oid) { SecureRandom.uuid }
      let(:ms_claims) do
        {
          'sub' => "pairwise-#{sfx}", 'oid' => oid, 'tid' => SecureRandom.uuid,
          'email' => email, 'preferred_username' => "attacker-#{sfx}@attacker-#{sfx}.onmicrosoft.com",
          'name' => 'Ms User', 'iss' => "https://login.microsoftonline.com/#{SecureRandom.uuid}/v2.0",
          'aud' => 'test-azure-client-id', 'exp' => 1.hour.from_now.to_i, 'iat' => Time.current.to_i
        }
      end

      before { ENV['AZURE_APPLICATION_CLIENT_ID'] = 'test-azure-client-id' }

      after do
        ENV['AZURE_APPLICATION_CLIENT_ID'] = nil
        User.where(email:).each(&:destroy)
      end

      def existing_user(**attrs)
        User.create!(email:, password: 'TestPassword123!', password_confirmation: 'TestPassword123!',
                     first_name: 'Existing', last_name: 'User', confirmed_at: Time.current, **attrs)
      end

      it 'refuses to sign in to an existing account by a spoofed email' do
        existing_user

        post url, params: { provider: 'microsoft', id_token: build_token(ms_claims) }.to_json, headers: json_headers

        expect(response.status).to eq(422)
        expect(response.body).to include(I18n.t('errors.email.social_unverified'))
        expect(response.body).not_to include('access_token')
      end

      it 'signs in the account linked to the object id' do
        user = existing_user(provider: 'microsoft_graph', uid: oid)

        post url, params: { provider: 'microsoft', id_token: build_token(ms_claims) }.to_json, headers: json_headers

        expect(response.status).to eq(200)
        expect(Doorkeeper::AccessToken.find_by(token: JSON.parse(response.body)['access_token']).resource_owner_id)
          .to eq(user.id)
      end

      it 'links an account by an email on the sign-in domain to the object id, not sub' do
        user = existing_user
        claims = ms_claims.merge('preferred_username' => "someone@customer-#{sfx}.test")

        post url, params: { provider: 'microsoft', id_token: build_token(claims) }.to_json, headers: json_headers

        expect(response.status).to eq(200)
        expect([user.reload.provider, user.uid]).to eq(['microsoft_graph', oid])
      end
    end

    context 'with a valid token but expired signature' do
      it 'returns 401' do
        expired_claims = valid_claims.merge('exp' => 1.hour.ago.to_i)
        id_token = build_token(expired_claims)
        post url, params: { provider: 'google', id_token: }.to_json, headers: json_headers
        expect(response.status).to eq(401)
        body = JSON.parse(response.body)
        expect(body.dig('meta', 'msg', 'message')).to include('expired')
      end
    end
  end
end
