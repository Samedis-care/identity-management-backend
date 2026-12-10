require 'rails_helper'

# Samedis-care/samedis-care-issues#4063: validation messages that are full sentences got the
# attribute name in front of them ("Ident Es gibt in der Anwendung bereits eine Funktionalität …",
# "email Het emailadres is al geregistreerd voor toegang."). Their attributes also get fragments
# such as "can't be blank", so these errors are added with `full_sentence: true`, or listed in
# User::FULL_SENTENCE_ERRORS where Devise adds them (config/initializers/active_model_error_format.rb).
# Actor#parent_id only gets the one sentence and has a format of its own (config/locales/error_formats.rb).
RSpec.describe 'full-sentence error messages' do # rubocop:disable RSpec/DescribeClass -- covers several models
  let(:sfx) { SecureRandom.hex(4) }

  # Builds and validates the record in the locale, as a request in that locale would: messages
  # added as strings are translated when they are added. Every full message that ends with the
  # sentence must be the sentence itself, so a copy with the attribute name in front fails too
  # (Devise adds some of these errors a second time).
  shared_examples 'a full sentence' do |attribute, key, **values|
    I18n.available_locales.each do |locale|
      it "renders #{key} in #{locale} without the attribute name" do
        I18n.with_locale(locale) do
          sentence = I18n.t(key, **values)
          endings = invalid_record.errors.full_messages_for(attribute).grep(/#{Regexp.escape(sentence)}\z/)
          expect(endings.uniq).to eq([sentence])
        end
      end
    end
  end

  context 'with an app' do
    let!(:app) { Actors::App.create!(name: "full-sentence-app-#{sfx}") }

    after do
      Functionality.where(app: app.name).delete_all
      Content.where(app: app.name).delete_all
      app.delete
    end

    context 'when a functionality with the module and identifier exists' do
      before { Functionality.create!(app: app.name, module: 'mod', ident: 'ident') }

      def invalid_record = Functionality.new(app: app.name, module: 'mod', ident: 'ident').tap(&:validate)

      it_behaves_like 'a full sentence', :ident, 'mongoid.errors.models.functionality.attributes.ident.taken'

      it 'refuses it with the German sentence alone' do
        expect(I18n.with_locale(:de) { invalid_record.errors.full_messages }).to eq(
          ['Es gibt in der Anwendung bereits eine Funktionalität zum gewählten Modul mit diesem Identifikator.']
        )
      end
    end

    context 'when content with the name and version exists' do
      before { Content.create!(app: app.name, name: 'tos', version: 1, content: 'x') }

      def invalid_record = Content.new(app: app.name, name: 'tos', version: 1, content: 'x').tap(&:validate)

      it_behaves_like 'a full sentence', :name, 'mongoid.errors.models.content.attributes.name.uniqueness'
    end

    def blank_ident_messages
      I18n.available_locales.index_with do |locale|
        I18n.with_locale(locale) do
          Functionality.new(app: app.name, module: 'mod', ident: '').tap(&:validate).errors.full_messages_for(:ident)
        end
      end
    end

    it 'keeps the attribute name in front of a fragment on the same attribute' do
      expect(blank_ident_messages).to eq(
        en: ['Identifier must not be empty.'], de: ['Identifikator darf nicht leer sein.'],
        fr: ['Identifiant ne doit pas être vide.'], nl: ['Identifier mag niet leeg zijn.'],
        ru: ['Идентификатор не должен быть пустым.']
      )
    end
  end

  context 'with a tenant' do
    let!(:tenant) { Actors::Tenant.create!(name: "full-sentence-#{sfx}") }
    let!(:organization) { Actors::Organization.create!(name: "org#{sfx}", parent: tenant) }
    let!(:ou) { Actors::Ou.create!(name: 'ward', parent: organization) }

    after do
      Actor.where(:parent_ids.in => [tenant.id]).delete_all
      tenant.delete
    end

    context 'when an OU with the name exists on the level' do
      def invalid_record = Actors::Ou.new(name: 'ward', parent: organization).tap(&:validate)

      it_behaves_like 'a full sentence', :name, 'mongoid.errors.models.actor.attributes.name.uniqueness', value: 'ward'

      it 'refuses it with the French sentence alone' do
        expect(I18n.with_locale(:fr) { invalid_record.errors.full_messages }).to eq(
          ['Le nom sélectionné "ward" existe déjà dans ce niveau.']
        )
      end
    end

    context 'when the name has no characters left as a slug' do
      def invalid_record = Actors::Ou.new(name: '---', parent: organization).tap(&:validate)

      it_behaves_like 'a full sentence', :name, 'errors.actor.name_is_invalid'
    end

    context 'when a node is moved below itself' do
      let!(:child) { Actors::Ou.create!(name: 'bed', parent: ou) }

      def invalid_record = Actors::Ou.find(ou.id).tap { it.parent = child }.tap(&:validate)

      it_behaves_like 'a full sentence', :parent_id, 'mongoid.errors.models.actor.attributes.parent_id.invalid'
    end

    it "keeps the attribute name in front of a tenant name's fragment" do
      tenant = Actors::Tenant.new
      tenant.errors.add(:name, :contains_html_tags)

      expect(I18n.with_locale(:de) { tenant.errors.full_messages }).to eq(['Name darf keine HTML-Tags enthalten'])
    end
  end

  context 'with a user' do
    let(:email) { "full-sentence-#{sfx}@example.com" }
    let(:password) { 'correct-horse-battery-staple-9' }

    after { User.where(email: /\Afull-sentence-#{sfx}@/).each(&:destroy) }

    def build_user(**attributes)
      User.new(email:, first_name: 'Full', last_name: 'Sentence', password:, password_confirmation: password,
               **attributes)
    end

    def create_user
      build_user.tap(&:skip_confirmation_notification!).tap(&:save!)
    end

    context 'without an email address' do
      def invalid_record = build_user(email: '').tap(&:validate)

      it_behaves_like 'a full sentence', :email, 'mongoid.errors.models.user.attributes.email.blank'
    end

    context 'with an invalid email address' do
      def invalid_record = build_user(email: 'not-an-address').tap(&:validate)

      it_behaves_like 'a full sentence', :email, 'mongoid.errors.models.user.attributes.email.syntax'
    end

    context 'when the email address is registered' do
      before { create_user }

      def invalid_record = build_user.tap(&:validate)

      it_behaves_like 'a full sentence', :email, 'mongoid.errors.models.user.attributes.email.taken'

      it 'refuses it with the Dutch sentence alone' do
        expect(I18n.with_locale(:nl) { invalid_record.errors.full_messages.uniq }).to eq(
          ['Het emailadres is al geregistreerd voor toegang.']
        )
      end
    end

    context 'when the email domain is blacklisted' do
      let(:domain) { "full-sentence-#{sfx}.test" }
      let(:email) { "full-sentence-#{sfx}@#{domain}" }

      before { EmailBlacklist.create!(domain: domain, active: true) }
      after { EmailBlacklist.where(domain: domain).delete_all }

      def invalid_record = build_user.tap(&:validate)

      it_behaves_like 'a full sentence', :email, 'errors.email.blacklisted'
    end

    context 'when the account is confirmed again' do
      let!(:user) { create_user.tap(&:confirm) }

      def invalid_record = User.find(user.id).tap(&:confirm)

      it_behaves_like 'a full sentence', :email, 'mongoid.errors.models.user.attributes.email.already_confirmed'
    end

    context 'without the password repeated' do
      def invalid_record = build_user(password_confirmation: '').tap(&:validate)

      it_behaves_like 'a full sentence', :password_confirmation,
                      'mongoid.errors.models.user.attributes.password_confirmation.blank'
    end

    it 'keeps the attribute name in front of a different password repeat' do
      user = build_user(password_confirmation: "#{password}-typo").tap(&:validate)

      expect(I18n.with_locale(:de) { user.errors.full_messages_for(:password_confirmation) }).to eq(
        ['Passwortwiederholung ist ungültig.']
      )
    end

    it 'keeps the attribute name in front of a blank first name' do
      user = build_user(first_name: '').tap(&:validate)

      expect(I18n.with_locale(:de) { user.errors.full_messages_for(:first_name) })
        .to eq(['Vorname darf nicht leer sein.'])
    end

    it "keeps the attribute name in front of Devise's invalid email address" do
      user = build_user(email: 'no address').tap(&:validate)

      expect(user.errors.full_messages_for(:email)).to include('email is invalid')
    end

    it 'leaves full_sentence out of the error details', :aggregate_failures do
      user = build_user(password_confirmation: '').tap(&:validate)

      expect(user.errors.details[:password_confirmation]).to include({ error: :blank })
      expect(user.errors).to be_added(:password_confirmation, :blank)
    end
  end
end
