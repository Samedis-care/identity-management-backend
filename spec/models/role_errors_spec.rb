require 'rails_helper'

# Samedis-care/samedis-care-issues#4053: a role without a title was refused with "Title Titel darf
# nicht leer sein." in German. Role's title and description messages are full sentences that
# already name the field, so no attribute name goes in front of them (config/locales/error_formats.rb).
RSpec.describe Role, '#errors' do
  let(:sfx) { SecureRandom.hex(4) }
  let(:app) { Actors::App.create!(name: "role-messages-app-#{sfx}") }

  it 'refuses a role without a title with the German sentence alone' do
    role = described_class.new(app: app.name, title: '')
    role.validate

    expect(I18n.with_locale(:de) { role.errors.full_messages_for(:title) }).to eq(['Titel darf nicht leer sein.'])
  end

  I18n.available_locales.each do |locale|
    %i[title description].each do |attribute|
      it "renders the #{locale} #{attribute} message without the attribute name" do
        role = described_class.new
        role.errors.add attribute, :blank

        I18n.with_locale(locale) do
          expect(role.errors.full_messages).to eq(role.errors.messages[attribute])
        end
      end
    end
  end
end
