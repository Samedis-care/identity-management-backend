class AppUserSerializer
  include JSONAPI::Serializer

  set_type :user

  attribute(:id) do |record|
    record.id.to_s
  end
  attribute(:actor_id) do |record|
    record.actor_id.to_s
  end

  attributes(
   :active,
   :email,
   :unconfirmed_email,
   :recovery_email,
   :unconfirmed_recovery_email,
   :first_name,
   :last_name,
   :gender,
   :locale,
   :short,
   :title,
   :mobile
  )

  attribute :recovered_account do |record|
    !!record.recovered_account
  end

  attribute :image do |user|
    {
      large: user.try(:image_url, :large),
      medium: user.try(:image_url, :medium),
      small: user.try(:image_url, :small)
    }
  end

  # the original upload, not the resized versions above
  attribute :image_size do |user|
    user.try(:image)&.size
  end

  # Global candos regardless of tenant.
  # To control things outside of a specific tenant context.
  # Filtered to only supply candos for current app_context
  attribute :candos do |user, params|
    user.global_candos params[:current_app_actor]
  end

  # Filtered to only supply candos for current app_context
  attribute :tenants do |user, params|
    _app = params[:current_app_actor]
    next unless _app

    tenants = user.tenants
    tenants.each do |tenant|
      candos = tenant.symbolize_keys[:candos] || []
      tenant[:candos] = candos.select { |c| c.start_with?("#{_app.name}/") }
    end
    tenants
  end

  attribute :recent_invite_tokens do |user, params|
    _app = params[:current_app_actor]
    user.recent_invites.where(app: _app.name).pluck(:token).collect &:to_s if _app.present?
  end

  attribute :otp_enabled do |user|
    !!user.otp_enabled?
  end

  attribute :otp_provided do |user, params|
    if user.id.eql? params[:current_user]&.id
      nil
    else
      !!params[:current_token]&.im_otp_provided?
    end
  end

  # Who the token stands for (TokenContext). Always a person here: an API
  # token's /user answer comes from ApiTokenPrincipalSerializer.
  attribute :token_context do
    TokenContext.for_user
  end

  attribute :otp_provisioning_qr_code do |user, params|
    if user.otp_enable.present? && user.otp_secret_key.present?
      RQRCode::QRCode.new(user.get_provisioning_uri, level: :l).as_svg(
        color: "000",
        use_path: true,
        viewbox: true,
        # svg_attributes: {
        #   #style: "width:20mm; height:20mm"
        # }
      )
    end
  end

  attribute :otp_secret_key do |user, params|
    if user.otp_enable.present?
      user.otp_secret_key
    end
  end

  attribute :otp_backup_codes do |user, params|
    if user.otp_enable.present?
      user.otp_backup_codes || []
    end
  end

  class Schema < JsonApi::Schema

    def schema_record
      Proc.new {
        string :id, description: 'unique record id'
        string :type, default: 'app_user', description: 'defines the class of the data'

        object :attributes, description: 'the main attributes of this record' do
          string :id, description: 'unique record id (of mapping)'
          string :actor_id, description: 'unique id of the users account'
          boolean :active, description: 'if set false the login will be disabled'
          string :email, description: 'the e-mail address'
          string :unconfirmed_email, description: 'holds the new email address until it is confirmed'
          string :recovery_email, description: 'a secondary email that can be used to recover an account if access to the main email is lost'
          string :unconfirmed_recovery_email, description: 'holds the chosen recovery email address until it is confirmed'
          boolean :recovered_account, description: 'if true this account was recovered and the main email should be changed'
          string :first_name, description: 'first name'
          string :last_name, description: 'last name'
          string :short, description: 'User short sign'
          string :title, description: 'User title'
          number :gender, enum: [0, 1, 2], description: <<~EOF
            Gender identifier
            * 0 - Unspecified
            * 1 - Male
            * 2 - Female
          EOF
          string :mobile, description: 'mobile number'
          string :locale, description: 'language code'
          string :password, write_only: true, description: 'the new password'
          string :password_confirmation, write_only: true, description: 'the new password (confirmation)'
          string :image_b64, write_only: true, description: 'BASE64 encoded image (JPEG or PNG) to be used as the user`s avatar'
          object :image, description: 'image in different sizes' do
            string :large
            string :medium
            string :small
          end
          integer :image_size, read_only: true, nullable: true,
                               description: 'size of the uploaded image in bytes (the original, ' \
                                            'not the resized versions)'
          array :candos, description: 'global candos the user has, filtered to the current app context' do
            items type: :string
          end
          array :tenants do
            items type: :object do
              array :candos do
                items type: :string
              end
              integer :image_size, nullable: true,
                                   description: 'size of the tenant image in bytes (the original, ' \
                                                'not the resized versions)'
            end
          end
          array :recent_invite_tokens, description: 'a list of recent invite tokens to pass to the authenticated remote app so the app can process these' do
            items type: :string
          end
          boolean :otp_enabled, description: 'if true the login needs to present an input for sending an OTP with the login'
          boolean :otp_provided, description: 'if otp_enabled this will be true if an OTP was provided to signal the login is complete'
          object :token_context, description: <<~EOF do
            Who the bearer token stands for. `kind` is `user` for a person's login and
            `api_token` for a tenant's API token. An API token's answer has the same
            attributes, but no email, no actor and no OTP, exactly one tenant (the
            token's) with the token's candos, and `expires_at` of the key.
          EOF
            string :kind, enum: TokenContext::KINDS, description: 'kind of principal behind the token'
            string :tenant_id, nullable: true, description: 'the only tenant an API token acts in; null for a person'
            object :origin, nullable: true, description: 'what issued the token; null for a person`s login' do
              string :type, description: 'e.g. api_token'
              string :id, description: 'id of the API token'
            end
          end
          string :expires_at, format: 'date-time', nullable: true,
                              description: 'only for an API token: when its key expires'
          string :otp_provisioning_qr_code, description: 'only when enabling OTP/MFA this will show an SVG image with a QR code to scan from an authenticator app'
          string :otp_secret_key, description: 'only when enabling OTP/MFA this will show the secret key to set up an authenticator app'
          array :otp_backup_codes, description: 'only after enabling OTP/MFA this will once show backup codes' do
            items type: :string
          end
        end
      }
    end

  end
end
