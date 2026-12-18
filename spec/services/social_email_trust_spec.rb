require 'rails_helper'

# Samedis-care/samedis-care-issues#2369 (nOAuth): which social-login emails may find or open an account
RSpec.describe SocialEmailTrust do
  describe '.id_token?' do
    context 'with Microsoft' do
      let(:claims) { { 'email' => 'someone@customer.test', 'preferred_username' => 'someone@customer.test' } }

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

      it 'trusts xms_edov from the id_token of the token response' do
        id_token = JWT.encode({ 'xms_edov' => true }, nil, 'none')
        a = auth('microsoft_graph', info: { email: },
                                    extra: { raw_info: { userPrincipalName: 'x@customer.onmicrosoft.com' },
                                             params: { 'id_token' => id_token } })

        expect(described_class.omniauth?(a)).to be(true)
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
