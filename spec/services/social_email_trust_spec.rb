require 'rails_helper'

# Samedis-care/samedis-care-issues#2369 (nOAuth): which social-login emails may find or open an account
RSpec.describe SocialEmailTrust do
  describe '.id_token?' do
    context 'with Microsoft' do
      let(:claims) { { 'email' => 'someone@customer.test', 'preferred_username' => 'someone@customer.test' } }
      let(:tenant) { { 'tid' => 'aaaa', 'iss' => 'https://login.microsoftonline.com/aaaa/v2.0' } }

      it 'trusts an email on the domain of the sign-in name' do
        expect(described_class.id_token?('microsoft', claims)).to be(true)
      end

      it 'compares the domains case-insensitively' do
        upper = claims.merge('preferred_username' => 'Someone@Customer.TEST')

        expect(described_class.id_token?('microsoft', upper)).to be(true)
      end

      it 'does not trust an email on another domain than the sign-in name (the nOAuth case)' do
        spoofed = claims.merge('preferred_username' => 'attacker@attacker.onmicrosoft.com')

        expect(described_class.id_token?('microsoft', spoofed)).to be(false)
      end

      it 'does not trust an email without a sign-in name' do
        expect(described_class.id_token?('microsoft', claims.except('preferred_username'))).to be(false)
      end

      it 'trusts an email Microsoft marks as on a verified domain (xms_edov)' do
        edov = claims.merge('preferred_username' => 'someone@customer.onmicrosoft.com', 'xms_edov' => true)

        expect(described_class.id_token?('microsoft', edov)).to be(true)
      end

      it 'ignores email_verified, which Microsoft does not vouch for' do
        spoofed = claims.merge('preferred_username' => 'attacker@attacker.test', 'email_verified' => true)

        expect(described_class.id_token?('microsoft', spoofed)).to be(false)
      end

      # a guest's preferred_username is its home sign-in name, which proves nothing about the
      # domains the signing tenant verified
      it 'does not trust a guest from another tenant' do
        guest = claims.merge(tenant, 'idp' => 'https://sts.windows.net/bbbb/')

        expect(described_class.id_token?('microsoft', guest)).to be(false)
      end

      # the issuer URI of a federated SAML IdP is the signing tenant admin's choice
      it 'does not trust a guest whose idp merely contains the tenant id' do
        federated = claims.merge(tenant, 'idp' => 'https://idp.evil.example/aaaa')

        expect(described_class.id_token?('microsoft', federated)).to be(false)
      end

      it 'does not trust a guest signed in by one-time passcode' do
        expect(described_class.id_token?('microsoft', claims.merge(tenant, 'idp' => 'mail'))).to be(false)
      end

      it 'trusts a member whose idp names its own tenant in the v1 form' do
        member = claims.merge(tenant, 'idp' => 'https://sts.windows.net/aaaa/')

        expect(described_class.id_token?('microsoft', member)).to be(true)
      end

      it 'trusts a member whose idp equals iss' do
        expect(described_class.id_token?('microsoft', claims.merge(tenant, 'idp' => tenant['iss']))).to be(true)
      end
    end

    context 'with Google or Apple' do
      it 'trusts a verified email' do
        expect(described_class.id_token?('google', { 'email' => 'a@b.test', 'email_verified' => true })).to be(true)
        expect(described_class.id_token?('apple', { 'email' => 'a@b.test', 'email_verified' => 'true' })).to be(true)
      end

      it 'treats a missing email_verified as not verified' do
        expect(described_class.id_token?('google', { 'email' => 'a@b.test' })).to be(false)
      end
    end

    it 'does not trust a token without email' do
      expect(described_class.id_token?('google', { 'email_verified' => true })).to be(false)
    end
  end

  describe '.omniauth?' do
    def auth(provider, info: {}, extra: {})
      OmniAuth::AuthHash.new(provider:, uid: 'x', info:, extra:)
    end

    it 'trusts the email of the Google strategy, which only passes verified ones' do
      expect(described_class.omniauth?(auth('google_oauth2', info: { email: 'a@b.test' }))).to be(true)
      expect(described_class.omniauth?(auth('google_oauth2', info: { unverified_email: 'a@b.test' }))).to be(false)
    end

    it 'trusts an Apple email only when Apple marks it verified' do
      expect(described_class.omniauth?(auth('apple', info: { email: 'a@b.test', email_verified: true }))).to be(true)
      expect(described_class.omniauth?(auth('apple', info: { email: 'a@b.test' }))).to be(false)
    end

    it 'trusts the email of a CustomAuthProvider, which already refused untrusted domains' do
      expect(described_class.omniauth?(auth('sso.customer.test', info: { email: 'a@customer.test' }),
                                       custom_auth_provider: Object.new)).to be(true)
    end

    it 'does not trust an unknown provider' do
      expect(described_class.omniauth?(auth('facebook', info: { email: 'a@b.test' }))).to be(false)
    end

    context 'with Microsoft Graph' do
      let(:email) { 'someone@customer.test' }

      it 'trusts an email on the domain of the userPrincipalName' do
        a = auth('microsoft_graph', info: { email: },
                                    extra: { raw_info: { userPrincipalName: 'someone@customer.test' } })

        expect(described_class.omniauth?(a)).to be(true)
      end

      it 'does not trust an email on another domain (the nOAuth case)' do
        a = auth('microsoft_graph', info: { email: },
                                    extra: { raw_info: { userPrincipalName: 'x@attacker.onmicrosoft.com' } })

        expect(described_class.omniauth?(a)).to be(false)
      end

      def edov_auth(id_token)
        auth('microsoft_graph', info: { email: },
                                extra: { raw_info: { userPrincipalName: 'x@customer.onmicrosoft.com' },
                                         params: { 'id_token' => id_token } })
      end

      it 'trusts xms_edov from a verified id_token of the token response' do
        verifier = instance_double(SocialTokenVerifier, verify!: { 'xms_edov' => true })
        allow(SocialTokenVerifier).to receive(:new).with(provider: 'microsoft', id_token: 'signed').and_return(verifier)

        expect(described_class.omniauth?(edov_auth('signed'))).to be(true)
      end

      # the strategy can also build its token response from request parameters
      it 'does not trust xms_edov from an unsigned id_token' do
        jwks = instance_double(Net::HTTPSuccess, body: { 'keys' => [] }.to_json)
        allow(jwks).to receive(:is_a?).with(Net::HTTPSuccess).and_return(true)
        allow(Net::HTTP).to receive(:get_response).and_return(jwks)
        Rails.cache.delete('social_token_verifier:jwks:microsoft')

        expect(described_class.omniauth?(edov_auth(JWT.encode({ 'xms_edov' => true }, nil, 'none')))).to be(false)
      end

      it 'does not trust an unreadable id_token' do
        a = auth('microsoft_graph', info: { email: },
                                    extra: { raw_info: { userPrincipalName: 'x@attacker.test' },
                                             params: { 'id_token' => 'garbage' } })

        expect(described_class.omniauth?(a)).to be(false)
      end
    end
  end
end
