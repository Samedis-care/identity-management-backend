class Api::V1::Devise::OmniauthCallbacksController < ::Devise::OmniauthCallbacksController

  include SetLocale
  include BaseControllerMethods

  before_action :set_locale

  rescue_from CustomAuthProvider::UntrustedEmailError, with: :oauth_error
  rescue_from CustomAuthProvider::FailedAuthError, with: :oauth_error

  # for CustomAuthProvider this sets the standard failure_message
  def oauth_error(e)
    request.env['omniauth.error.strategy'] = params[:provider]
    request.env['omniauth.error.type'] = e.message

    failure
  end

  def do_oauth
    unless user.errors.empty?
      # not generic_error: Sentry.capture_exception raises ArgumentError for an ActiveModel::Errors,
      # and a rejected sign-up (e.g. blacklisted email domain) is an expected outcome, not an exception
      Rails.logger.info("OAuth sign-in rejected: #{user.errors.full_messages.join(', ')}")
      login_url = URI.parse(User.redirect_url_login(user.app_context, invite_token: user.invite_token) % { HOST: user.host })
      q = Hash[URI.decode_www_form(login_url.query || '')].merge({
        error: 'oauth_incomplete',
        message: (user.errors.attribute_names - [:password]).join(',')
      })
      # the login page shows failure_message in a dialog, so the user learns why
      shown = user.errors.reject { |e| e.attribute == :password }.map(&:full_message)
      q[:failure_message] = shown.join(' ') if shown.any?
      login_url.query = URI.encode_www_form(q)
      redirect_to login_url.to_s, allow_other_host: true and return
    end

    token = Doorkeeper::AccessToken.create(
      use_refresh_token: true,
      resource_owner_id: user.id,
      expires_in: Doorkeeper.configuration.access_token_expires_in,
      scopes: 'api',
      im_otp_required: false,
      im_app: user.app_context,
      im_ip: request.remote_ip.to_s.to_utf8.presence,
      im_navigator: request.user_agent.to_s.to_utf8.presence,
      im_sso_provider: @custom_auth_provider&.domain
    )

    url_values = {
      HOST: user.host,
      REDIRECT_PATH: user.redirect_path,
      APP: user.app_context,
      TOKEN: token.token,
      REFRESH_TOKEN: token.refresh_token,
      TOKEN_EXPIRE: token.expires_in.seconds.from_now.to_i * 1000,
      INVITE_TOKEN: user.invite_token
    }
    # if an invite token is supplied this will be personalized with the user_id
    user.claim_invite_token!(user.invite_token)
    user.auto_accept_invites!
    redirect_to Addressable::URI.parse(user.redirect_url_authenticated(url_values)).to_s, allow_other_host: true
  end

  def google_oauth2
    do_oauth
  end

  def microsoft_graph
    do_oauth
  end

  def apple
    do_oauth
  end

  def dynamic_provider_authorize
    _domain = params[:provider]
    provider = CustomAuthProvider.for_domain(_domain)

    state = params[:state]
    if !state && params[:app]
      state = { app: current_app_actor.name, redirect_host: current_app_actor.config.url }.to_json
    end
    state = authorize_state_hash(state)
    # A bare link without state or app cannot start a login: it names no app to return to.
    # Link previews of chat and mail clients fetch such links; send them to the login page.
    unless state
      Rails.logger.info("SSO authorize for #{_domain} without a usable state or app, redirecting to login")
      redirect_to User.redirect_url_login('identity-management'), allow_other_host: true and return
    end

    # Embed a random nonce in the state for CSRF protection — verified in the callback.
    nonce = SecureRandom.hex(16)
    session[:oauth_state_nonce] = nonce
    state = state.merge(locale: I18n.locale, nonce:).to_json

    code_verifier = provider.create_code_verifier!
    cookies[:code_verifier] = {
      value: code_verifier,
      expires: 3.minutes,
      httponly: true,
      secure: Rails.env.production?,
      same_site: :lax
    }

    redirect_to provider.passthru_uri(code_verifier:, state:, login_hint: params[:login_hint]), allow_other_host: true
  end

  def dynamic_provider_callback
    expected_nonce = session.delete(:oauth_state_nonce)
    unless expected_nonce.present? && state[:nonce] == expected_nonce
      raise CustomAuthProvider::FailedAuthError, 'Invalid OAuth state — possible CSRF attempt'
    end

    code = params[:code]
    provider = CustomAuthProvider.enabled.find_by(domain: params[:provider])
    user_info = provider.access_token(code, code_verifier: cookies[:code_verifier])
    request.env['omniauth.auth'] = provider.auth(user_info)
    # remembered on the token, so its logout can end the IdP session too
    @custom_auth_provider = provider

    do_oauth
  end

  # post_logout_redirect_uri of CustomAuthProvider#logout_url: the IdP returns
  # here after RP-initiated logout. The only input taken from state is the app
  # name, which must be a known app; the target is that app's login page from
  # the app config, so this is no open redirect.
  def dynamic_provider_logged_out
    app = current_app
    app = 'identity-management' unless User.per_app_settings[app.to_sym]

    redirect_to User.redirect_url_login(app), allow_other_host: true
  end

  def user
    @user ||= begin
      email_trusted = SocialEmailTrust.omniauth?(auth, custom_auth_provider: @custom_auth_provider)
      _user = User.from_omniauth(auth, email_trusted:)
      _user.app_context = current_app
      _user.invite_token = invite_token
      _user.redirect_path = _user.redirect_host = state[:redirect_host] || params[:redirect_host]
      _user
    end
  end

  def current_app
    (state[:app] || params[:app]).to_s.gsub(/\./, '-').to_slug
  end

  def oauth_params
    request.env['omniauth.params']
  end

  def auth
    request.env['omniauth.auth']
  end

  def state
    @state ||= (authorize_state_hash(params[:state]) || {}).with_indifferent_access
  end

  def invite_token
    state[:invite_token]
  end

  def set_locale
    I18n.locale = state[:locale].presence || super
  end

  def failure
    redirect_to after_omniauth_failure_path_for, allow_other_host: true
  end

  protected

  def after_omniauth_failure_path_for(_scope = nil)
    _uri = URI.parse(User.redirect_url_login(current_app, invite_token: invite_token || ''))
    _uri.query = { failure_message:, redirect_host: state[:redirect_host] }.to_query
    _uri.to_s
  end

  private

  # the state JSON object, or nil if it is missing, no valid JSON or not an object;
  # a nested query parameter (state[x]=1) arrives as a hash, not a string
  def authorize_state_hash(json)
    parsed = JSON.parse(json) if json.is_a?(String)
    parsed if parsed.is_a?(Hash)
  rescue JSON::ParserError
    nil
  end

end
