require 'rails_helper'

# Samedis-care/samedis-care-issues#4063: creating a functionality through the API with a module and
# identifier that already exist in the app answered 500 "Datenbankfehler". The record is built from
# the app's functionalities, so only actors_app is set, and app (the uniqueness scope) was filled in
# before_save, after validation. The uniqueness check looked for app nil, found nothing, and the
# unique index refused the insert. Module and identifier were slugged there too, so "Read" passed
# the check against an existing "read".
RSpec.describe 'Functionality validation through the API' do
  let(:sfx) { SecureRandom.hex(4) }
  let(:password) { 'Sup3rSecret!123' }
  let!(:app_actor) { Actors::App.create!(name: "functionality-api-#{sfx}") }

  let(:user) do
    _user = User.new(
      email: "functionality-api-#{sfx}@test.local", first_name: 'Spec', last_name: 'Probe', password:,
      password_confirmation: password
    )
    _user.email_confirmation = _user.email
    _user.skip_confirmation!
    _user.save!
    _user
  end

  let(:token) do
    Doorkeeper::AccessToken.create!(resource_owner_id: user.id, expires_in: 3600, scopes: 'api', im_app: app_actor.name)
  end

  # the caller holds the admin candos; this spec is about validation, not authorization
  before { allow_any_instance_of(User).to receive(:cando_any?).and_return(true) } # rubocop:disable RSpec/AnyInstance

  after do
    # set_locale sets I18n.locale for the request and leaves it set on the test thread
    I18n.locale = I18n.default_locale
    Functionality.where(actors_app_id: app_actor.id).delete_all
    Doorkeeper::AccessToken.where(resource_owner_id: user.id).delete_all
    AccountActivity.where(user_id: user.id).delete_all
    Actor.where(_id: user.actor_id).delete_all
    user.delete
    app_actor.delete
  end

  def taken = 'Es gibt in der Anwendung bereits eine Funktionalität zum gewählten Modul mit diesem Identifikator.'

  def headers = { 'Authorization' => "Bearer #{token.token}", 'Accept-Language' => 'de' }

  def post_functionality(**attributes)
    post "/api/v1/apps/#{app_actor.id}/functionalities",
         params: { data: { title: 'Read', description: 'Read', **attributes } }, headers:, as: :json
  end

  def patch_functionality(functionality, **attributes)
    patch "/api/v1/apps/#{app_actor.id}/functionalities/#{functionality.id}",
          params: { data: attributes }, headers:, as: :json
  end

  def answer = [response.status, response.parsed_body.dig('meta', 'msg', 'message')]

  def saved = Functionality.where(actors_app_id: app_actor.id).pluck(:app, :module, :ident)

  it 'creates a functionality with the app filled in' do
    post_functionality(module: 'mod', ident: 'read')

    expect([response.status, saved]).to eq([200, [[app_actor.name, 'mod', 'read']]])
  end

  context 'when the module and identifier exist in the app' do
    before { post_functionality(module: 'mod', ident: 'read') }

    it 'refuses a second one with the sentence alone' do
      post_functionality(module: 'mod', ident: 'read')

      expect(answer).to eq([400, taken])
    end

    it 'refuses one that is only spelled differently' do
      post_functionality(module: 'Mod', ident: 'Read')

      expect(answer).to eq([400, taken])
    end

    it 'refuses changing another functionality to it' do
      patch_functionality(Functionality.create!(actors_app: app_actor, module: 'mod', ident: 'write'), ident: 'Read')

      expect(answer).to eq([400, taken])
    end
  end

  it 'refuses a blank identifier with a translated message' do
    post_functionality(module: 'mod', ident: '')

    expect(answer).to eq([400, 'Identifikator darf nicht leer sein.'])
  end

  # it used to pass the check and be saved as an empty identifier
  it 'refuses an identifier with nothing left as a slug' do
    post_functionality(module: 'mod', ident: '!!!')

    expect(answer).to eq([400, 'Identifikator darf nicht leer sein.'])
  end

  it 'refuses a blank module with a translated message' do
    post_functionality(module: '', ident: 'read')

    expect(answer).to eq([400, 'Modul darf nicht leer sein.'])
  end
end
