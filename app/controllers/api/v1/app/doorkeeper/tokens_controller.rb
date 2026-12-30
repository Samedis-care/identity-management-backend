# OpenAPI spec: spec/openapi/public/paths/api/v1/app/doorkeeper/tokens.yaml
class Api::V1::App::Doorkeeper::TokensController < Doorkeeper::TokensController
  include AbstractController::Callbacks
  include JsonApi
  include SetLocale
  include BaseControllerMethods

  MODEL_BASE = User
  SERIALIZER = OVERVIEW_SERIALIZER = AppUserSerializer

  SWAGGER = {
    tag: 'Access Tokens'
  }.freeze

  # Exchanges an ApiToken key for a short-lived access token
  # (Samedis-care/samedis-care-issues#3940). Not a Doorkeeper grant flow on
  # purpose: grant_flows in config/initializers/doorkeeper.rb is global and stays
  # password + refresh_token, so nothing in Doorkeeper itself knows this grant.
  API_KEY_GRANT = 'api_key'.freeze

  before_action :set_locale

  rescue_from Oauth::InvalidGrantWithReason do |e|
    render_jsonapi_error(I18n.t("auth.error.#{e.reason}"), 'account_locked', 401)
  end

  def create
    grant_type = params[:grant_type].to_s.strip.downcase
    return create_from_api_key if grant_type.eql?(API_KEY_GRANT)

    if Doorkeeper.configuration.token_grant_types.exclude?(grant_type)
      render_jsonapi_error(I18n.t('auth.error.grant_type_invalid'), 'grant_type_invalid', 400) and return
    end

    # `authorize_response` is using
    # `resource_owner_from_credentials`proc from config/initializers/doorkeeper.rb
    response = authorize_response

    _im_otp_provided = grant_type.eql?('refresh_token')
    _im_sso_provider = nil
    # revoke used refresh_token
    if grant_type.eql?('refresh_token') && params[:refresh_token].present?
      # .present? guard: find_by(refresh_token: nil) matches ANY document missing the
      # field, which invalidate_previous_token's still-live branch now produces as a
      # matter of course (unset, not a random value -- see below) -- so a request
      # with grant_type=refresh_token and no refresh_token param would otherwise land
      # on an arbitrary unrelated token and invalidate/revoke it (PR #293 review).
      _previous_token = Doorkeeper::AccessToken.find_by(refresh_token: params[:refresh_token])
      if _previous_token
        _im_otp_provided = !!_previous_token.im_otp_provided
        # a refreshed SSO session is still an SSO session: its logout must end the IdP session too
        _im_sso_provider = _previous_token.im_sso_provider
        invalidate_previous_token(_previous_token)
      end
    end

    if response.is_a? Doorkeeper::OAuth::ErrorResponse
      render_jsonapi_error(I18n.t('auth.error.login_incorrect'), 'login_incorrect', 401) and return
    elsif response.is_a? Doorkeeper::OAuth::InvalidRequestResponse
      render_jsonapi_error(I18n.t('auth.error.invalid_request'), 'invalid_request', 400) and return
    else
      headers.merge! response.headers
      _token_attrs = {
        im_app: params[:app],
        im_ip: request.remote_ip.to_s.to_utf8.presence,
        im_navigator: request.user_agent.to_s.to_utf8.presence,
        im_otp_provided: _im_otp_provided,
        im_sso_provider: _im_sso_provider,
        expires_in: Doorkeeper.configuration.access_token_expires_in
      }
      response.token.update_attributes(**_token_attrs)

      # where().first, not find: find raises DocumentNotFound for an inactive or
      # deleted user instead of returning nil, which made the 401 branch below dead.
      user = User.login_allowed.where(id: response.token.resource_owner_id).first
      if user.nil? # handle inactive or deleted
        reject_grant(response.token, I18n.t('auth.error.login_incorrect'), 'login_incorrect', 401)
        return
      end

      unless user.confirmed? # require user to be confirmed
        reject_grant(response.token, I18n.t('devise.user.unverified'), 'user_unverified', 403)
        return
      end

      app_context = current_app(response.token)
      unless User.per_app_settings[app_context.to_sym] # check app settings
        reject_grant(response.token, I18n.t('errors.invalid_app'), 'invalid_app', 400)
        return
      end

      user.update_tracked_fields!(request)

      # ensure minimum access to the app the user just logged in
      # by adding them to the app users
      current_app_actor.container_users.map_into! user

      # if user redirect_host matches the whitelist
      # the url from params will later be used for redirect_url_authenticated
      # redirect_path will be added to frontend url to return to initially
      # requested url before login
      user.redirect_host = params[:redirect_host]
      user.redirect_path = params[:redirect_host] || params[:redirect_path]

      if params[:invite_token].present?
        invite = Invite.unclaimed.where(token: params[:invite_token]).first
        if invite&.target_url
          user.redirect_host = invite.target_url
          user.redirect_path = invite.target_url
        end
      end

      user.app_context = app_context
      url_values = {
        HOST: user.host,
        REDIRECT_PATH: user.redirect_path,
        APP: user.app_context,
        REMEMBER_ME: params[:remember_me].to_s.eql?('true'),
        TOKEN: response.token.token,
        REFRESH_TOKEN: response.token.refresh_token,
        TOKEN_EXPIRE: response.token.expires_in.seconds.from_now.to_i * 1000,
        INVITE_TOKEN: params[:invite_token].to_s
      }
      opts = {
        meta: {
          msg: { success: true },
          token: response.token.token,
          refresh_token: response.token.refresh_token,
          expires_in: response.token.expires_in,
          redirect_url: user.redirect_url_authenticated(url_values),
          app: user.app_context
        }
      }
      # if an invite token is supplied this will be personalized with the user_id
      user.claim_invite_token!(params[:invite_token])
      opts[:meta][:check_acceptances] = user.check_acceptances

      unless params[:invite_token].blank? # pass on token to target app
        opts[:meta][:invite_token] = params[:invite_token]
      end

      render json: AppUserSerializer.new(user, opts).serializable_hash.merge(
        token_type: 'Bearer',
        access_token: opts.dig(:meta, :token),
        refresh_token: opts.dig(:meta, :refresh_token),
        expires_in: opts.dig(:meta, :expires_in)
      )
    end
  end

  private

  # The access token is issued for at most ApiToken::ACCESS_TOKEN_LIFETIME and
  # without a refresh token, so it cannot be renewed here or turned into a
  # 30-day session. Unlike the password grant it never touches a User: the
  # token has no resource owner, and only GET /api/v1/:app/user accepts it.
  def create_from_api_key
    api_token = ApiToken.find_by_key(params[:api_key])
    unless api_token&.usable? && api_token.app.eql?(current_app)
      render_jsonapi_error(I18n.t('auth.error.api_key_invalid'), 'api_key_invalid', 401) and return
    end

    ip = request.remote_ip.to_s.to_utf8.presence
    navigator = request.user_agent.to_s.to_utf8.presence
    access_token = api_token.issue_access_token!(ip:, navigator:)
    api_token.touch_last_used!
    AccountActivity.log_api_token!(api_token, AccountActivity::EVENT_API_TOKEN_USED, access_token:, ip:, navigator:)

    render json: {
      token_type: 'Bearer',
      access_token: access_token.token,
      expires_in: access_token.expires_in,
      token_context: TokenContext.for_api_token(api_token),
      meta: { token: access_token.token, expires_in: access_token.expires_in, app: api_token.app }
    }
  end

  # `authorize_response` has already persisted the token (and #create promoted it to
  # the full lifetime) by the time these rejection checks run. Revoke it before
  # answering with the error, otherwise every rejected attempt leaves a live
  # 30-day token behind that User#active_logins lists as an active session
  # (Samedis-care/samedis-care-issues#2850). Revoking hands it to the 7-day
  # revoked_at TTL index (app/models/concerns/doorkeeper/access_token.rb).
  def reject_grant(token, message, code, status)
    token.revoke
    render_jsonapi_error(message, code, status)
  end

  # A refresh grant always invalidates the refresh_token it consumed, but the
  # previous token document itself gets one of two treatments depending on whether
  # its access token is already dead:
  #
  # - Still within its own expires_in: unset refresh_token (remove the field, not a
  #   fresh random value, and not a plain nil assignment either -- Mongoid persists
  #   a nil assignment as an explicit stored null, and the sparse unique index on
  #   refresh_token only skips documents where the field is MISSING, not ones storing
  #   null, so a second nil-assigned document raises a duplicate-key error; #unset
  #   performs an atomic $unset instead, which the sparse index does skip) and
  #   otherwise leave the document alone. This is what keeps the just-superseded
  #   bearer token usable until it naturally expires, instead of revoking it outright
  #   -- and once it does age out, an expired document with no refresh_token field is
  #   unambiguously a dead rotated record, distinct from a genuinely live
  #   remembered-account session (which still holds one: Mongo's {field: nil} query
  #   matches missing-or-null either way, so this stays queryable the same way), so a
  #   future sweeper has something to key off going forward.
  # - Already expired (soft-killed by logout, or simply aged out): there is nothing
  #   left to keep alive, so revoke it outright. Before this, rotating an
  #   already-dead token's refresh_token left it revoked_at: nil forever -- every
  #   remembered-account login (identity-management-frontend's AccountSelection.tsx,
  #   grant_type=refresh_token after logout) permanently added one unrevoked,
  #   unusable oauth_access_tokens document with no cleanup path
  #   (Samedis-care/samedis-care-issues#2845). Revoking hands it to the existing
  #   7-day revoked_at TTL index (app/models/concerns/doorkeeper/access_token.rb)
  #   instead.
  def invalidate_previous_token(previous_token)
    if previous_token.expired?
      previous_token.revoke
    else
      previous_token.unset(:refresh_token)
    end
  end

end
