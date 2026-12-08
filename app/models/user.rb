class User < ApplicationDocument

  include Mongoid::Document
  include Mongoid::Timestamps
  include Mongoid::Search

  include WithBlameNoIndex

  include Confirmable::RecoveryEmail

  Shrine.plugin :mongoid
  include ImageUploader::Attachment.new(:image)

  MAX_TENANTS = 5000

  QUICKFILTER_COLUMNS = [:email, :first_name, :last_name]
  search_in *QUICKFILTER_COLUMNS

  strip_attributes collapse_spaces: true

  # enable active_model_otp
  include ActiveModel::OneTimePassword
  has_one_time_password one_time_backup_codes: true
  # virtual attributes that trigger the actual enable/disable after
  # the action is confirmed with an otp
  #attr_accessor :otp_enable, :otp_disable
  # custom override for more complex backup codes
  def otp_regenerate_backup_codes
    otp = ROTP::OTP.new(otp_column)
    backup_codes = Array.new(self.class.otp_backup_codes_count) do
      SecureRandom.hex[0...2].upcase + otp.generate_otp((SecureRandom.random_number(9e5) + 1e5).to_i).to_s
    end

    public_send("#{self.class.otp_backup_codes_column_name}=", backup_codes)
  end
  # helper methods, use only after the action is veriefied with a valid otp
  def otp_enable=(otp)
    return @otp_enable = nil if self.otp_enabled?
    self.otp_secret_key ||= User.otp_random_secret
    self.otp_backup_codes ||= self.otp_regenerate_backup_codes
    if otp.present? && self.authenticate_otp(otp)
      self.otp_enable!
      @otp_enable = nil
    else
      @otp_enable = otp
    end
  end
  def otp_enable
    @otp_enable
  end
  def otp_disable
    @otp_disable
  end
  def otp_disable=(otp)
    self.otp_disable! if otp.present? && self.otp_secret_key.present? && self.otp_enabled? && self.authenticate_otp(otp)
    @otp_disable = otp
  end

  def otp_enable!
    self.otp_secret_key ||= User.otp_random_secret
    unless self.otp_backup_codes.present? && self.otp_backup_codes.any?
      self.otp_regenerate_backup_codes
    end
    self.attributes = { otp_secret_key: self.otp_secret_key, otp_enabled: true, otp_backup_codes: self.otp_backup_codes }
    self.save validate: false
  end
  def otp_disable!
    self.attributes = { otp_secret_key: nil, otp_enabled: false, otp_backup_codes: nil }
    self.save validate: false
  end
  def get_provisioning_uri
    _app_context = self.app_context
    _app_context = 'identity-management' if _app_context.blank?
    provisioning_uri nil, issuer: _app_context
  end

  belongs_to :actor, class_name: 'Actors::User', inverse_of: :user, optional: true, autosave: true, dependent: :destroy
  belongs_to :supervisor_actor, :class_name => 'Actor', optional: true
  belongs_to :stand_in_actor, :class_name => 'Actor', optional: true
  has_many :account_activities,
    order: :created_at.desc,
    foreign_key: :user_id,
    class_name: AccountActivity, dependent: :delete_all

  field :email, type: String
  alias_attribute :username, :email
  field :email_change, type: String
  field :active, type: Boolean, default: true
  field :deleted, type: Boolean, default: false
  field :pwd_reset_uid, type: String
  field :first_login_at, type: DateTime
  field :last_login_at, type: DateTime
  field :invalid_at, type: DateTime
  field :first_name, type: String
  field :last_name, type: String
  field :gender, type: Integer
  field :locale, type: String
  field :title, type: String
  field :short, type: String
  field :quickfilter, type: Array
  field :image_data, type: Hash # for shrine attachment
  field :mobile, type: String

  # { 123teant_id: [abc123, cfg1234], 456tenant: [tet12732] }
  field :tenant_access_group_ids, type: Hash
  field :tenants_cached, type: Array
  field :tenants_cached_at, type: Time
  field :tenant_candos_cached
  field :tenant_candos_cached_at, type: Time

  # Auth Fields
  field :encrypted_password, type: String, default: ""
  ## Recoverable
  field :reset_password_token, type: String
  field :reset_password_sent_at, type: Time
  ## Rememberable
  field :remember_created_at, type: Time
  ## Trackable
  field :sign_in_count, type: Integer, default: 0
  field :current_sign_in_at, type: Time
  field :last_sign_in_at, type: Time
  field :current_sign_in_ip, type: String
  field :last_sign_in_ip, type: String

  ## Confirmable
  field :confirmation_token, type: String
  field :confirmed_at, type: Time
  field :confirmation_sent_at, type: Time
  field :unconfirmed_email, type: String # Only if using reconfirmable
  # oauth
  field :provider, type: String
  field :uid, type: String
  field :token, type: String
  field :expires_at, type: Integer
  field :expires, type: Boolean
  field :refresh_token, type: String

  # otp / mfa
  field :otp_enabled, type: Boolean, default: false
  field :otp_secret_key, type: String
  field :otp_backup_codes, type: Array

  field :content_acceptance, type: Hash

  # protect critical records
  field :write_protected, type: Boolean, default: false
  field :system, type: Boolean, default: false

  ## Lockable
  field :failed_attempts, type: Integer, default: 0
  field :unlock_token,    type: String
  field :locked_at,       type: Time

  index(
    { unlock_token: 1 },
    {
      name: 'user_unlock_tokens',
      unique: true,
      partial_filter_expression: { unlock_token: { '$type': 'string' } }
    }
  )
  index({ actor_id: 1, deleted: 1 }, { sparse: true, unique: true, name: 'user_actors' })
  index({ email: 1 }, { sparse: true, unique: true, name: 'user_emails' })
  index({ deleted: 1, active: 1, invalid_at: 1 }, { sparse: false })

  # Include default devise modules. Others available are:
  # :confirmable, :lockable, :timeoutable, :trackable and :omniauthable
  devise :database_authenticatable, :registerable, :confirmable,
         :recoverable, :rememberable, :trackable, :validatable, :lockable

  # Errors that Devise adds itself, so they can't get full_sentence: true, but whose messages are
  # full sentences: validatable's email :blank and :taken (our own presence and uniqueness
  # validations add the same) and confirmable's :already_confirmed. Not :invalid: Devise's format
  # validation answers "is invalid". See config/initializers/active_model_error_format.rb.
  FULL_SENTENCE_ERRORS = { email: %i[blank taken already_confirmed] }.freeze

  devise :omniauthable, :omniauth_providers => [:google_oauth2, :microsoft_graph, :apple]

  # Set DoorKeeper for Devise
  devise :doorkeeper
  # include SentientUser

  # Validations
  validates :email, :first_name, :last_name, presence: true
  validates_confirmation_of :email, message: Proc.new { I18n.t("errors.email.confirmation") }, on: :create

  validates :email, format: {
    with: URI::MailTo::EMAIL_REGEXP,
    message: Proc.new { I18n.t('mongoid.errors.models.user.attributes.email.syntax') },
    full_sentence: true
  }, unless: :deleted?

  validates :email, uniqueness: {
    conditions: -> { all.available },
    message: Proc.new { I18n.t('mongoid.errors.models.user.attributes.email.uniqueness') },
    unless: :deleted?
  }
  validates_confirmation_of :email, message: -> { I18n.t('errors.email.confirmation') }, on: :create

  # Runs when the address is set or changed, not on every save: an account already registered
  # on a listed domain stays editable as long as it keeps its address, but nobody can create
  # an account on, or move an existing one onto, a listed domain
  # (Samedis-care/samedis-care-issues#2572). `email` is writable through PUT /user and the
  # admin/tenant-admin user controllers; a reconfirmable change sets it before validation.
  validate :email_blacklisted, if: :email_changed?

  # Minimum length matches identity-management-frontend's CreateAccount.tsx (minPwLen = 8).
  validates :password, presence: true,
            length: { in: 8..1024,
              message: -> { I18n.t('mongoid.errors.models.user.attributes.password.too_short') }
            },
            confirmation: { case_sensitive: true }, on: :create, unless: :set_password
  validates :password_confirmation, presence: { full_sentence: true },
                                    if: -> { password.present? }, unless: :set_password

  # Server-side password strength check — see issue #2425 (Samedis-care/samedis-care-issues):
  # the frontend's CreateAccount.tsx rejects weak passwords via zxcvbn (score >= 2 on a 0-4
  # scale), but nothing enforced that on the API, so POST /register accepted e.g. "12345678"
  # directly. This mirrors the same zxcvbn score threshold and applies to every path that can
  # set a password — registration, self-service change, reset-by-token, AND admin/tenant-admin
  # set_password (deliberate choice, see issue discussion — no "trusted admin" exemption).
  #
  # Deliberately NOT gated by `unless: :set_password` like the validations above: that bypass
  # is also used by (a) the unconfirmed-account re-registration flow (User.new_with_session in
  # config/initializers/devise.rb), reachable through the same public /register endpoint the
  # pentest exploited, and (b) the admin/tenant-admin "set another user's password" controllers
  # — both need the check. `set_password=` below defers its actual persist to before_save
  # rather than writing eagerly, specifically so this validation always sees (and blocks on)
  # the record's FINAL attribute state before anything is written — see the comment on
  # `set_password=` for why that matters. `skip_password_strength_validation` is the ONLY
  # bypass, and it is never a permitted controller param — set exclusively by
  # User.global_admin's fixed system bootstrap password.
  MIN_PASSWORD_STRENGTH_SCORE = 2

  validate :validate_password_strength,
           if: -> { password.present? },
           unless: :skip_password_strength_validation

  # @param password [String]
  # @param user_inputs [Array<String>] words biased against (email, name, ...) — mirrors
  #   identity-management-frontend's CreateAccount.tsx `userInputs` list
  # @return [Boolean] true if the password's zxcvbn score meets MIN_PASSWORD_STRENGTH_SCORE
  def self.password_strong_enough?(password, user_inputs: [])
    return false if password.blank?

    Zxcvbn.test(password, user_inputs).score >= MIN_PASSWORD_STRENGTH_SCORE
  rescue Zxcvbn::PasswordTooLong
    # Already covered by the dedicated length validation above — don't double-report here.
    true
  end

  # Relations
  has_many :oauth_tokens, class_name: 'Doorkeeper::AccessToken', foreign_key: 'resource_owner_id', dependent: :destroy

  def self.gridfilter_fields
    %i(id actor_id locale email gender title first_name last_name created_at)
  end

  def self.email(address)
    where(email: address).first
  end

  def self.of_tenant_id(tenant_id)
    where(:actor_id.in => Actor.tenants.find(tenant_id).descendants.mappings.available.pluck(:map_actor_id))
  end

  def self.from_omniauth(auth)
    # Either create a User record or update it based on the provider (Google) and the UID
    user = login_allowed.where(email: auth.info.email&.downcase).first_or_initialize
    user.attributes = {
      provider: auth.provider,
      uid: auth.uid,
      token: auth.credentials.token,
      expires: auth.credentials.expires,
      expires_at: auth.credentials.expires_at,
      refresh_token: auth.credentials.refresh_token
    }
    user.locale ||= auth.info.locale
    user.first_name ||= (auth.info.first_name || auth.info.name || auth.info.screen_name || auth.info.email)
    user.last_name ||= (auth.info.last_name || auth.info.name || auth.info.email)
    if user.encrypted_password.blank?
      _password = SecureRandom.uuid[0, 18]
      user.password = _password
      user.password_confirmation = _password
      user.set_password = _password
    end
    user.confirmed_at ||= Time.now
    # not save!: both callers (OmniauthCallbacksController#do_oauth, SocialAuthController#create)
    # turn user.errors into a login redirect / 422, e.g. for a blacklisted email domain
    user.save
    user
  end

  def friendlyname
    "#{last_name}, #{first_name}"
  end

  def name
    "#{first_name} #{last_name}"
  end

  before_save :image_derivatives, if: -> { image && image_changed? }
  def image_derivatives
    image_derivatives!
  end

  before_create do |u|
    if u.actor.nil?
      u.actor = Actors::User.create!(
        parent: Actor.user_container,
        name: u.email,
        user: u,
        short_name: u.get_short_name,
        full_name: u.get_full_name,
        title: u.get_short_name
      )
    end
  end

  after_create :app_defaults!

  attr_accessor :access_group_ids_changed
  before_save :do_before_save

  def do_before_save
    record = self
    if record.write_protected && record.write_protected_was
      errors.add :write_protected, :protected
      throw(:abort)
    end
    if record.system && record.deleted
      errors.add :system, :protected
      throw(:abort)
    end
    if record.deleted_changed? && record.deleted?
      # revoke all current tokens
      record.oauth_tokens.where(revoked_at: nil).set(revoked_at: Time.now)
      # adds uuid after the email so the account can be re-created with same address
      record.email_uniquely_disabled!
      record.cache_expire!
    end
    # persist changed access groups
    if record.access_group_ids_changed.is_a?(Array)
      record.send(:set_access_group_ids=, record.access_group_ids_changed)
      record.tenant_access_group_ids = record.determine_tenant_access_group_ids
      record.cache_expire!
    end
  end

  after_save do
    next if actor.nil?

    if previous_changes.any?
      related_actors.set(
        _keywords:,
        deleted:,
        active:,
        name: email,
        friendlyname: friendlyname,
        short_name: get_short_name,
        full_name: get_full_name
      )
    end
    next if deleted?

    ensure_app_membership!
  end

  before_destroy do |record|
    if record.system || record.write_protected
      errors.add :system, :protected
      throw(:abort)
    end
  end

  def related_actors
    @related_actors ||= Actor.where('$or' => [{ user_id: id }, { _id: actor_id }])
  end

  def self.writable
    all.where(:write_protected.ne => true)
  end

  def self.deletable
    all.where(:system.ne => true)
  end

  def redirect_host=(_host)
    _host_uri = URI.parse(_host) rescue nil
    return unless _host_uri.is_a?(URI)

    _host_uri.path = ''
    _host_uri.query = ''
    _host_uri.fragment = nil
    _app_urls = Actors::App.pluck('config.url')
    _app_domains = _app_urls.collect do |u|
      _host = URI.parse(u).host.to_s rescue nil
      if _host.to_s.split('.').length > 2
        [_host, _host.split('.')[1..-1].join('.')]
      else
        [_host]
      end
    end.flatten.compact
    allowed_domain = begin
      _app_domains.include?(_host_uri.host.to_s) || (
        _host_uri.host.to_s.split('.').length > 2 &&
        _app_domains.include?(_host_uri.host.to_s.split('.')[1..-1].join('.'))
      )
    end
    allowed_host = [
      'localhost',
      '127.0.0.1'].include?(_host_uri.host) || IPAddr.new(_host_uri.host).private? rescue false
    @redirect_host = (allowed_domain||allowed_host) ? _host_uri.to_s.gsub('?', '') : nil
  end

  def redirect_host
    @redirect_host ||= nil
  end

  def redirect_path=(_path)
    @redirect_path = URI.parse(_path).request_uri rescue nil
  end

  def redirect_path
    @redirect_path ||= nil
    @redirect_path.presence || '/'
  end

  def host
    return redirect_host if redirect_host.present?

    self.class.host(app_context)
  end

  def self.app_settings(app_context)
    @app_settings ||= {}
    @app_settings[app_context.to_slug.to_sym] ||= Actor.apps.named(app_context).first.settings rescue nil
  end

  def self.host(app_context='identity-management')
    Actors::App.named(app_context).first.try(:config).try(:url)
  end

  def self.per_app_settings
    @auth_redirects ||= begin
      _apps = {}
      Actor.apps.available.each do |app|
        _apps[app.name.to_sym] = app.settings
      end
      _apps
    end
  end

  def mailer_defaults
    self.class.app_settings(self.app_context)[:mailer]
  end

  def self.redirect_urls(app_context)
    app_settings(app_context)[:redirects]
  end

  def redirect_urls
    raise 'MISSING APP CONTEXT!' if app_context.blank?

    self.class.redirect_urls(app_context)
  end

  def self.redirect_url_login(app_context, invite_token: '')
    url_template(redirect_urls(app_context)[:login], { HOST: host('identity-management'), APP: app_context, INVITE_TOKEN: invite_token })
  end

  def redirect_url_acceptance(provided_values)
    self.class.url_template(redirect_urls[:acceptance], provided_values)
  end

  def redirect_url_authenticated(provided_values)
    self.class.url_template(redirect_urls[:authenticated], provided_values)
  end

  def redirect_url_confirm_account(provided_values)
    self.class.url_template(redirect_urls[:confirm_account], provided_values)
  end

  def redirect_url_reset_password(provided_values)
    self.class.url_template(redirect_urls[:reset_password], provided_values)
  end

  def self.url_template(url, provided_values)
    _needed_values = url.scan(/\%\{([^\}]*)\}/).map { |key| key << '' }.to_h
    url % _needed_values.symbolize_keys.merge(provided_values)
  end

  def self.cache_expire!
    criteria.set(
      tenant_candos_cached: nil,
      tenant_candos_cached_at: nil,
      tenants_cached: nil,
      tenants_cached_at: nil
    )
  end

  def cache_expire
    @candos = nil
    @access_group_ids = nil
    @tenant_access_group_ids = nil
    @access_group_ids_changed = nil
    tenant_access_group_ids = nil
    tenants_cached = nil
    tenants_cached_at = nil
    tenant_candos_cached = nil
    tenant_candos_cached_at = nil
  end

  def cache_expire!
    cache_expire
    set(
      tenant_access_group_ids: nil,
      tenant_candos_cached: nil,
      tenant_candos_cached_at: nil,
      tenants_cached: nil,
      tenants_cached_at: nil
    )
  end

  def self.admin
    global_admin
  end

  def self.global_admin
    @global_admin ||= begin
      default_pwd = ("#" * 18)
      where(email: 'admin@ident.services').first_or_create(
        system: true,
        actor: Actors::User.global_admin,
        first_name: 'Admin',
        last_name: 'Administrator',
        title: nil,
        gender: 0,
        confirmed_at: Time.now,
        # Fixed internal system service-account password, not a real user credential —
        # exempt from the password-strength check (issue #2425). Must be assigned before
        # set_password/password below so set_password='s inline check sees it in time.
        skip_password_strength_validation: true,
        set_password: default_pwd,
        password: default_pwd,
        password_confirmation: default_pwd
      )
    end
  end

  # Filter by undeleted availabel users
  def self.available
    where(deleted: false)
  end

  def self.deleted
    where(deleted: true)
  end

  # Filter by users allowed to login
  def self.login_allowed
    available.where(active: true).not(:invalid_at.lt => Time.now)
  end

  def undelete!
    skip_reconfirmation!
    self.email = email.split('@')[0,2].join('@')
    confirm
    self.deleted = false
    save validate: false
  end

  def email_uniquely_disabled!
    skip_reconfirmation!
    self.email = "#{email.split('@')[0,2].join('@')}@#{self.id}.local"
    confirm
    email
  end

  def get_locale
    return :de if locale.blank?

    locale.downcase.underscore
  end

  # drops all access to every tenant the user currently has
  def drop_tenants!
    Actors::Mapping.where(user_id: id).delete_all
    cache_expire!
  end

  # Controllers may set app-context at run time to filter candos
  # specific for the app
  def app_context=(app_name)
    @app_context_actor = nil
    @app_context = app_name.to_s.downcase
  end

  def app_context
    return 'identity-management' if @app_context.to_s.blank?

    @app_context.to_s.to_slug
  end

  def app_context_actor
    @app_context_actor ||= Actors::App.named(app_context).first
  end

  def tenant_context=(tenant_id)
    @tenant_context = tenant_id
  end

  def tenant_context
    #return tenants.pluck(:id).first if @tenant_context.blank?
    @tenant_context
  end

  def invite_token=(token)
    @invite_token = token
  end

  def invite_token
    @invite_token || ''
  end

  def tenant
    raise 'MISSING TENANT CONTEXT' unless tenant_context.present?

    @tenant = nil unless @tenant.try(:id).to_s.eql?(tenant_context.to_s)
    @tenant ||= Actor.tenants.available.find(tenant_context)
  end

  def functionalities
    actor.functionalities
  end

  def app_defaults!
    return if app_context.nil?

    unless app_context.present?
      self.app_context = (oauth_tokens.order({ created_at: -1 }).first.im_app.to_slug rescue nil)
    end
    _app = Actors::App.named(app_context.to_s.to_slug).first
    return unless _app&.container_users

    _app.container_users.map_into!(actor, {}, cache_expire: false)
  end

  # ensures the user's actor is mapped into app/*/users
  def ensure_app_membership!(_apps = nil)
    return unless actor.present?

    _apps = apps unless _apps.is_a?(Array)
    [_apps].flatten.each do |_app|
      _app.app_container_users.map_into!(actor, {}, cache_expire: false)
    end
  end

  # The actors of the apps the user is a member of
  def apps
    raise "MISSING ACTOR FOR: #{email}" if actor.nil?

    Actors::App.available.where(:id.in => actor.actor_ids)
  end

  # gets cached actors that are below the given actor id
  # @param {String} parental_id (e.g. a tenant actor id)
  # @return {Array} of Hashes with :id, :path, :parent_ids, :role_ids, :cando
  # unique by cando - so duplicate actor ids are very likely
  def actors_in_parent(parental_id)
    candos.select do |c|
      c.fetch(:parent_ids, []).collect(&:to_s).include?(parental_id.to_s)
    end
  end

  # gets cached actor ids that are below the given actor id
  # @param {String} parental_id (e.g. a tenant actor id)
  # @return {Array} of {String} ids
  def actors_ids_in_parent(parental_id)
    actors_in_parent(parental_id).pluck(:_id).collect(&:to_s).uniq.sort
  end

  # Helper that caches tenants of this user
  # Cache will be updated if there was a change in Actors (quite often) to be safe
  # or when ActorRoles have changed or cache is older than today.
  # @return {Array} of cando strings
  def tenants
    @tenants ||= if (self.tenants_cached.nil? || self.tenants_cached == [] ||
                     self.tenants_cached_at.nil? ||
                     self.tenants_cached_at < Time.now.beginning_of_day)
      _tenant_ids = Actors::Mapping.where(user_id: self.id).distinct(:tenant_id).compact
      _tenants = Actors::Tenant.available.where(:id.in => _tenant_ids).limit(MAX_TENANTS).tenant_collection(self)
      # Temporary trace for Samedis-care/samedis-care-issues#2675: pins down
      # whether the snapshot written here ever disagrees with the @candos
      # memo that produced it, and what @candos held at that instant. Remove
      # once the interleaving is caught or the structural fix (compute
      # tenants[].candos at read time instead of snapshotting it) lands.
      log_candos_trace('tenants-snapshot') do
        {
          snapshot_sizes: _tenants.map { |t| [t[:id].to_s, t[:candos]&.size] }.to_h,
          candos_shape: @candos.is_a?(Hash) ? @candos.transform_values { |v| v&.size } : @candos.class.name,
          candos_cached_at: tenant_candos_cached_at&.to_f
        }
      end
      self.set(tenants_cached_at: Time.now, tenants_cached: _tenants)
      _tenants
    else
      tenants_cached
    end
  end

  # @TODO #826
  # Helper that caches candos per User
  # Cache will be updated if there was a change in Actors (quite often) to be safe
  # or when ActorRoles have changed or cache is older than today.
  # @return {Array} of cando strings
  def candos
    @candos ||= begin
      # `!is_a?(Hash)` (not `.nil?`) so a legacy record poisoned by the old
      # rescue [] (Samedis-care/samedis-care-issues#2806) is treated as
      # invalid, not merely nil-checked -- a non-Hash value here is
      # corruption, not a cache, and re-deriving it is what actually heals
      # it. Otherwise the defensive guards in Actor.tenant_collection and
      # #global_candos only degrade the symptom per-request: with the
      # TypeError gone, User#tenants would happily persist that degraded []
      # snapshot into tenants_cached with a fresh timestamp, extending the
      # poisoning into the second cache instead of fixing the first one.
      # nil.is_a?(Hash) is false, so this subsumes the old .nil? check.
      _cache_invalid = !self.tenant_candos_cached.is_a?(Hash) || self.tenant_candos_cached_at.nil?
      unless _cache_invalid
        _cache_invalid = self.tenant_candos_cached_at < Time.now.beginning_of_day
      end
      if _cache_invalid
        @tenant_access_group_ids = nil
        @tenants = nil
        _result = get_tenant_candos
        # Temporary trace for Samedis-care/samedis-care-issues#2675: records
        # the raw mapping rows visible AFTER this read alongside the
        # aggregated result. Reading them after (not before) get_tenant_candos
        # matters: cached_candos only ever gets populated, never cleared back
        # to blank, so a row still blank at this point is evidence the
        # aggregation -- which ran earlier -- saw it blank too. Reading before
        # would only show what was true at an earlier, less relevant instant.
        # Lets an empty _result be told apart from "no mappings were visible
        # yet" (a Mongo read-visibility question) vs "mappings were visible
        # but cached_candos was still blank on one of them" (the window
        # #2675's earlier comments describe). Remove once resolved.
        log_candos_trace('candos-recompute') do
          _mappings = Actors::Mapping.where(user_id: id).pluck(:cached_candos)
          {
            mapping_count: _mappings.size,
            mapping_blank_candos: _mappings.count(&:blank?),
            result_sizes: _result.transform_values { |v| v&.size }
          }
        end
        self.set(
          tenants_cached: nil,
          tenants_cached_at: nil,
          tenant_candos_cached_at: Time.now,
          tenant_candos_cached: _result
        )
      end
      tenant_candos_cached
    end
  end

  # Temporary trace helper for Samedis-care/samedis-care-issues#2675 — see
  # the two call sites in #candos and #tenants. Single greppable line per
  # event so a divergent snapshot can be correlated back to what the
  # recompute that fed it actually saw, across processes/threads.
  #
  # Opt-in via CANDOS_TRACE so this doesn't warn-log on every cache miss in
  # every environment once deployed (production's log_level is :info, so a
  # bare Rails.logger.warn here would be live everywhere with no way to turn
  # it off short of a redeploy). Set CANDOS_TRACE=1 in whichever environment
  # the E2E suite targets for the next baseline to actually pick this up.
  def log_candos_trace(event)
    return unless ENV['CANDOS_TRACE'].to_s.to_boolean

    extra = yield
    # `::Rails` (not `Rails`) -- unqualified resolves to `Doorkeeper::Rails`
    # from this class's ancestor chain and raises NoMethodError on `.logger`.
    ::Rails.logger.warn(
      "CANDOS-TRACE event=#{event} user=#{id} self_oid=#{object_id} " \
      "pid=#{Process.pid} tid=#{Thread.current.object_id} at=#{Time.now.to_f} " \
      "#{extra.map { |k, v| "#{k}=#{v.inspect}" }.join(' ')}"
    )
  rescue StandardError => e
    # Must never surface: this is add-on tracing for #2675, not app behavior.
    ::Rails.logger.warn("CANDOS-TRACE event=#{event} user=#{id} trace_error=#{e.class}: #{e.message}")
  end

  def get_tenant_candos
    # `tenant_candos_cached` is an untyped field that every consumer treats as
    # a Hash of tenant_id => [candos] (see Actor.tenant_collection). A user
    # with no Actors::Mapping at all is the one case with nothing to dig into
    # -- `&.dig` handles that directly, returning the correctly-typed {}.
    # Deliberately NOT rescuing anything else here: a genuine aggregation
    # failure (Mongo hiccup, timeout) must raise and be retried, not be
    # silently cached as "this user has zero candos" for the rest of the day
    # (see Samedis-care/samedis-care-issues#2806).
    #
    # Deliberately NOT assigning into tenant_access_group_ids: that field
    # holds tenant_id => [group actor ids], not tenant_id => [cando strings]
    # -- this method's only caller (#candos) uses just the return value, so
    # the old assignment was a copy-paste leftover from
    # determine_tenant_access_group_ids that corrupted the field the moment
    # a cache-miss recompute was followed by an ordinary save
    # (Samedis-care/samedis-care-issues#2808).
    Actors::Mapping.where(user_id: self.id).get_tenant_candos.first&.dig(:tenant_candos_cached) || {}
  end

  def update_tenant_candos!
    self.class.where(_id: _id).update_tenant_candos!
  end

  def self.get_tenant_candos
    Actors::Mapping.where(:user_id.in => criteria.pluck(:_id)).get_tenant_candos.pluck :tenant_candos_cached
  end

  def self.update_tenant_candos!
    Actors::Mapping.where(:user_id.in => criteria.pluck(:_id)).merge_tenant_candos!
  end

  def determine_tenant_access_group_ids
    self.tenant_access_group_ids = begin
      _access = Actors::Mapping.where(user_id: self.id).get_tenant_access_group_ids.first
      if _access.is_a?(Hash)
        _access.dig :tenant_access_group_ids
      else
        {}
      end
    end
  end

  # simple array of cando string regardless of tenants
  def global_candos(app_name=nil)
    # Same reasoning as get_tenant_candos/Actor.tenant_collection
    # (Samedis-care/samedis-care-issues#2806): don't let a genuine failure
    # here masquerade as "no candos", and don't blow up on a tenant_candos_cached
    # that still holds a stray Array from before that fix shipped.
    _candos = self.candos
    @global_candos = _candos.is_a?(Hash) ? _candos.values.flatten.uniq.sort : []
    return @global_candos unless app_name.present?
    app_name = app_name.name if app_name.is_a?(Actors::App)
    @global_candos.select {|c| c.starts_with? app_name+'/' }
  end

  def cando_any?(of_these)
    return false unless of_these.is_a?(Array)
    return false if of_these.empty?
    # of_these is a multi-level array
    # first level is the action or action.format that would grant access
    # second level is an array of possible cando combinations
    # the first combo (can be single entry) matching will grant access

    of_these.each do |satisfying_actions|
      return false unless satisfying_actions.is_a?(Array)
      satisfying_actions.each do |cando_combo|
        return true if (self.global_candos & [cando_combo].flatten).length.eql?(cando_combo.length)
      end
    end
    false
  end

  # Indicate that this user will be invalidated
  def invalidate
    !self.invalid_at.blank?
  end

  def disable_devise_notifications!
    self.define_singleton_method(:send_devise_notification) { |*_| true }
  end

  # For setting the password (administative or after validation by password repeat)
  # @return {Bool} indication if password update was successful
  def set_password=(pwd)
    self.password = self.password_confirmation = @set_password = pwd
  end

  # The actual persist for set_password= is deferred to before_save (issue #2425 review
  # finding) rather than done eagerly inside the setter above. Reason: `password_strength_
  # user_inputs` (email/first_name/last_name) is read at whatever point it runs — if the
  # eager write happened synchronously inside the setter, it saw those fields at THEIR
  # STATE AT THAT MOMENT, not their final values. Mass-assignment order matters: all 3
  # admin/tenant-admin controllers list `:set_password` before `:first_name`/`:last_name`
  # in PERMIT_UPDATE, so an admin request that renames a user AND sets their password in
  # the same call could persist a password chosen while it still looked "strong" against
  # the OLD name, moments before the rename made it match the password (e.g. surname
  # "Xylonqvist" + password "Xylonqvist99" — scores 4/Strong with no bias, 1/Weak once
  # biased against that surname) — reporting "too weak" to the caller while the weak
  # password was already live. Deferring to before_save means this runs only once ALL
  # mass-assigned attributes are final AND `validate_password_strength` (which is NOT
  # gated by `unless: :set_password`, see above) has already confirmed the password
  # against that same final state — save simply never reaches before_save if it didn't.
  before_save :persist_set_password, if: :set_password

  def persist_set_password
    # `set()` persists immediately via an atomic op that bypasses normal dirty-tracking
    # (see CLAUDE.md's Mongoid section) — this is intentional: `password=` above already
    # assigned `encrypted_password` through Devise's normal (dirty-tracked) setter, so
    # this atomic write's side effect of marking it "clean" again is what suppresses
    # `send_password_change_notification` for admin-set/OAuth-provisioned passwords
    # (verified: `send_password_change_notification?` returns false both immediately
    # after `set_password=` and after the subsequent `.save`, with this deferred timing).
    set(encrypted_password: password_digest(@set_password))
  end

  def set_password
    @set_password.present?
  end

  # Internal-only bypass for the password-strength check — NEVER add to any controller's
  # PERMIT_CREATE/PERMIT_UPDATE. Used exclusively by User.global_admin to bootstrap the
  # fixed internal system service-account password ("#" * 18), which is not a real user's
  # credential and predates this check. Every other path (registration, self-service change,
  # reset-by-token, admin/tenant-admin set_password) is intentionally NOT exempted.
  attr_writer :skip_password_strength_validation

  def skip_password_strength_validation
    @skip_password_strength_validation.present?
  end

  def validate_password_strength
    return if self.class.password_strong_enough?(password, user_inputs: password_strength_user_inputs)

    errors.add(:password, I18n.t('mongoid.errors.models.user.attributes.password.too_weak'))
  end

  def password_strength_user_inputs
    [email, first_name, last_name].compact
  end

  def get_short_name
    "#{self.first_name} #{self.last_name}"
  end

  def get_full_name
    "#{self.last_name}, #{self.first_name}"
  end

  def image_b64=(b64_encoded)
    return if b64_encoded.blank?
    self.image = Base64StringIO.from_base64(b64_encoded)
  end

  def image=(file_data)
    return if file_data.blank?
    return super file_data unless file_data.is_a?(String)
    super Base64StringIO.from_base64(file_data)
  end

  def tenant_access_group_ids
    @tenant_access_group_ids ||= super
    unless (@tenant_access_group_ids.try(:keys).any? rescue false)
      @access_group_ids = nil
      @tenant_access_group_ids = determine_tenant_access_group_ids
      self.save(validate: false) if self.changes.any?
    end
    @tenant_access_group_ids ||= {}
  end

  def access_group_ids
    raise 'MISSING TENANT CONTEXT' unless tenant_context.present?

    tenant_access_group_ids[tenant_context.to_s]
  end

  def access_group_ids=(selected_ids)
    raise 'MISSING TENANT CONTEXT' unless tenant_context.present?

    tenant_access_group_ids[tenant_context] = self.access_group_ids_changed = @access_group_ids = selected_ids
  end

  def add_access_group_ids(added_ids)
    raise 'MISSING TENANT CONTEXT' unless tenant_context.present?

    return unless added_ids.is_a?(Array) && added_ids.any?

    tenant_access_group_ids[tenant_context.to_s] = self.access_group_ids_changed = @access_group_ids = (access_group_ids.to_a+added_ids).compact.uniq
    @access_group_ids
  end

  # Sessions the user currently has: not hard-revoked, and their OWN expiry window
  # still open. Both of these used to derive that window from created_at plus the
  # GLOBALLY configured lifetime, ignoring the token's own expires_in -- so a token
  # soft-killed on logout (Api::V1::Doorkeeper::TokensController#revoke writes
  # expires_in: -1 for the token_type_hint: 'access_token' branch) kept counting as
  # an active session until its created_at aged past that global lifetime: up to 30
  # days after the user logged out, in the very screen someone opens to check that
  # logout worked (#2422). (The account activity log lists every session, active or
  # not, so it is unaffected -- Api::V1::User::AccountActivityController#model_index.)
  #
  # Doorkeeper::AccessToken.not_expired (from doorkeeper-mongodb) already encodes
  # exactly this, per document and including revoked_at, so use it rather than
  # rebuilding the comparison here.
  def active_logins
    oauth_tokens.not_expired
  end

  # Complement of #active_logins among tokens that were never hard-revoked: sessions
  # whose own expiry window has closed, including the soft-killed ones above. Kept a
  # true complement on purpose -- a soft-killed token's refresh_token deliberately
  # survives logout (it powers the remembered-account fast path on the login page),
  # so this is the set whose leftover refresh credentials are still live.
  def expired_logins
    oauth_tokens.expired
  end

  # this will personalize a formely anonymous token to the user
  # so #auto_accept_invites! can be run in the user context
  def claim_invite_token!(invite_token=nil)
    return false unless invite_token.present?

    # if an invite token is supplied this will be personalized with the user_id
    invites = Invite.unclaimed.where(token: invite_token)
    return false unless invites.any?

    invites.set(user_id: id)
    true
  end

  def auto_accept_invites!
    _invites = Invite.valid.where(auto_accept: true).for_user(self)
    return unless _invites.any?

    _invites.each do |invite|
      invite.accept!(current_user: self)
    end
    cache_expire!
  end

  # Samedis-care/samedis-care-issues#2810: filtered on created_at, so an invite accepted
  # (by #auto_accept_invites! above, which always runs first - see
  # Api::V1::App::Doorkeeper::TokensController#create) more than 24h after it was created
  # dropped out of this list before the consuming app (e.g. samedis-care-backend's
  # accept_recent_invites) ever learned its token was actionable - permanently, since a
  # once-`done` invite never becomes "recent" again. updated_at covers both cases: it
  # equals created_at for a freshly-created invite, and gets bumped by #accept!'s
  # update_attributes(accepted_at:, done:) right before this method is called in the same
  # request/response cycle.
  def recent_invites
    Invite.where(user: self, :updated_at.gte => 1.day.ago)
  end

  # Check if there are any content documents to accept (TOS)
  # Will accept outstanding auto-Invitations
  def check_acceptances(app = nil)
    context = app || app_context
    raise 'MISSING APP CONTEXT' unless context.present?

    auto_accept_invites!
    @check_acceptances ||= begin
      current_acceptances = content_acceptance || {}
      current_acceptances[context] ||= {}
      required_acceptances = []
      Content.acceptance_required(context).each do |content, version|
        required_acceptances << content unless current_acceptances[context][content].eql?(version)
      end
      required_acceptances
    end
  end

  # Updates the version for accepted contents if the contents version
  # needs to be accepted
  # @param content {Content} to accept
  # @return {Boolean} indicating if the accept was persisted
  def accept_content!(content)
    is_required = acceptance_required?(content)
    if is_required
      current_acceptances = content_acceptance || {}
      current_acceptances[app_context] ||= {}
      current_acceptances[app_context][content.name] = content.version
      set(content_acceptance: current_acceptances)
      return true
    end
    false
  end

  def acceptance_required?(content)
    return false unless content.is_a?(Content)
    return false unless content.active?
    return false unless content.acceptance_required?

    current_acceptances = content_acceptance || {}
    current_acceptances[app_context] ||= {}
    return true if current_acceptances.try(app_context, content.name).to_i < content.version

    false
  end

  # use this instead of email_changed? for rails >= 5.1
  def will_save_change_to_email?
    false
  end

  def saved_change_to_encrypted_password?
    false
  end

  private

  def set_access_group_ids=(tenant_groups_selected)
    raise 'MISSING TENANT CONTEXT' unless tenant_context.present?

    tenant_groups_available = Actors::Group.where(parent_ids: tenant.id)
    _resulting_ids = []
    return unless tenant_groups_selected.is_a?(Array)

    tenant_groups_available.each do |group|
      if tenant_groups_selected.include?(group.id.to_s)
        _resulting_ids << group.id.to_s if group.map_into!(actor, {}, cache_expire: false)
      else
        group.unmap_from!(actor, cache_expire: false)
      end
    end
    unmap_orphaned_group_memberships!
    @access_group_ids = tenant_access_group_ids[tenant_context.to_s] = _resulting_ids
  end

  # Mappings whose target actor no longer exists at all (e.g. the group was
  # deleted/merged elsewhere without cascading the cleanup). These can never
  # show up in tenant_groups_available above, so the unmap loop above can
  # never reach them via unmap_from! — without this, a full removal
  # (`access_group_ids = []`, see
  # Api::V1::AccessControl::Tenant::UsersController#destroy) can never
  # actually clear them, and the same dead group id gets echoed back forever
  # on every subsequent read. Scoped to the whole actor rather than just the
  # current tenant: once the target is gone there is no reliable way to
  # recover which tenant it belonged to, and a mapping to a nonexistent
  # actor is garbage regardless of tenant.
  # Existence check is against `Actor`, NOT `Actors::Group` — mappings are
  # not restricted to groups (MAPPABLE_TYPES includes ou/position/tenant
  # too, e.g. via Api::V1::Apps::Users::ActorsController#create mapping a
  # user into an arbitrary actor). Actors::Group.where(...) is STI-scoped
  # to _type: "Actors::Group", so a live Ou/Organization/Tenant/Position
  # parent would wrongly read as nonexistent and get deleted here.
  # Uses `.delete` (matching unmap_from! and Actors::Mapping.cleanup_orphans!
  # above) rather than `.destroy` — `.destroy` fires Actors::Mapping's
  # `after_destroy :user_cache_expire!`, which calls back into this same
  # user's cache/save machinery while we're still inside this user's own
  # before_save, causing infinite reentrant recursion. `.delete` skips that
  # callback entirely, which is fine here since do_before_save already calls
  # record.cache_expire! right after this method returns.
  def unmap_orphaned_group_memberships!
    Actors::Mapping.where(map_actor: actor).each do |mapping|
      next if Actor.where(_id: mapping.parent_id).exists?

      mapping.delete
    end
  end

  def email_blacklisted
    # a blank address is already rejected by the presence validation; EmailBlacklist.validate
    # treats a blank domain as blacklisted, which would only add a misleading second error
    return if email.blank?

    unless EmailBlacklist.validate(self.email)
      errors.add(:email, I18n.t('errors.email.blacklisted'), full_sentence: true)
    end
  end

  def self.audience(recipients: {}, app_id: nil, preview: true)
    app = Actors::App.find(app_id)
    @audience = { tenant_count: 0, user_count: 0 }

    _user_ids = []
    _tenant_ids = []
    _group_ids = []
    _templated_group_ids = []
    _tenant_count = 0
    _has_actors = false

    # determine users via their actor mappings
    _determine_mappings = Actors::Mapping.available
    if recipients.fetch(:all_tenants, false)
      # all mappings below the app tenant container
      _has_actors = true
      _tenant_count = app.tenants.available.count
      _determine_mappings = _determine_mappings.where(:parent_ids => app.container_tenants.id)
    elsif recipients.fetch(:tenant_ids, []).any?
      # only mappings below specified tenant_ids
      _has_actors = true
      _tenant_ids = app.tenants.available.where(:_id.in => recipients[:tenant_ids]).only(:_id).pluck(:id)
      _tenant_count = _tenant_ids.count
      _determine_mappings = _determine_mappings.where(:parent_ids.in => _tenant_ids)
    else
      # tenant_ids is an empty array ensure no results are returned
      _has_actors = true
      _determine_mappings = _determine_mappings.none
    end
    if recipients.fetch(:all_groups, false)
      _has_actors = true
      _templated_group_ids = app.container_tenants.descendants.groups.only(:_id).pluck(:id)
      _determine_mappings = _determine_mappings.where(:parent_ids.in => _templated_group_ids)
    elsif recipients.fetch(:group_ids, []).any?
      _has_actors = true
      _group_ids = app.organization.descendants.groups.available.where(:_id.in => recipients[:group_ids]).only(:_id).pluck(:id)
      _templated_group_ids = app.container_tenants.descendants.groups.where(:template_actor_id.in => _group_ids).only(:_id).pluck(:id)
      _determine_mappings = _determine_mappings.where(:parent_ids.in => _templated_group_ids)
    else
      # group_ids is an empty array ensure no results are returned
      _has_actors = true
      _determine_mappings = _determine_mappings.none
    end

    _determine_users = User.available
    if _has_actors
      _determine_users = _determine_users.where(:actor_id.in => _determine_mappings.only(:map_actor_id).pluck(:map_actor_id))
    end
    if _has_actors && recipients.fetch(:user_ids, []).any?
      _determine_users = _determine_users.or(:_id.in => recipients[:user_ids])
    elsif recipients.fetch(:user_ids, []).any?
      _determine_users = _determine_users.where(:_id.in => recipients[:user_ids])
    end

    if _has_actors || recipients.fetch(:user_ids, []).any?
      unless preview
        _final_user_ids = _determine_users.only(:_id).pluck(:_id)
        @audience[:user_ids] = _final_user_ids
        @audience[:user_count] = _final_user_ids.count
      else
        @audience[:user_count] = _determine_users.count
      end
      @audience[:tenant_count] = _tenant_count
    end
    @audience
  end

  def self.find_for_authentication(args)
    return nil if args.compact.blank?

    super
  end

end
