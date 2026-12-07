require 'rails_helper'

# db:seed creates every app of config/apps through seed_app!, the identity-management app included, before
# ensure_im_app! runs. So seed_app! is where a fresh app gets its login theme
# (Samedis-care/samedis-care-issues#4055, #4064).
RSpec.describe Actors::App, '.seed_app!', :aggregate_failures do
  let(:collection) { described_class.collection }
  let(:aside_name) { 'identity-management-aside-spec' }

  def stored_config(name)
    collection.find(name:).first['config']
  end

  # The test database may already hold an IM app. It is renamed for the example and restored afterwards,
  # so the example can create the app as a fresh db:seed does.
  around do |example|
    moved = collection.update_one({ name: 'identity-management' }, { '$set' => { name: aside_name } }).modified_count
    begin
      example.run
    ensure
      collection.delete_many(name: 'identity-management')
      collection.update_one({ name: aside_name }, { '$set' => { name: 'identity-management' } }) if moved.positive?
    end
  end

  context 'when the identity-management app does not exist yet' do
    it 'creates it with the IM login theme and the seed locales' do
      described_class.seed_app!('identity-management')

      config = stored_config('identity-management')
      expect(config.dig('theme', 'primary', 'main')).to eq('#00788A')
      expect(config.dig('theme', 'secondary', 'main')).to eq('#002D50')
      expect(config['locales']).to eq(described_class::SEED_LOCALES)
    end
  end

  context 'when the identity-management app exists without a theme' do
    it 'leaves its config as it is' do
      described_class.create!(name: 'identity-management', config: { locales: %w(de-DE) })

      described_class.seed_app!('identity-management')

      config = stored_config('identity-management')
      expect(config).not_to have_key('theme')
      expect(config['locales']).to eq(%w(de-DE))
    end
  end

  context 'with another app' do
    let(:name) { "seed-app-spec-#{SecureRandom.hex(3)}" }

    after { collection.delete_many(name:) }

    it 'creates it with the IM login theme and the seed locales' do
      described_class.seed_app!(name)

      config = stored_config(name)
      expect(config['locales']).to eq(described_class::SEED_LOCALES)
      expect(config.dig('theme', 'primary', 'main')).to eq('#00788A')
      expect(config.dig('theme', 'secondary', 'main')).to eq('#002D50')
      expect(config.dig('theme', 'components_care', 'ui_kit', 'action_button', 'background_color')).to eq('#00788A')
    end

    it 'leaves the config of an existing app as it is' do
      described_class.create!(name:, config: { locales: %w(de-DE) })

      described_class.seed_app!(name)

      config = stored_config(name)
      expect(config).not_to have_key('theme')
      expect(config['locales']).to eq(%w(de-DE))
    end
  end
end
