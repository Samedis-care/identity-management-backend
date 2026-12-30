# The API token behind a request (Samedis-care/samedis-care-issues#3940).
#
# An API token's access token is no login: devise does not accept it
# (DeviseDoorkeeperUserTokensOnly), there is no current_user, and every action
# answers 401 unless its controller lets the token in here:
#
#   allow_api_token destroy: 'invitations.writer'
#
# Such an action then runs in the token's own tenant only, and only if the
# token's roles hold that cando. Everything in it that expects a person has to
# be handled by the controller (#api_token_request?).
module ApiTokenAccess
  extend ActiveSupport::Concern

  included do
    class_attribute :api_token_candos, instance_accessor: false, default: {}.freeze
  end

  class_methods do
    # Call it after `before_action :tenant_authorize`. One cando (without the
    # app) per action, checked instead of the requirements a person has to meet.
    def allow_api_token(**candos)
      self.api_token_candos = candos.freeze
      # `if:` alone, never with `only:`: skip_before_action skips when EITHER
      # holds, which would drop the login and OTP check for every person.
      skip_before_action :authenticate_user!, :tenant_authorize, if: :api_token_request?
      before_action :authorize_api_token, if: :api_token_request?
    end
  end

  private

  # An action open to API tokens, called with one.
  def api_token_request?
    self.class.api_token_candos.key?(action_name.to_sym) && api_token_access_token.present?
  end

  def api_token_access_token
    return @api_token_access_token if defined?(@api_token_access_token)

    token = bearer_token.present? ? Doorkeeper::AccessToken.by_token(bearer_token) : nil
    @api_token_access_token = token && TokenContext.kind_of(token).eql?(TokenContext::KIND_API_TOKEN) ? token : nil
  end

  # nil as soon as the key is revoked or expired, even while the access token
  # issued for it would still be valid, and under another app than the key's.
  def current_api_token
    return @current_api_token if defined?(@current_api_token)

    access_token = api_token_access_token
    api_token = ApiToken.where(_id: access_token.im_api_token_id).first if access_token&.accessible?
    # a route without :app takes the app of the access token
    app = params[:app].present? ? current_app : current_app(access_token)
    @current_api_token = api_token&.usable? && api_token.app.eql?(app) ? api_token : nil
  end

  def authorize_api_token
    return if performed?
    return render_api_token_invalid unless current_api_token

    cando = "#{current_api_token.app}/#{self.class.api_token_candos.fetch(action_name.to_sym)}"
    return render_jsonapi_unauthorized unless current_tenant && current_tenant[:candos].include?(cando)

    current_api_token.touch_last_used!
  end

  def render_api_token_invalid
    render_jsonapi_error(I18n.t('auth.error.token_invalid'), 'token_invalid', 401)
  end

  # For a person one of their memberships (JsonApiController), for an API token
  # its own tenant or nothing.
  def current_tenant
    return super unless api_token_request?
    return unless current_api_token && params[:tenant_id].to_s.eql?(current_api_token.tenant_id.to_s)

    @current_tenant ||= { id: current_api_token.tenant_id.to_s, candos: current_api_token.candos }
  end
end
