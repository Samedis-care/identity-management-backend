require 'rails_helper'

# Regression cover for Samedis-care/samedis-care-issues#2675: an invited user's
# tenant candos were intermittently missing for a separately minted token. The
# E2E trace showed two requests writing User#tenants_cached milliseconds apart:
# a GET that had just recomputed the candos stored the correct snapshot, then
# the invite acceptance -- holding candos it memoized before its own new
# Actors::Mapping -- overwrote it with the tenant but no candos. That stale
# snapshot then served every request until the cache expired.
RSpec.describe User, '#tenants snapshot' do
  let(:sfx) { SecureRandom.hex(4) }
  let(:email) { "snapshot-#{sfx}@tenants-snapshot-spec.test" }

  let!(:app) { Actors::App.create!(name: "snapshot-app-#{sfx}") }
  let!(:functionality) do
    Functionality.create!(
      app: app.name,
      module: "snapshottest#{sfx}",
      ident: 'reader',
      title: 'Snapshot Test',
      description: 'Snapshot Test'
    )
  end
  let!(:role) do
    Role.create!(name: "snapshot-role-#{sfx}", app: app.name, functionality_ids: [functionality.id])
  end

  let!(:tenant) { Actors::Tenant.create!(name: "snapshot-tenant-#{sfx}") }
  let!(:organization) { Actors::Organization.create!(name: "org#{sfx}", parent: tenant) }
  let!(:tenant_profiles) { Actors::Ou.create!(name: 'tenant_profiles', parent: organization) }
  let!(:group) do
    Actors::Group.create!(name: "snapshot-group-#{sfx}", parent: tenant_profiles, system: true, role_ids: [role.id])
  end

  let!(:user) do
    described_class.new(
      email: email,
      email_confirmation: email,
      first_name: 'Snapshot',
      last_name: 'Race',
      password: 'Sup3rSecret!123',
      password_confirmation: 'Sup3rSecret!123'
    ).tap do |u|
      u.skip_confirmation!
      u.save!
    end
  end
  let!(:user_actor) { user.actor }

  let(:cando) { "#{functionality.app}/#{functionality.module}.#{functionality.ident}" }

  after do
    Actors::Mapping.where(map_actor: user_actor).delete_all
    Actor.where(:parent_ids.in => [tenant.id]).delete_all
    user_actor&.delete
    user.delete
    tenant.delete
    role.delete
    functionality.delete
    app.delete
  end

  def persisted_snapshot_entry
    raw = described_class.collection.find(_id: user.id).first
    (raw['tenants_cached'] || []).detect { |t| t['id'] == tenant.id.to_s }
  end

  # The invite-accepting request: it loads the user and memoizes the candos
  # before the new mapping exists.
  def stale_request
    described_class.find(user.id).tap(&:candos)
  end

  it 'keeps the snapshot of a request that read the new candos when a stale request finishes later' do
    stale = stale_request
    group.map_into!(user_actor)

    # A GET racing the acceptance: recomputes the candos and caches the
    # correct snapshot.
    fresh_tenants = described_class.find(user.id).tenants
    expect(fresh_tenants.detect { |t| t[:id] == tenant.id.to_s }[:candos]).to include(cando)

    # The acceptance finishes its own #tenants from the old memo.
    stale_tenants = stale.tenants

    # The stale request still answers from its own snapshot ...
    expect(stale_tenants.detect { |t| t[:id] == tenant.id.to_s }[:candos]).to eq([])
    # ... but does not cache it over the correct one.
    expect(persisted_snapshot_entry['candos']).to include(cando)
    expect(described_class.find(user.id).tenants.detect { |t| t['id'] == tenant.id.to_s }['candos']).to include(cando)
  end

  it 'does not cache a stale snapshot after the mapping invalidated the candos' do
    stale = stale_request
    group.map_into!(user_actor)

    stale.tenants

    expect(described_class.collection.find(_id: user.id).first['tenants_cached']).to be_nil
    expect(described_class.find(user.id).tenants.detect { |t| t[:id] == tenant.id.to_s }[:candos]).to include(cando)
  end

  it 'still caches the snapshot of a request whose candos are current' do
    group.map_into!(user_actor)

    # Recomputes the candos in this request (microsecond Time in memory,
    # millisecond Time in MongoDB) and must still match its own write.
    described_class.find(user.id).tenants

    expect(persisted_snapshot_entry['candos']).to include(cando)
    expect(described_class.collection.find(_id: user.id).first['tenants_cached_at']).to be_present
  end

  it 'serves the cached snapshot to the next request without recomputing it' do
    group.map_into!(user_actor)
    described_class.find(user.id).tenants

    cached_at = described_class.collection.find(_id: user.id).first['tenants_cached_at']

    expect(described_class.find(user.id).tenants.detect { |t| t['id'] == tenant.id.to_s }['candos']).to include(cando)
    expect(described_class.collection.find(_id: user.id).first['tenants_cached_at']).to eq(cached_at)
  end
end
