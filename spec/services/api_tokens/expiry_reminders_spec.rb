require 'rails_helper'

RSpec.describe ApiTokens::ExpiryReminders do
  include_context 'with an API token tenant'

  let(:deliveries) { ActionMailer::Base.deliveries }
  # a second access control writer who did not create the token
  let!(:other_writer) { api_token_user('other').tap { writer_group.map_into!(it) } }
  let!(:api_token) do
    move_expiry(create_api_token(expires_at: 30.days.from_now, created_by: reader), 10.days.from_now)
  end

  before { deliveries.clear }

  after { deliveries.clear }

  it 'mails the creator and every access control writer of the tenant' do
    described_class.new.call

    expect(deliveries.flat_map(&:to)).to contain_exactly(reader.email, writer.email, other_writer.email)
  end

  it 'names the token and its expiry in the mail' do
    described_class.new.call

    expect(deliveries.first.subject).to include(api_token.name, I18n.l(api_token.reload.expires_at.to_date))
  end

  it 'sends each reminder once' do
    described_class.new.call
    described_class.new.call

    expect(deliveries.size).to eq(3)
    expect(api_token.reload.reminder_14_sent_at).to be_present
  end

  it 'leaves out the creator once their account is gone' do
    reader.set(deleted: true)
    described_class.new.call

    expect(deliveries.flat_map(&:to)).to contain_exactly(writer.email, other_writer.email)
  end

  it 'leaves out a creator who has left the tenant' do
    # what DELETE /access_control/tenant/:tenant_id/users/:id does
    member = User.find(reader.id).tap { it.tenant_context = tenant.id }
    member.access_group_ids = []
    member.save(validate: false)
    described_class.new.call

    expect(deliveries.flat_map(&:to)).to contain_exactly(writer.email, other_writer.email)
  end

  it 'sends nothing for a revoked token' do
    api_token.revoke!
    described_class.new.call

    expect(deliveries).to be_empty
  end

  it 'sends nothing once the tenant is deleted' do
    tenant.set(deleted: true)
    described_class.new.call

    expect(deliveries).to be_empty
  end
end
