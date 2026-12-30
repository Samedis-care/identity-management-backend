# This controller handles a single users own data
# For the users of an App look at users_controller !
class Api::V1::App::UserController < Api::V1::JsonApiController
  include ApiTokenAccess

  API = :internal

  MODEL_BASE = User
  MODEL = User
  SERIALIZER = AppUserSerializer
  OVERVIEW_SERIALIZER = AppUserSerializer

  SWAGGER = {
    tag: 'Current User',
    name: 'Current User',
    header: 'Profile of the currently authenticated user'
  }.freeze

  undef_method :create
  undef_method :show

  # An API token's access token (Samedis-care/samedis-care-issues#3940) is no
  # User and gets this answer instead: the principal behind it, limited to the
  # token's tenant and candos. Devise does not accept it for the other actions
  # here, so they answer 401 (what else it may do: ApiTokenAccess).
  # One condition, never `only:` plus `if:`: skip_before_action skips when EITHER
  # holds, which would drop authentication and the OTP check for every person.
  skip_before_action :authenticate_user!, :authorize, if: :api_token_principal_request?
  before_action :render_api_token_principal, if: :api_token_principal_request?

  PERMIT_CREATE = [].freeze
  PERMIT_UPDATE = %i[
    app
    first_name
    last_name
    image
    image_b64
    gender
    email
    email_confirmation
    recovery_email
    mobile
    title
    short
    otp_enable
    otp_disable
  ].freeze

  def index
    show
  end

  def show
    render_serialized_record(
      record: record_show,
      meta: { app: record_show.app_context }
    )
  end

  def update
    begin
      user = record_update
      user.app_context = params[:app]
      if params_update_with_password[:password].present?
        user.update_with_password(params_update_with_password)
        # delete all but current token of this user
        Doorkeeper::AccessToken.where(resource_owner_id: user.id, :token.ne => bearer_token).delete_all
      else
        user.attributes=params_update
        user.save
      end
      check_for_errors(user) || return
      success = true
      error = nil
    rescue => e
      success = false
      error = e.message
    end
    render_serialized_record(
      record: user,
      success:,
      error:,
      meta: { app: user.app_context }
    )
  end

  private

  def api_token_principal_request?
    action_name.eql?('index') && api_token_access_token.present?
  end

  # Rejects as soon as the key is revoked or expired, even while the access
  # token issued for it would still be valid.
  def render_api_token_principal
    return render_api_token_invalid unless current_api_token

    current_api_token.touch_last_used!
    render_serialized_record(record: current_api_token, use_serializer: ApiTokenPrincipalSerializer,
                             meta: { app: current_api_token.app })
  end

  def record_update
    current_user.app_context = current_app if current_user.app_context.blank?
    current_user
  end

  def record_show
    record_update
  end

  def record_destroy
    record_update
  end

  def records_destroy
    [record_update]
  end

  def cando
    CANDO.merge({
      all: %w(public) # no CANDO required to edit own user info
    })
  end

  def params_update_with_password
    params.fetch(:data, {}).permit *(self.class::PERMIT_UPDATE + [:current_password, :password, :password_confirmation])
  end

end
