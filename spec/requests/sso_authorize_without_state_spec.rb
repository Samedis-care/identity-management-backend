require 'rails_helper'

# Samedis-care/samedis-care-issues#4104: link previews of chat and mail clients
# fetch a bare SSO link (no state, no app). That answered 500; it names no app
# to return to, so it now goes to the identity-management login page.
RSpec.describe 'SSO authorize without state' do
  let(:sfx) { SecureRandom.hex(4) }
  let(:domain) { "sso-bare-#{sfx}.example.com" }

  # no host and no issuer_url, so saving triggers no OIDC discovery request; the
  # host for the authorize redirect is set afterwards, bypassing the callbacks
  let!(:provider) do
    CustomAuthProvider.create!(domain:, client_id: 'samedis-client', client_secret: 'secret')
                      .tap { |p| p.set(host: 'idp.example.com') }
  end

  # production always has it (Actors::App.ensure_im_app!), the test database not necessarily
  let!(:im_app) do
    Actors::App.create!(name: 'identity-management') unless Actors::App.named('identity-management').exists?
  end

  before do
    # User.per_app_settings and User.app_settings memoize per process
    User.instance_variable_set(:@auth_redirects, nil)
    User.instance_variable_set(:@app_settings, nil)
  end

  after do
    provider.delete
    im_app&.delete
  end

  it 'redirects a bare link to the identity-management login page' do
    get "/api/v1/users/auth/#{domain}"

    expect(response).to redirect_to(User.redirect_url_login('identity-management'))
  end

  it 'does not send a bare link to the provider' do
    get "/api/v1/users/auth/#{domain}"

    expect(response.location).not_to include('idp.example.com')
  end
end
