require 'rails_helper'

# Samedis-care/samedis-care-issues#3918: a role without a title raised
# NoMethodError in safe_name! (nil.to_slug) and the API answered 500.
RSpec.describe Role, '#valid?', :aggregate_failures do
  let(:sfx) { SecureRandom.hex(4) }
  let!(:app) { Actors::App.create!(name: "blank-title-app-#{sfx}") }

  it 'is invalid instead of raising when title and name are missing' do
    role = described_class.new(app: app.name, title_translations: {}, description_translations: { de: 'probe' })
    expect { role.validate }.not_to raise_error
    expect(role).not_to be_valid
    expect(role.errors[:title]).to be_present
  end

  it 'is invalid for an empty title string' do
    role = described_class.new(app: app.name, title: '')
    expect(role).not_to be_valid
    expect(role.errors[:title]).to be_present
  end

  it 'still derives the name from the title' do
    role = described_class.new(app: app.name, title: 'My Role')
    expect(role.tap(&:validate).name).to eq('my-role')
  end

  # rubocop:disable RSpec/ExampleLength
  it 'keeps a stored role with a blank title saveable when the title is untouched' do
    role = described_class.new(app: app.name, title: 'Stored')
    role.save!
    described_class.collection.update_one({ _id: role.id }, { '$set' => { 'title' => { 'en' => '' } } })
    role = described_class.find(role.id)
    role.description = 'changed'
    expect(role).to be_valid
    role.title = '  '
    expect(role).not_to be_valid
  end
  # rubocop:enable RSpec/ExampleLength
end
