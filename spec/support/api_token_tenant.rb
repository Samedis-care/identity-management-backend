# A real app and tenant for the API token specs (Samedis-care/samedis-care-issues#3940):
# profiles with roles, a user holding access-control.writer, one holding only
# access-control.reader, and a role only the token gets.
RSpec.shared_context 'with an API token tenant' do
  let(:sfx) { SecureRandom.hex(4) }
  let(:password) { 'Sup3rSecret!123' }

  # ensure_defaults! creates the tenants container
  let!(:im_app) { Actors::App.create!(name: "apitok-#{sfx}").tap(&:ensure_defaults!) }

  def api_token_functionality(mod, ident)
    title = "#{mod} #{ident}"
    Functionality.create!(app: im_app.name, module: mod, ident:, title:, description: title)
  end

  def api_token_role(name, *functionalities)
    Role.create!(name: "#{name}-#{sfx}", app: im_app.name, functionality_ids: functionalities.map(&:id))
  end

  let!(:writer_functionality) { api_token_functionality('access-control', 'writer') }
  let!(:reader_functionality) { api_token_functionality('access-control', 'reader') }
  let!(:sync_functionality) { api_token_functionality('inventories', 'reader') }
  let!(:admin_functionality) { api_token_functionality('tenant', 'admin') }

  let!(:writer_role) { api_token_role('writer', writer_functionality, reader_functionality) }
  let!(:reader_role) { api_token_role('reader', reader_functionality) }
  let!(:sync_role) { api_token_role('sync', sync_functionality) }
  # a role of the app that no group of this tenant's organization has
  let!(:foreign_role) { api_token_role('foreign', admin_functionality) }

  let!(:tenant) { Actors::Tenant.create!(name: "apitok-tenant-#{sfx}", parent: im_app.container_tenants) }
  let!(:organization) do
    tenant.organization || Actors::Organization.create!(name: "org#{sfx}", parent: tenant)
  end
  let!(:profiles_ou) { Actors::Ou.create!(name: "profiles#{sfx}", title: 'Profiles', parent: organization) }

  def api_token_group(name, role)
    Actors::Group.create!(name: "#{name}#{sfx}", title: name, parent: profiles_ou, system: true, role_ids: [role.id])
  end

  let!(:writer_group) { api_token_group('writers', writer_role) }
  let!(:reader_group) { api_token_group('readers', reader_role) }
  let!(:sync_group) { api_token_group('sync', sync_role) }

  def api_token_user(name)
    User.new(
      email: "#{name}-#{sfx}@api-token-spec.test", first_name: name.capitalize, last_name: 'Spec',
      password:, password_confirmation: password
    ).tap do |u|
      u.email_confirmation = u.email
      u.skip_confirmation!
      u.save!
    end
  end

  let!(:writer) { api_token_user('writer').tap { writer_group.map_into!(it) } }
  let!(:reader) { api_token_user('reader').tap { reader_group.map_into!(it) } }

  def person_token(user)
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, expires_in: 3600, scopes: 'api', im_app: im_app.name)
  end

  def bearer(token) = { 'Authorization' => "Bearer #{token.is_a?(String) ? token : token.token}" }

  # expires_at is read-only on the model, #set silently skips it
  def move_expiry(api_token, time)
    ApiToken.where(_id: api_token.id).update_all(expires_at: time)
    api_token.reload
  end

  def create_api_token(role_ids: [sync_role.id], expires_at: 30.days.from_now, created_by: writer, name: 'Sync')
    ApiToken.new(tenant_id: tenant.id, app: im_app.name, created_by:, name:, expires_at:).tap do |api_token|
      api_token.role_ids = role_ids
      api_token.save!
    end
  end

  after do
    I18n.locale = I18n.default_locale
    user_ids = User.where(email: /@api-token-spec\.test\z/).pluck(:_id)
    api_token_ids = ApiToken.where(app: im_app.name).pluck(:_id).map(&:to_s)
    Doorkeeper::AccessToken.or({ :resource_owner_id.in => user_ids }, { :im_api_token_id.in => api_token_ids })
                           .delete_all
    AccountActivity.or({ :user_id.in => user_ids }, { app: im_app.name }).delete_all
    ApiToken.where(app: im_app.name).delete_all
    Actor.where(:_id.in => User.where(:_id.in => user_ids).pluck(:actor_id)).delete_all
    User.where(:_id.in => user_ids).delete_all
    Actor.where(:parent_ids.in => [im_app.id]).delete_all
    im_app.delete
    Role.where(app: im_app.name).delete_all
    Functionality.where(app: im_app.name).delete_all
  end
end
