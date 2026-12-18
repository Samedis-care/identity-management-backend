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
        allow(described_class).to receive(:tenant_organization).and_return({ domains: [] })
        a = auth('microsoft_graph', info: { email: },
                                    extra: { raw_info: { userPrincipalName: 'x@attacker.test' },
                                             params: { 'id_token' => 'garbage' } })

        expect(described_class.omniauth?(a)).to be(false)
      end
    end
  end

  # many customer tenants sign in with a UPN on another domain than their mail
  describe '.omniauth? with a Microsoft UPN on another domain than the email' do
    let(:email) { 'someone@customer.test' }
    let(:a) do
      OmniAuth::AuthHash.new(provider: 'microsoft_graph', uid: 'x', info: { email: },
                             credentials: { token: 'graph-token' },
                             extra: { raw_info: { userPrincipalName: 'someone@customer-group.test' } })
    end

    def organization(*domains)
      allow(described_class).to receive(:tenant_organization).with('graph-token')
                                                             .and_return({ tid: 'tttt', domains: })
    end

    it "trusts an email on a verified domain of the user's own tenant" do
      organization('customer-group.test', 'Customer.TEST')

      expect(described_class.omniauth?(a)).to be(true)
    end

    it "does not trust an email on a domain the user's tenant has not verified (the nOAuth case)" do
      organization('attacker.onmicrosoft.com')

      expect(described_class.omniauth?(a)).to be(false)
    end

    it 'logs which rule decided, with domains but not the address' do
      organization('customer-group.test', 'customer.test')
      allow(Rails.logger).to receive(:info)

      described_class.omniauth?(a)

      expect(Rails.logger).to have_received(:info).with(
        '[SocialEmailTrust] microsoft browser: trusted=true rule=verified_domains email_domain=customer.test ' \
        'upn_domain=customer-group.test tid=tttt verified_domains=customer-group.test,customer.test'
      )
      expect(Rails.logger).not_to have_received(:info).with(/someone@/)
    end

    it 'does not ask Graph when the UPN domain already matches' do
      allow(described_class).to receive(:tenant_organization)
      a.extra.raw_info.userPrincipalName = 'someone@customer.test'

      expect(described_class.omniauth?(a)).to be(true)
      expect(described_class).not_to have_received(:tenant_organization)
    end
  end

  describe '.tenant_organization' do
    def graph_response(klass, body)
      response = klass.new('1.1', klass == Net::HTTPOK ? '200' : '401', '')
      allow(response).to receive(:body).and_return(body)
      http = instance_double(Net::HTTP)
      allow(http).to receive(:request) do |req|
        @sent = req
        response
      end
      allow(Net::HTTP).to receive(:start).with('graph.microsoft.com', 443, hash_including(use_ssl: true))
                                         .and_yield(http)
    end

    it 'reads the tenant id and verified domain names with the access token' do
      org = { id: 'tttt', verifiedDomains: [{ name: 'a.test' }, { name: 'b.test' }] }
      graph_response(Net::HTTPOK, { value: [org] }.to_json)

      expect(described_class.tenant_organization('graph-token')).to eq({ tid: 'tttt', domains: %w[a.test b.test] })
      expect(@sent['Authorization']).to eq('Bearer graph-token')
    end

    it 'returns no domains when Graph refuses the token' do
      graph_response(Net::HTTPUnauthorized, '{}')

      expect(described_class.tenant_organization('graph-token')).to eq({ domains: [] })
    end

    it 'returns no domains when Graph cannot be reached' do
      allow(Net::HTTP).to receive(:start).and_raise(Net::OpenTimeout)

      expect(described_class.tenant_organization('graph-token')).to eq({ domains: [] })
    end

    it 'does not call Graph without a token' do
      allow(Net::HTTP).to receive(:start)

      expect(described_class.tenant_organization(nil)).to eq({ domains: [] })
      expect(Net::HTTP).not_to have_received(:start)
    end
  end
end
