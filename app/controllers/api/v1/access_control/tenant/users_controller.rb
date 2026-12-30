class Api::V1::AccessControl::Tenant::UsersController < Api::V1::JsonApiController
  include ApiTokenAccess

  skip_before_action :authorize
  before_action :tenant_authorize

  # Samedis-care/samedis-care-issues#3940: a sync integration withdraws a staff
  # member's access with its API token.
  allow_api_token destroy: 'invitations.writer'

  PAGE_LIMIT = 20
  PAGE_LIMIT_MAX = 50

  MODEL_BASE = User
  MODEL = User.available
  MODEL_OVERVIEW = User.available
  SERIALIZER = TenantUserAccessSerializer
  OVERVIEW_SERIALIZER = TenantUserAccessOverviewSerializer

  SWAGGER = {
    tag: 'Access Control',
    name: 'Tenant User',
    header: 'Manage user access control for a tenant',
    action_suffix: 'authorized groups'
  }

  PERMIT_UPDATE = [{ access_group_ids: [] }].freeze

  undef_method :create

  def index
    super do |records,opts|
      records = records.collect do |user|
        user.tenant_context = tenant_id
        user
      end
      opts[:meta] ||= {}
      # opts[:meta][:access_groups] = ::AccessControl.for_tenant(tenant_id)
      [records,opts]
    end
  end

  def show
    super do |records,opts|
      opts[:meta] ||= {}
      # opts[:meta][:access_groups] = ::AccessControl.for_tenant(tenant_id)
      [records,opts]
    end
  end

  def update
    super do |records,opts|
      opts[:meta] ||= {}
      # opts[:meta][:access_groups] = ::AccessControl.for_tenant(tenant_id)
      [records,opts]
    end
  end

  def destroy
    return destroy_by_api_token if api_token_request?

    raise if params_json_api[:id].eql?(current_user.id)
    # special case, user won't be deleted but this removes current access
    # for this tenant
    record = record_update
    record.access_group_ids = []
    record.save(validate: false)
    check_for_errors(record) || return
    render_serialized_record(record: record)
  end

  private

  # Somebody who manages the tenant's access stays: a token, or whoever got hold
  # of its key, must not be able to lock the tenant out.
  # The answer carries no user data.
  def destroy_by_api_token
    record = record_update
    if current_api_token.access_control_writer?(record)
      return render_jsonapi_error(I18n.t('auth.error.api_token_protected_user'), 'api_token_protected_user', 403)
    end

    record.access_group_ids = []
    record.save(validate: false)
    check_for_errors(record) || return
    AccountActivity.log_api_token!(current_api_token, AccountActivity::EVENT_API_TOKEN_REMOVED_USER,
                                   access_token: api_token_access_token, target_user: record,
                                   ip: request.remote_ip.to_s.to_utf8.presence)
    render_jsonapi_msg({ success: true })
  end

  def model_index
    self.class::MODEL_OVERVIEW.of_tenant_id(tenant_id).set_field_map({ access_group_ids: "tenant_access_group_ids.#{tenant_id}" })
  end
  def model_show
    self.class::MODEL.of_tenant_id(tenant_id)
  end

  def record_show
    user = super
    user.tenant_context = tenant_id
    user
  end

  def record_update
    record_show
  end

  # return the tenant_id from filter[tenant_id] if the current_user is member of that tenant
  def tenant_id
    return current_tenant_id if api_token_request?

    (current_user.tenants.pluck(:id) & [params_json_api[:tenant_id]]).first || raise("MISSING_TENANT_ID")
  end

  def json_api_permits
    super + [:tenant_id]
  end

  # invitations.writer on destroy is to remove users from a tenant previously auto joined via invite
  def cando
    CANDO.merge({
      index:   %w(~/access-control.reader identity-management/apps.admin),
      show:    %w(~/access-control.reader identity-management/apps.admin),
      update:  %w(~/invitations.writer ~/access-control.writer identity-management/apps.admin),
      destroy: %w(~/invitations.writer ~/access-control.writer identity-management/apps.admin)
    })
  end

end
