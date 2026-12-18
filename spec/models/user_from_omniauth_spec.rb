require 'rails_helper'

# Samedis-care/samedis-care-issues#2369 (nOAuth): a social login whose email the provider does not
# vouch for must never find or open an account by that email -- only by the linked provider user id.
RSpec.describe User, '.from_omniauth' do
  let(:sfx) { SecureRandom.hex(4) }
  let(:email) { "victim-#{sfx}@customer-#{sfx}.test" }
  let(:oid) { SecureRandom.uuid }
  let(:password) { 'correct-horse-battery-staple-9' }
  let(:created_emails) { [email] }

  def auth(uid: oid, mail: email, provider: 'microsoft_graph')
    OmniAuth::AuthHash.new(
      provider:, uid:,
      info: { email: mail, first_name: 'Social', last_name: 'User' },
      credentials: { token: 't', expires: false }
    )
  end

  def create_user(address, **attrs)
    created_emails << address
    described_class.create!(email: address, first_name: 'Ex', last_name: 'Isting', password:,
                            password_confirmation: password, confirmed_at: Time.current, **attrs)
  end

  after { described_class.where(:email.in => created_emails).each(&:destroy) }

  context 'with an untrusted email' do
    it 'refuses an existing account that is not linked to the login (account takeover)' do
      victim = create_user(email)

      user = described_class.from_omniauth(auth, email_trusted: false)

      expect(user).not_to be_persisted
      expect(user.errors[:email]).to include(I18n.t('errors.email.social_unverified'))
      expect(victim.reload.uid).to be_nil
    end

    it 'does not open a new account for the email' do
      user = described_class.from_omniauth(auth, email_trusted: false)

      expect(user.errors[:email]).to include(I18n.t('errors.email.social_unverified'))
      expect(described_class.where(email:).count).to eq(0)
    end

    it 'signs in the account linked to the provider user id' do
      linked = create_user(email, provider: 'microsoft_graph', uid: oid)

      expect(described_class.from_omniauth(auth, email_trusted: false)).to eq(linked)
    end

    it 'signs in the linked account even when the provider now sends another email' do
      linked = create_user(email, provider: 'microsoft_graph', uid: oid)
      other = "other-#{sfx}@elsewhere.test"
      created_emails << other

      user = described_class.from_omniauth(auth(mail: other), email_trusted: false)

      expect(user).to eq(linked)
      expect(user.reload.email).to eq(email)
    end

    # until #2369 the native Microsoft login stored sub; it now stores oid and keeps sub as legacy id
    it 'signs in an account linked by the legacy native sub and relinks it to the oid' do
      linked = create_user(email, provider: 'microsoft_graph', uid: "pairwise-#{sfx}")
      native = OpenStruct.new(provider: 'microsoft_graph', uid: oid,
                              extra: OpenStruct.new(legacy_uids: ["pairwise-#{sfx}"]),
                              info: OpenStruct.new(email:), credentials: OpenStruct.new(token: nil))

      expect(described_class.from_omniauth(native, email_trusted: false)).to eq(linked)
      expect(linked.reload.uid).to eq(oid)
    end

    it 'matches a personal Microsoft account stored by its Graph id with the oid of its token' do
      puid = SecureRandom.hex(8)
      linked = create_user(email, provider: 'microsoft_graph', uid: puid)
      token_oid = "00000000-0000-0000-#{puid[0, 4]}-#{puid[4, 12]}"

      expect(described_class.from_omniauth(auth(uid: token_oid), email_trusted: false)).to eq(linked)
    end

    it 'does not take the link of another provider' do
      create_user(email, provider: 'google_oauth2', uid: oid)

      expect(described_class.from_omniauth(auth, email_trusted: false)).not_to be_persisted
    end

    it 'picks the most recently used of several accounts with the same link' do
      create_user(email, provider: 'microsoft_graph', uid: oid, current_sign_in_at: 2.days.ago)
      recent = create_user("second-#{sfx}@customer-#{sfx}.test", provider: 'microsoft_graph', uid: oid,
                                                                  current_sign_in_at: 1.hour.ago)

      expect(described_class.from_omniauth(auth(mail: nil), email_trusted: false)).to eq(recent)
    end
  end

  context 'with a trusted email' do
    it 'links an existing account by email, as before' do
      existing = create_user(email)

      user = described_class.from_omniauth(auth, email_trusted: true)

      expect(user).to eq(existing)
      expect(user.reload.uid).to eq(oid)
    end

    it 'opens a new account linked to the provider user id' do
      user = described_class.from_omniauth(auth, email_trusted: true)

      expect(user).to be_persisted
      expect([user.provider, user.uid]).to eq(['microsoft_graph', oid])
    end

    it 'keeps the existing link when the login has no user id' do
      existing = create_user(email, provider: 'microsoft_graph', uid: oid)

      described_class.from_omniauth(auth(uid: nil), email_trusted: true)

      expect(existing.reload.uid).to eq(oid)
    end
  end
end
