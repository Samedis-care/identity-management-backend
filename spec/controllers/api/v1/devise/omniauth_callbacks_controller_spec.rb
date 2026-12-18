require 'rails_helper'

RSpec.describe Api::V1::Devise::OmniauthCallbacksController, type: :controller do
  include Devise::Test::ControllerHelpers

  before { @request.env['devise.mapping'] = Devise.mappings[:user] }

  let(:provider_domain) { 'sso.example.com' }

  let(:provider) do
    instance_double(
      CustomAuthProvider,
      domain: provider_domain,
      create_code_verifier!: 'test-verifier-abc',
      # Return a plain string so redirect_to is happy
      passthru_uri: 'https://sso.example.com/oauth2/authorize?client_id=x',
      access_token: { 'access_token' => 'tok', 'expires_in' => 3600 },
      auth: OmniAuth::AuthHash.new(provider: 'sso.example.com', uid: 'sub@sso.example.com',
                                   info: { email: 'someone@example.com' })
    )
  end

  before do
    # Avoid real DB lookups
    allow(CustomAuthProvider).to receive_messages(for_domain: provider, enabled: double(find_by: provider))
    # failure path calls User.redirect_url_login
    allow(User).to receive(:redirect_url_login).and_return('https://app.example.com/login')
  end

  # ──────────────────────────────────────────────
  # dynamic_provider_authorize
  # ──────────────────────────────────────────────
  describe 'GET #dynamic_provider_authorize' do
    def do_request
      get :dynamic_provider_authorize,
          params: {
            provider: provider_domain,
            state: { app: 'test-app', redirect_host: 'https://app.example.com' }.to_json
          }
    end

    it 'stores a nonce in the session' do
      do_request
      expect(session[:oauth_state_nonce]).to be_present
    end

    it 'generates a different nonce on each request' do
      do_request
      nonce1 = session[:oauth_state_nonce]
      do_request
      nonce2 = session[:oauth_state_nonce]
      expect(nonce1).not_to eq(nonce2)
    end

    it 'embeds the nonce in the state passed to the provider' do
      captured_state = nil
      allow(provider).to receive(:passthru_uri) do |**kwargs|
        captured_state = JSON.parse(kwargs[:state]) rescue nil
        'https://sso.example.com/oauth2/authorize'
      end
      do_request
      expect(captured_state).not_to be_nil
      expect(captured_state['nonce']).to eq(session[:oauth_state_nonce])
    end

    it 'redirects to the provider authorize URI' do
      do_request
      expect(response).to be_redirect
      expect(response.location).to include('sso.example.com')
    end

    it 'sets the code_verifier cookie' do
      do_request
      expect(cookies[:code_verifier]).to eq('test-verifier-abc')
    end

    # a bare link, e.g. fetched by the link preview of a chat or mail client
    context 'without state and app' do
      def do_request(params = {})
        get :dynamic_provider_authorize, params: { provider: provider_domain }.merge(params)
      end

      it 'redirects to the login page instead of the provider' do
        do_request
        expect(response).to redirect_to('https://app.example.com/login')
      end

      it 'uses the identity-management login page' do
        do_request
        expect(User).to have_received(:redirect_url_login).with('identity-management')
      end

      it 'creates no code verifier' do
        do_request
        expect(provider).not_to have_received(:create_code_verifier!)
      end

      it 'stores no nonce in the session' do
        do_request
        expect(session[:oauth_state_nonce]).to be_nil
      end

      it 'sets no code_verifier cookie' do
        do_request
        expect(cookies[:code_verifier]).to be_nil
      end

      ['not json', '"a string"', '[1, 2]', 'null', { 'app' => 'test-app' }].each do |bad_state|
        it "treats the state #{bad_state.inspect} as missing" do
          do_request(state: bad_state)
          expect(response).to redirect_to('https://app.example.com/login')
        end
      end
    end
  end

  # ──────────────────────────────────────────────
  # dynamic_provider_callback — CSRF nonce checks
  # ──────────────────────────────────────────────
  describe 'GET #dynamic_provider_callback' do
    let(:nonce) { 'secure-nonce-abc123' }
    let(:valid_state) do
      { app: 'test-app', redirect_host: 'https://app.example.com', nonce: }.to_json
    end
    let(:wrong_nonce_state) do
      { app: 'test-app', redirect_host: 'https://app.example.com', nonce: 'WRONG-NONCE' }.to_json
    end

    # Full oauth flow stubs for the "happy path" tests
    before do
      user_double = instance_double(
        User,
        id: BSON::ObjectId.new,
        errors: instance_double(ActiveModel::Errors, empty?: true),
        app_context: 'test-app',
        invite_token: nil,
        host: 'https://app.example.com',
        redirect_path: '/',
        'app_context=' => nil,
        'invite_token=' => nil,
        'redirect_path=' => nil,
        'redirect_host=' => nil,
        redirect_url_authenticated: 'https://app.example.com/?token=tok'
      )
      allow(user_double).to receive(:claim_invite_token!)
      allow(user_double).to receive(:auto_accept_invites!)
      allow(User).to receive(:from_omniauth).and_return(user_double)
      allow(Doorkeeper::AccessToken).to receive(:create).and_return(
        instance_double(
          Doorkeeper::AccessToken,
          token: 'tok', refresh_token: 'ref', expires_in: 3600
        )
      )
    end

    context 'when the nonce matches' do
      def do_valid_callback
        session[:oauth_state_nonce] = nonce
        get :dynamic_provider_callback,
            params: { provider: provider_domain, code: 'auth-code-xyz', state: valid_state }
      end

      it 'proceeds without raising a FailedAuthError' do
        expect { do_valid_callback }.not_to raise_error
      end

      it 'consumes the nonce from the session (one-time use)' do
        do_valid_callback
        expect(session[:oauth_state_nonce]).to be_nil
      end

      it 'redirects to the authenticated URL' do
        do_valid_callback
        expect(response).to be_redirect
        expect(response.location).to include('app.example.com')
      end

      # Samedis-care/samedis-care-issues#3666: the revoke endpoint needs the provider
      # to build the IdP logout URL for this session
      it 'remembers the provider domain on the issued token' do
        do_valid_callback
        expect(Doorkeeper::AccessToken).to have_received(:create)
          .with(hash_including(im_sso_provider: provider_domain))
      end
    end

    # Samedis-care/samedis-care-issues#2572: from_omniauth now hands back an unsaved user
    # carrying errors (e.g. blacklisted email domain) instead of raising; do_oauth must turn
    # that into a login redirect. It used to call ActiveModel::Errors#keys, which Rails 7+ removed.
    context 'when the user comes back with validation errors' do
      let(:invalid_user) do
        User.new(email: 'someone@blocked.test').tap { |user| user.errors.add(:email, 'not valid') }
      end

      before { allow(User).to receive(:from_omniauth).and_return(invalid_user) }

      it 'redirects to the login url with oauth_incomplete and the failing attribute' do
        session[:oauth_state_nonce] = nonce
        get :dynamic_provider_callback,
            params: { provider: provider_domain, code: 'auth-code-xyz', state: valid_state }

        expect(response).to be_redirect
        expect(response.location).to include('error=oauth_incomplete', 'message=email')
      end
    end

    context 'when the nonce does not match' do
      def do_wrong_nonce_callback
        session[:oauth_state_nonce] = nonce
        get :dynamic_provider_callback,
            params: { provider: provider_domain, code: 'auth-code-xyz', state: wrong_nonce_state }
      end

      it 'redirects to the failure URL (oauth_error handler)' do
        do_wrong_nonce_callback
        expect(response).to be_redirect
      end

      it 'does not proceed to the oauth token flow' do
        expect(provider).not_to receive(:access_token)
        do_wrong_nonce_callback
      end
    end

    context 'when there is no nonce in the session' do
      it 'redirects to the failure URL (oauth_error handler)' do
        get :dynamic_provider_callback,
            params: { provider: provider_domain, code: 'auth-code-xyz', state: valid_state }
        expect(response).to be_redirect
      end
    end

    context 'when the state param is missing entirely' do
      it 'redirects to the failure URL (oauth_error handler)' do
        session[:oauth_state_nonce] = nonce
        get :dynamic_provider_callback,
            params: { provider: provider_domain, code: 'auth-code-xyz' }
        expect(response).to be_redirect
      end
    end

    # state[nonce]=... arrives as a hash, not a JSON string
    context 'when the state param is a nested query parameter' do
      it 'redirects to the failure URL (oauth_error handler)' do
        session[:oauth_state_nonce] = nonce
        get :dynamic_provider_callback,
            params: { provider: provider_domain, code: 'auth-code-xyz', state: { nonce: } }
        expect(response).to be_redirect
      end
    end
  end

  # Samedis-care/samedis-care-issues#2369 (nOAuth): the browser Microsoft login skips the gem's
  # domain check, so the email of any Entra tenant's user must not find an account by itself
  describe 'GET #microsoft_graph' do
    let(:sfx) { SecureRandom.hex(4) }
    let(:email) { "victim-#{sfx}@customer-#{sfx}.test" }
    let(:oid) { SecureRandom.uuid }
    let(:tenant_domains) { ["attacker-#{sfx}.onmicrosoft.com"] }
    let!(:victim) do
      User.create!(email:, first_name: 'Vic', last_name: 'Tim', password: 'TestPassword123!',
                   password_confirmation: 'TestPassword123!', confirmed_at: Time.current)
    end

    def ms_auth(upn)
      OmniAuth::AuthHash.new(provider: 'microsoft_graph', uid: oid,
                             info: { email:, first_name: 'Mal', last_name: 'Lory' },
                             credentials: { token: 't', expires: false },
                             extra: { raw_info: { userPrincipalName: upn } })
    end

    before do
      allow(SocialEmailTrust).to receive(:tenant_organization).with('t')
                                                              .and_return({ tid: 'tttt', domains: tenant_domains })
    end

    after { victim.destroy }

    it 'refuses a spoofed email and does not link the account' do
      @request.env['omniauth.auth'] = ms_auth("attacker@attacker-#{sfx}.onmicrosoft.com")
      allow(Doorkeeper::AccessToken).to receive(:create)

      get :microsoft_graph, params: { app: 'identity-management' }

      expect(response.location).to include('error=oauth_incomplete')
      expect(Rack::Utils.parse_query(URI.parse(response.location).query)['failure_message'])
        .to eq(I18n.t('errors.email.social_unverified'))
      expect(Doorkeeper::AccessToken).not_to have_received(:create)
      expect(victim.reload.uid).to be_nil
    end

    it 'links the account when the email is on the domain of the sign-in name' do
      @request.env['omniauth.auth'] = ms_auth("someone@customer-#{sfx}.test")
      # the test env has no app urls to build the target from
      allow_any_instance_of(User).to receive(:redirect_url_authenticated).and_return('https://app.example.com/?t')

      get :microsoft_graph, params: { app: 'identity-management' }

      expect(response).to redirect_to('https://app.example.com/?t')
      expect(victim.reload.uid).to eq(oid)
    end

    context "when the email is on a verified domain of the user's tenant but not on the UPN's" do
      let(:tenant_domains) { ["group-#{sfx}.test", "customer-#{sfx}.test"] }

      it 'links the account' do
        @request.env['omniauth.auth'] = ms_auth("someone@group-#{sfx}.test")
        allow_any_instance_of(User).to receive(:redirect_url_authenticated).and_return('https://app.example.com/?t')

        get :microsoft_graph, params: { app: 'identity-management' }

        expect(response).to redirect_to('https://app.example.com/?t')
        expect(victim.reload.uid).to eq(oid)
      end
    end
  end
end
