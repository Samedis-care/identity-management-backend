# A tenant's API tokens for sync integrations (Samedis-care/samedis-care-issues#3940).
#
# Only access-control.writer may see and manage them; access-control.reader
# does not see them at all. A token belongs to the tenant: it keeps working
# when its creator leaves. Its rights are roles, written onto the token's own
# Actors::ApiTokenGroup. DELETE revokes; a revoked token is no longer listed.
class Api::V1::AccessControl::Tenant::ApiTokensController < Api::V1::JsonApiController

  PAGE_LIMIT = 100
  PAGE_LIMIT_MAX = 100

  MODEL_BASE = ApiToken
  MODEL = -> {
    ApiToken.for_tenant(current_tenant_actor.id, current_app_actor.name).unrevoked.order(created_at: -1)
  }
  MODEL_OVERVIEW = MODEL
  SERIALIZER = ApiTokenSerializer
  OVERVIEW_SERIALIZER = ApiTokenSerializer

  SWAGGER = {
    tag: 'Access Control',
    name: 'Tenant API Token',
    header: 'API tokens of a tenant for sync integrations'
  }.freeze

  # Tenant-scoped authorization, like the sibling access_control/tenant controllers.
  skip_before_action :authorize
  before_action :tenant_authorize

  PERMIT_CREATE = [
    :name,
    :expires_at,
    { role_ids: [] }
  ].freeze
  # The expiry cannot be extended: a new token is created instead.
  PERMIT_UPDATE = [
    :name,
    { role_ids: [] }
  ].freeze

  def create
    record = record_create
    record.attributes = params_create.except(:role_ids)
    record.role_ids = params_create[:role_ids] if params_create.key?(:role_ids)
    record.validate
    record = check_for_errors(record) || return
    record.save!
    AccountActivity.log_api_token!(record, AccountActivity::EVENT_API_TOKEN_CREATED,
                                   by: current_user, ip: request.remote_ip.to_s.to_utf8.presence)
    render_serialized_record(record:)
  end

  # meta.role_ids_before: the roles before this change, so the caller can log
  # the change of rights without reading the token first.
  def update
    record = record_update
    role_ids_before = record.role_ids
    record.attributes = params_update.except(:role_ids)
    record.role_ids = params_update[:role_ids] if params_update.key?(:role_ids)
    record.validate
    record = check_for_errors(record) || return
    record.save!
    render_serialized_record(record:, meta: { role_ids_before: })
  end

  # meta.cancelled_invitation_tokens: the open invitations that ended with the
  # key. A caller that keeps its own copy of them has to drop it, or it would
  # take them for valid and never invite these people again.
  # Also finds a revoked token: a call that failed or whose answer got lost can be
  # repeated and names the same invitations.
  def destroy
    record = ApiToken.for_tenant(current_tenant_actor.id, current_app_actor.name).find(params[:id])
    record.revoke!(by: current_user, ip: request.remote_ip.to_s.to_utf8.presence)
    render_jsonapi_msg({ success: true }, 200,
                       { cancelled_invitation_tokens: record.cancelled_invitation_tokens.to_a })
  end

  private

  def record_create
    ApiToken.new(
      tenant_id: current_tenant_actor.id,
      app: current_app_actor.name,
      created_by: current_user
    )
  end

  def record_update
    model_show.find(params[:id])
  end

  def cando
    CANDO.merge({
      show:    %w(~/access-control.writer),
      index:   %w(~/access-control.writer),
      create:  %w(~/access-control.writer),
      update:  %w(~/access-control.writer),
      destroy: %w(~/access-control.writer)
    })
  end

end
