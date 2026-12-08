require 'rails_helper'

# Samedis-care/samedis-care-issues#4063: registering with an address that already has an account
# answered "email Het emailadres is al geregistreerd voor toegang." in Dutch. Devise's validatable
# and our own uniqueness validation both refuse the address, and both messages must be the
# sentence alone (User::FULL_SENTENCE_ERRORS).
RSpec.describe 'registration error messages', type: :request do
  let(:sfx) { SecureRandom.hex(4) }
  let(:app_name) { "registration-errors-#{sfx}" }
  let(:email) { "registration-errors-#{sfx}@example.com" }
  let(:password) { 'correct-horse-battery-staple-9' }
  let(:registration) do
    { email:, email_confirmation: email, password:, password_confirmation: password,
      first_name: 'Reg', last_name: 'Istration' }
  end

  before do
    Actors::App.create!(name: app_name)
    # confirmed: /register signs an unconfirmed account up again (User.new_with_session)
    User.new(**registration.except(:email_confirmation)).tap(&:skip_confirmation!).save!
  end

  after do
    User.where(email:).each(&:destroy)
    Actors::App.where(name: app_name).delete_all
  end

  it 'refuses a registered address with the Dutch sentence alone' do
    post "/api/v1/#{app_name}/register", params: registration.merge(locale: 'nl'), as: :json

    expect(response.parsed_body.dig('meta', 'msg', 'message')).to eq('Het emailadres is al geregistreerd voor toegang.')
  end
end
