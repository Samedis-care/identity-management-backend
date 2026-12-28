class Api::V1::App::Tenant::InvitationsController < Api::V1::JsonApiController
  include ApiTokenAccess

  # Samedis-care/samedis-care-issues#3408: the default `authorize` checks User#global_candos
  # (all tenants), and record_create stamps the invite with the path tenant, so invitations.writer
  # in one tenant let a plain member of another invite themself into its admin group.
  skip_before_action :authorize
  before_action :tenant_authorize

  # Samedis-care/samedis-care-issues#3940: a sync integration invites staff and
  # cancels these invitations with its API token. For a token both need
  # invitations.writer, the cando made for API accounts; access-control.writer
  # is not enough, although it lets a person create one.
  allow_api_token create: 'invitations.writer', destroy: 'invitations.writer'
  before_action :require_plain_auto_join, only: :create, if: :api_token_request?

  MODEL_BASE = Invite
  MODEL = Invite.valid
  MODEL_OVERVIEW = Invite.valid
  SERIALIZER = InvitationSerializer
  OVERVIEW_SERIALIZER = InvitationSerializer

  # Samedis-care/samedis-care-issues#2811: declaring this instead of
  # overriding #params_create makes the request body's OpenAPI schema get generated from
  # this list (JsonApiController#permitted_attributes_for_create ->
  # InvitationSerializer::Schema#openapi_consumes_schema) instead of falling back to
  # "does not support sending any attributes" - which was still true for valid_until after
  # just exposing it in the response half. #params_create's base implementation
  # (params.fetch(:data, {}).permit(*self.class::PERMIT_CREATE)) is behaviourally identical
  # to the override this replaces.
  PERMIT_CREATE = [
    :email, :user_id, :invitable_type, :invitable_id, :auto_accept, :target_url, :valid_until,
    {
      actions: {
        access_group_ids: [],
        access_groups: [],
        add_access_group_ids: [],
        add_access_groups: []
      }
    }
  ].freeze

  # What an API token may send: the plain auto-join into its own tenant. No
  # access groups (it could invite somebody into an admin group) and no redirect.
  API_TOKEN_CREATE = %w[email invitable_type invitable_id auto_accept valid_until].freeze

  SWAGGER = { tag: 'Tenant Invitations', name: 'Invitation', header: 'Manage tenant invitations for an app' }

  undef_method :index
  undef_method :show
  undef_method :update

  def create
    return create_by_api_token if api_token_request?

    super do |record, opts|
      opts[:meta] ||= {}
      opts[:meta][:access_groups] = ::AccessControl.for_tenant(current_tenant_id)
      [record, opts]
    end
  end

  private

  def record_create
    model_create.create(params_create.merge(app: current_app, tenant_id: current_tenant_id))
  end

  # The answer names neither the tenant's access groups nor whether the address
  # has an account: a token must not be able to look up addresses in IM.
  def create_by_api_token
    record = model_create.new(params_create.merge(app: current_app, tenant_id: current_tenant_id,
                                                  api_token_id: current_api_token.id.to_s))
    record.validate
    check_for_errors(record) || return
    record.save!
    # Revoked since #authorize_api_token: ApiToken#revoke! may have looked for
    # open invitations before this one was stored.
    if ApiToken.unrevoked.where(_id: current_api_token.id).none?
      record.destroy
      return render_api_token_invalid
    end

    record.has_account = nil
    render_serialized_record(record:)
  end

  # Refused instead of stripped: the caller would otherwise take the invitation
  # for one that carries what it sent.
  def require_plain_auto_join
    return if performed?

    attributes = params_create.to_h.compact_blank
    return if (attributes.keys - API_TOKEN_CREATE).empty? &&
              attributes['email'].present? &&
              attributes['invitable_type'].eql?('tenant') &&
              attributes['auto_accept'].to_s.eql?('true') &&
              [nil, current_tenant_id].include?(attributes['invitable_id'])

    render_jsonapi_error(I18n.t('auth.error.api_token_invitation'), 'api_token_invitation_invalid', 400)
  end

  # Samedis-care/samedis-care-issues#3757: the cando is checked against the path tenant, so
  # the lookup must be pinned to it as well (as record_create is). A token is not secret to
  # its holder, and users get their own invite tokens from AppUserSerializer#recent_invite_tokens.
  # The tenant is compared in Ruby: Invite#tenant_id is a foreign key, so a query condition is
  # mongoized to an ObjectId and would skip legacy invites that store it as a String.
  # Tokens are unique, so the lookup by app and token leaves at most a few records.
  def records_destroy
    ids = params_json_api[:id].to_s.gsub(',', ' ').split(' ')
    invites = model_destroy.where(app: current_app, :token.in => ids)
    # an API token cancels only the kind of invitation it may create
    invites = invites.where(invitable_type: 'tenant') if api_token_request?
    invites.select { |invite| invite.tenant_id.to_s == current_tenant_id.to_s }
  end

  def cando
    CANDO.merge({
      create:  %w(~/invitations.writer ~/access-control.writer ~/tenant.admin ~/app-tenant.admin),
      destroy: %w(~/invitations.writer ~/tenant.admin ~/app-tenant.admin)
    })
  end

end
