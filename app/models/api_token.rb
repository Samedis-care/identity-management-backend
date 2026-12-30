# A tenant's key for sync integrations (Samedis-care/samedis-care-issues#3940).
#
# The token belongs to the tenant, not to a person: it is no User, cannot log
# in, cannot be invited and holds no mapping. Its rights are roles on its own
# Actors::ApiTokenGroup, because roles live on group actors only.
#
# The key itself is shown once, on creation; IM keeps its SHA-256 digest and a
# short prefix to recognise it in lists. A client exchanges the key at
# POST /api/v1/:app/oauth/token (grant_type=api_key) for an access token of at
# most ACCESS_TOKEN_LIFETIME, without a refresh token. That access token
# resolves at GET /api/v1/:app/user to this tenant and its candos only. Besides
# that it is let into single actions by ApiTokenAccess.allow_api_token:
# inviting staff, cancelling these invitations and removing a user from the
# tenant. Everything else in IM answers 401.
class ApiToken < ApplicationDocument
  include Mongoid::Document
  include Mongoid::Timestamps
  include Mongoid::Search

  KEY_PREFIX = 'imat_'.freeze
  # Visible part of the key in lists: KEY_PREFIX plus 8 characters.
  PREFIX_LENGTH = KEY_PREFIX.length + 8
  MAX_LIFETIME = 2.years
  ACCESS_TOKEN_LIFETIME = 1.hour
  # Days before expiry at which the creator and the tenant's access control
  # writers get a reminder (rake api_tokens:send_expiry_reminders).
  REMINDER_DAYS = [14, 3].freeze
  NAME_MAX_LENGTH = 100
  # last_used_at is written at most this often per token.
  LAST_USED_RESOLUTION = 1.minute

  QUICKFILTER_COLUMNS = %i[name prefix].freeze
  search_in(*QUICKFILTER_COLUMNS)

  store_in collection: 'api_tokens'

  field :name, type: String
  field :app, type: String
  field :tenant_id, type: BSON::ObjectId
  field :group_id, type: BSON::ObjectId
  field :key_digest, type: String
  field :prefix, type: String
  field :expires_at, type: Time
  field :last_used_at, type: Time
  field :revoked_at, type: Time
  field :revoked_by_id, type: BSON::ObjectId
  field :created_by_id, type: BSON::ObjectId
  # Shown in the list even after the creator's account is gone.
  field :created_by_name, type: String
  field :reminder_14_sent_at, type: Time
  field :reminder_3_sent_at, type: Time
  # Tokens of the open invitations #revoke! ended. Kept, so that a repeated call
  # can still name them after the first answer got lost.
  field :cancelled_invitation_tokens, type: Array

  attr_readonly :app, :tenant_id, :key_digest, :prefix, :expires_at, :created_by_id

  index({ key_digest: 1 }, { unique: true, name: 'api_token_key_digest' })
  index({ tenant_id: 1, app: 1, revoked_at: 1 }, { name: 'api_token_tenant' })
  index({ revoked_at: 1, expires_at: 1 }, { name: 'api_token_expiry' })

  validates :name, presence: true, length: { maximum: NAME_MAX_LENGTH }, safe_html: true
  validates :app, :tenant_id, :key_digest, :prefix, presence: true
  validates :expires_at, presence: true
  # if: :new_record?, not on: :create -- JsonApiController validates with #validate, which runs
  # neither create callbacks nor create validations
  validate :expiry_within_limit, if: :new_record?
  validate :roles_available_in_tenant

  before_validation :generate_key, if: :new_record?
  before_create :mark_reminders_not_due
  after_save :write_roles_to_group

  # The plain key, only on the instance that created it.
  attr_reader :key

  # Only what the serializer shows; not the digest or the group.
  def self.gridfilter_fields
    %i[id name prefix expires_at last_used_at created_at created_by_id created_by_name]
  end

  def self.digest(key)
    OpenSSL::Digest::SHA256.hexdigest(key.to_s)
  end

  def self.find_by_key(key)
    key = key.to_s
    return if key.blank? || !key.start_with?(KEY_PREFIX)

    where(key_digest: digest(key)).first
  end

  def self.unrevoked
    where(revoked_at: nil)
  end

  def self.active
    unrevoked.where(:expires_at.gt => Time.current)
  end

  def self.for_tenant(tenant_id, app)
    where(tenant_id: BSON::ObjectId(tenant_id.to_s), app: app.to_s)
  end

  def revoked?
    revoked_at.present?
  end

  def expired?
    expires_at.nil? || expires_at <= Time.current
  end

  def active?
    !revoked? && !expired?
  end

  # Active, and its tenant and group still exist: only then may it be used.
  def usable?
    active? && tenant.present? && group.present?
  end

  def tenant
    return @tenant if defined?(@tenant)

    @tenant = Actors::Tenant.available.where(_id: tenant_id).first
  end

  def group
    return @group if defined?(@group)

    @group = group_id && Actors::ApiTokenGroup.available.where(_id: group_id).first
  end

  def app_actor
    @app_actor ||= Actors::App.named(app).first
  end

  def created_by
    return @created_by if defined?(@created_by)

    @created_by = created_by_id && User.available.where(_id: created_by_id).first
  end

  def created_by=(user)
    @created_by = user
    self.created_by_id = user&.id
    self.created_by_name = user&.name
  end

  # Role ids as strings, sorted. Writing them takes effect on save.
  def role_ids
    (@role_ids || group&.role_ids || []).collect(&:to_s).uniq.sort
  end

  def role_ids=(ids)
    @role_ids = Array(ids).reject(&:blank?).collect { |id| BSON::ObjectId(id.to_s) }.uniq
  rescue BSON::Error::InvalidObjectId
    @role_ids = []
    @invalid_role_ids = true
  end

  # The token's candos, from its group's roles, limited to its app. Computed on
  # each call: a change of roles takes effect on the next GET /user. So does a
  # role the tenant no longer has: nobody watches a key the way a person's
  # profile is looked after, so it does not keep such a role.
  def candos
    return [] unless group

    functionality_ids = Role.available.where(:_id.in => group.role_ids & tenant_role_ids)
                            .pluck(:functionality_ids).flatten.compact.uniq
    Functionality.available.where(:_id.in => functionality_ids)
                 .collect(&:cando)
                 .select { |cando| cando.start_with?("#{app}/") }
                 .uniq.sort
  end

  def touch_last_used!
    now = Time.current
    return if last_used_at && last_used_at > now - LAST_USED_RESOLUTION

    set(last_used_at: now)
  end

  # Issues the short-lived access token for this key. It carries no refresh
  # token and never outlives the key.
  def issue_access_token!(ip: nil, navigator: nil)
    lifetime = [ACCESS_TOKEN_LIFETIME.to_i, (expires_at - Time.current).to_i].min
    Doorkeeper::AccessToken.create!(
      resource_owner_id: nil,
      application_id: nil,
      scopes: Doorkeeper.configuration.default_scopes.to_s,
      expires_in: lifetime,
      use_refresh_token: false,
      im_token_kind: TokenContext::KIND_API_TOKEN,
      im_api_token_id: id.to_s,
      im_app: app,
      im_ip: ip,
      im_navigator: navigator,
      im_otp_required: false
    )
  end

  # Revokes the key, every access token issued for it and its open invitations:
  # whoever got hold of the key may have invited themself. Returns false if it
  # was revoked before; it then still finishes what a failed run left behind.
  def revoke!(by: nil, ip: nil)
    now = Time.current
    first_time = !revoked?
    if first_time
      # before the clean-up, so that nothing new is issued for the key meanwhile
      set(revoked_at: now, revoked_by_id: by&.id)
      AccountActivity.log_api_token!(self, AccountActivity::EVENT_API_TOKEN_REVOKED, by:, ip:)
    end
    Doorkeeper::AccessToken.where(im_api_token_id: id.to_s, revoked_at: nil).update_all(revoked_at: now)
    cancel_open_invitations!
    # The group's roles are of no use once the key is revoked. An atomic set,
    # not a save: the group is a system actor, which Actor#before_save refuses
    # to delete.
    group&.set(deleted: true)
    first_time
  end

  # Users who get the expiry reminder: the creator, while still in the tenant,
  # and everyone holding access-control.writer there, if their account may still
  # log in.
  def reminder_recipients
    user_ids = access_control_writer_mappings.distinct(:user_id)
    user_ids |= member_mappings.where(user_id: created_by_id).distinct(:user_id) if created_by_id
    User.login_allowed.where(:_id.in => user_ids.compact).to_a
  end

  # Does this person manage the access control of the token's tenant?
  def access_control_writer?(user)
    access_control_writer_mappings.where(user_id: user.id).exists?
  end

  # Field holding when the reminder for that many days was sent.
  def self.reminder_field(days)
    raise ArgumentError, "no reminder #{days} days ahead" unless REMINDER_DAYS.include?(days)

    :"reminder_#{days}_sent_at"
  end

  # Active tokens whose reminder for `days` is due: they expire within `days`,
  # but later than the next shorter reminder, so a run that missed a day does
  # not send two reminders at once.
  def self.due_for_reminder(days, now: Time.current)
    shorter = REMINDER_DAYS.select { |d| d < days }.max
    criteria = active.where(:expires_at.lte => now + days.days, reminder_field(days) => nil)
    criteria = criteria.where(:expires_at.gt => now + shorter.days) if shorter
    criteria
  end

  private

  def member_mappings
    Actors::Mapping.where(tenant_id:, deleted: false)
  end

  def access_control_writer_mappings
    member_mappings.where(cached_candos: "#{app}/access-control.writer")
  end

  # Deleted like an invitation that is cancelled by hand: an expired one would
  # still be handed out by User#recent_invites for a day.
  def cancel_open_invitations!
    open_invites = Invite.valid.where(api_token_id: id.to_s, :done.ne => true).pluck(:_id, :token)
    return if open_invites.empty?

    # before deleting: nothing else in IM can name them afterwards
    add_to_set(cancelled_invitation_tokens: open_invites.map(&:last))
    Invite.where(:_id.in => open_invites.map(&:first)).delete_all
  end

  def generate_key
    return if key_digest.present?

    @key = "#{KEY_PREFIX}#{SecureRandom.base58(40)}"
    self.key_digest = self.class.digest(@key)
    self.prefix = @key[0, PREFIX_LENGTH]
  end

  def expiry_within_limit
    return if expires_at.blank?

    now = Time.current
    errors.add(:expires_at, :in_the_past) if expires_at <= now
    errors.add(:expires_at, :too_far, years: MAX_LIFETIME.in_years.to_i) if expires_at > (now + MAX_LIFETIME).end_of_day
  end

  # The same roles a profile of this tenant may have (Actors::Group#safe_role_ids,
  # Api::V1::AccessControl::Tenant::RolesController).
  def roles_available_in_tenant
    if @invalid_role_ids
      errors.add(:role_ids, :invalid)
      return
    end
    return unless new_record? || @role_ids

    if role_ids.empty?
      errors.add(:role_ids, :blank)
      return
    end
    return errors.add(:tenant_id, :invalid) unless tenant

    errors.add(:role_ids, :not_available) if (role_ids - tenant_role_ids.collect(&:to_s)).any?
  end

  # Roles the groups of the tenant's organization have. Unlike
  # Tenant#available_role_ids without those of deleted groups.
  def tenant_role_ids
    organization = tenant&.organization
    return [] unless organization

    organization.descendants.available.groups.pluck(:role_ids).flatten.compact.uniq
  end

  # A reminder whose day has already passed at creation is not sent: the
  # creator just chose that date.
  def mark_reminders_not_due
    REMINDER_DAYS.each do |days|
      self[self.class.reminder_field(days)] = Time.current if expires_at <= Time.current + days.days
    end
  end

  def write_roles_to_group
    return unless @role_ids || (group && name_previously_changed?)

    _group = group || build_group
    _group.role_ids = @role_ids if @role_ids
    _group.title = name
    _group.save!
    set(group_id: _group.id) unless group_id == _group.id
    @group = _group
    @role_ids = nil
  end

  def build_group
    Actors::ApiTokenGroup.new(
      parent: tenant,
      name: Actors::ApiTokenGroup.name_for(self),
      # Actor derives its name from short_name; the token's own name may have no slug
      short_name: Actors::ApiTokenGroup.name_for(self),
      title: name,
      system: true
    )
  end
end
