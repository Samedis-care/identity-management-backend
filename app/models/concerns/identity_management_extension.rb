# Add custom stuff to the Token class (oauth_access_tokens collection in mongodb)
# included to Doorkeeper::AccessToken within config/initializers/devise.rb
# fields will be set in TokensController and OmniauthCallbacksController
module IdentityManagementExtension
  extend ActiveSupport::Concern

  included do
    class OtpTooManyTries < StandardError
      def message
        I18n.t('auth.error.otp_too_many_tries')
      end
    end

    include Mongoid::Persistable::Incrementable

    # token will be revoked after this many wrong OTPs
    OTP_MAX_TRIES = 3
    # Allow some seconds of drift (accepts shortly expired code) to compensate server clock drift
    OTP_DRIFT = 60

    field :im_app, type: String
    field :im_ip, type: String
    field :im_navigator, type: String
    field :im_location, type: String
    field :im_device, type: String
    # CustomAuthProvider#domain of the SSO login that created this session, nil
    # for any other login. Per token, not per user: revoking a password session of
    # the same user must not end their IdP session (Samedis-care/samedis-care-issues#3666).
    field :im_sso_provider, type: String

    # What kind of principal this token stands for (TokenContext::KINDS); nil is
    # a person's login. An API token's access token has no resource owner and
    # points at its ApiToken instead (Samedis-care/samedis-care-issues#3940).
    field :im_token_kind, type: String
    field :im_api_token_id, type: String
    index({ im_api_token_id: 1 }, { sparse: true, name: "access_token_api_token" })

    field :im_otp_required, type: Mongoid::Boolean
    field :im_otp_provided, type: Mongoid::Boolean
    field :im_otp_tries, type: Integer, default: 0

    # Inverse of doorkeeper-mongodb's own `not_expired` scope, restricted to tokens
    # that were never hard-revoked: tokens whose own expiry window has closed. Used
    # by User#expired_logins so that pair stays a true partition of a user's
    # unrevoked tokens (#2422).
    #
    # expires_in is per-document, so the comparison needs $expr -- this mirrors the
    # expression in doorkeeper-mongodb's `not_expired` (mixins/mongoid/
    # access_token_mixin.rb) with the operator inverted. expires_in is in seconds
    # while $add treats a plain number added to a date as milliseconds, hence *1000.
    # A nil expires_in is excluded on purpose: Doorkeeper::Expirable#expired? treats
    # nil as "never expires", so such a token is active, not expired.
    scope :expired, -> {
      where(revoked_at: nil, :expires_in.ne => nil).where(
        '$expr' => {
          '$lte' => [
            { '$add' => ['$created_at', { '$multiply' => ['$expires_in', 1000] }] },
            Time.now.utc
          ]
        }
      )
    }

    before_create :fill_computed
    before_save :fill_computed

    before_save do
      # set boolean flag that requires checking if an otp
      # was provided for the token which is checked during JsonApiController#authorize
      # `user&.`: a token without a person (an API token's) has no OTP. It is
      # created with im_otp_required: false, so this only guards a bare save.
      if !self.im_otp_required.eql?(false) && self.user&.otp_enabled?
        self.im_otp_required = true

        # Api::V1::Doorkeeper::TokensController#revoke kills a token immediately for
        # the "soft" logout branch (token_type_hint: 'access_token') via
        # update_attributes(expires_in: -1). Once expires_in is non-positive the
        # token is dead and must STAY dead -- checking only "was expires_in changed
        # in THIS save" is not enough: Api::V1::App::Doorkeeper::TokensController#create
        # (the refresh_token grant) finds this same token by its still-live
        # refresh_token and calls invalidate_previous_token on it -- either #revoke
        # (also via save(validate: false), same as this callback chain) or unsetting
        # refresh_token (samedis-care-issues#2845), neither of which touches
        # expires_in, so expires_in_changed? is false and this branch would otherwise
        # revive a soft-killed token straight back to the full 30-day lifetime the
        # moment its surviving refresh token is next used, resurrecting exactly the
        # bug this fix exists to close (#2422).
        #
        # `nil` is not "dead" -- every real token-creation path sets expires_in
        # explicitly, but a bare create without it must still default to a real
        # lifetime rather than silently persisting nil, which Doorkeeper's
        # Expirable#expired? treats as "never expires" (strictly more permissive
        # than intended, not a safe fallback).
        if expires_in.nil? || expires_in.to_i.positive?
          self.expires_in = Doorkeeper.configuration.access_token_expires_in
        end
      else
        self.im_otp_required = false
      end
    end

    belongs_to :user, foreign_key: :resource_owner_id, optional: true

    after_save do
      # an API token's use is logged by ApiToken as its own event, without a user
      next if im_api_token_id.present?

      if im_ip_previously_changed? ||
         im_navigator_previously_changed? ||
         im_app_previously_changed?
        AccountActivity.where(token_id: id, user_id: resource_owner_id)
                       .first_or_create(created_at: created_at)
                       .update_attributes(
                         app: im_app,
                         ip: im_ip,
                         navigator: im_navigator,
                         updated_at: updated_at,
                         location: im_location,
                         device: im_device
                       )
      end
    end

    # helper for otp to check if this access token is valid
    # when the user has otp/mfa enabled
    def otp_satisfied?
      return true if im_otp_required.eql?(false)
      return true if im_otp_provided.eql?(true)

      false
    end

    def tries_left?
      im_otp_tries.to_i < OTP_MAX_TRIES
    end

    def authenticate_otp(otp)
      _success = self.user.authenticate_otp(otp.to_s, drift: OTP_DRIFT)
      if _success
        # set provided, reset tries, bump expiry to default
        self.update_attributes im_otp_provided: true, im_otp_tries: 0, expires_in: Doorkeeper.configuration.access_token_expires_in
      else
        # add counter to log failed attempts
        self.inc(im_otp_tries: 1)
        unless self.tries_left?
          self.revoke
          raise OtpTooManyTries
        end
      end
      _success
    end

    # compatability with ApplicationDocument for usage with JsonApiController
    # no effect unless needed
    def self.quickfilter(_, _opts=nil)
      criteria
    end
    def self.gridfilter(_)
      criteria
    end
    # real paging, not a no-op: the account-logins index returned every token of the user and ignored
    # page[limit] (Samedis-care/samedis-care-issues#3298)
    extend Paginating
    def self.sorting(_)
      criteria
    end
    def self.auto_includes(_, _opts=nil)
      criteria
    end
    def self.available
      criteria
    end

  end


  Geocoder.configure(
    ip_lookup: :geoip2,
    geoip2: {
      lib: 'maxminddb', #lib: 'hive_geoip2',
      file: File.join(Rails.root, 'GeoLite2-City.mmdb'),
      service: :city
    }
  )

  def fill_computed
    self.im_location ||= self.get_location
    self.im_device ||= self.get_device
  end

  def get_location
    return if im_ip.blank?
    res = Geocoder.search(self.im_ip) rescue nil
    loc = res.try(:first)
    return if loc.nil?
    loc.language = :de
    [loc.country, loc.city].compact.reject(&:blank?).collect(&:strip).compact.join(', ').strip rescue nil
  end

  def get_device
    return if im_navigator.blank?
    browser = Browser.new(im_navigator)
    platform_name = browser.platform.name
    platform_name = 'macOS' if platform_name.eql?('Macintosh')
    device_name =  browser.device.name
    device_name = platform_name if device_name.eql?('Unknown')
    "#{browser.name} #{device_name}".strip
  end

end
