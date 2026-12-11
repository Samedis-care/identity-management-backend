require 'rails_helper'

# Regression cover for the inverted guard in Invite#_process_accept_tenant that made
# the Samedis.care "auto join facility" feature (Staff#login_allowed) a silent no-op.
# See Samedis-care/samedis-care-issues#2403
RSpec.describe Invite, type: :model do
  def build_user(address)
    User.new(
      email: address,
      email_confirmation: address,
      first_name: 'Invite',
      last_name: 'Spec',
      password: 'Sup3rSecret!123',
      password_confirmation: 'Sup3rSecret!123'
    ).tap do |u|
      # the confirmation mail needs an app context we do not have here
      u.skip_confirmation!
      u.save!
    end
  end

  let(:sfx) { SecureRandom.hex(4) }
  let(:email) { "invite-#{sfx}@invite-spec.test" }

  let!(:tenant) { Actors::Tenant.create!(name: "t#{sfx}") }
  let!(:organization) { Actors::Organization.create!(name: "org#{sfx}", parent: tenant) }
  let!(:tenant_profiles) { Actors::Ou.create!(name: 'tenant_profiles', parent: organization) }
  let!(:user) { build_user(email) }

  # held separately so cleanup still works in examples that detach the actor
  let!(:user_actor) { user.actor }

  # delete instead of destroy: skips the actor callbacks (cache expiry, write protection)
  # which are irrelevant here and would only slow the suite down
  after do
    Invite.where(email: email).delete_all
    Actor.where(:parent_ids.in => [tenant.id]).delete_all
    user_actor&.delete
    user.delete
    tenant.delete
  end

  describe "#accept! with invitable_type 'tenant'" do
    subject(:invite) do
      Invite.create!(
        email: email,
        tenant: tenant,
        invitable_type: 'tenant',
        invitable_id: tenant.id.to_s,
        auto_accept: true,
        valid_until: 1.day.from_now
      )
    end

    def mappings_into(group)
      Actors::Mapping.where(parent: group, map_actor: user.actor)
    end

    context 'when the tenant has the system group standard_user' do
      let!(:standard_group) do
        Actors::Group.create!(name: 'standard_user', parent: tenant_profiles, system: true)
      end

      it 'maps the user into standard_user' do
        expect { invite.accept! }.to change { mappings_into(standard_group).count }.from(0).to(1)
      end

      it 'marks the invite as accepted' do
        invite.accept!

        expect(invite.reload.done).to be(true)
        expect(invite.accepted_at).to be_present
      end

      it 'does not map the user twice when accepted again' do
        invite.accept!
        invite.accept!

        expect(mappings_into(standard_group).count).to eq(1)
      end

      it 'reports and stays retryable when the user has no actor to map' do
        allow(Sentry).to receive(:capture_exception)
        user.set(actor_id: nil)

        expect { invite.accept! }.not_to raise_error
        expect(invite.reload.done).to be(false)
        expect(Sentry).to have_received(:capture_exception)
      end

      # A person deleted the account and registered again with the same address. The
      # invites claimed by the old account still carry its user_id, and Invite.for_user
      # finds them for the new account by email.
      context 'when the invite is claimed by a soft-deleted earlier account' do
        let!(:old_user) { build_user("old-#{email}") }

        before do
          old_user.actor.delete
          old_user.set(deleted: true, email: "old@#{old_user.id}.local")
          invite.set(user_id: old_user.id)
        end

        after { old_user.delete }

        it 'maps the live account into standard_user on login' do
          expect { user.auto_accept_invites! }
            .to change { mappings_into(standard_group).count }.from(0).to(1)
          expect(invite.reload.done).to be(true)
        end

        it 'claims the invite for the live account, so recent_invites hands it on' do
          invite.accept!(current_user: user)

          expect(invite.reload.user).to eq(user)
          expect(user.recent_invites.pluck(:id)).to include(invite.id)
        end

        it 'reports nothing' do
          allow(Sentry).to receive(:capture_exception)
          invite.accept!(current_user: user)

          expect(Sentry).not_to have_received(:capture_exception)
        end
      end

      context 'when the invite is claimed by another live account' do
        let!(:other_user) { build_user("other-#{email}") }

        before { invite.set(user_id: other_user.id) }

        after do
          Actor.where(_id: other_user.actor_id).delete_all
          other_user.delete
        end

        it 'still processes it for that account, not by email' do
          invite.accept!

          expect(Actors::Mapping.where(parent: standard_group, map_actor: other_user.actor).count).to eq(1)
          expect(mappings_into(standard_group).count).to eq(0)
          expect(invite.reload.user).to eq(other_user)
        end
      end
    end

    # soft-deleting an ancestor cascades through Actor#before_save with a raw
    # `descendants.set(deleted: ...)`, which skips both the system protection guard and
    # the rename applied to the deleted record itself - so the group keeps its name and
    # system flag and would otherwise still be found here
    context 'when the standard_user group sits in a soft-deleted subtree' do
      let!(:deleted_group) do
        Actors::Group.create!(name: 'standard_user', parent: tenant_profiles, system: true)
                     .tap { |g| g.set(deleted: true) }
      end

      it 'does not map into it and leaves the invite retryable' do
        allow(Sentry).to receive(:capture_message)

        expect(invite.accept!).to be(false)
        expect(mappings_into(deleted_group).count).to eq(0)
        expect(invite.reload.done).to be(false)
      end

      it 'still maps into a live group next to the deleted one' do
        live_group = Actors::Group.create!(
          name: 'standard_user_live', parent: tenant_profiles, system: true
        )
        live_group.set(name: 'standard_user')

        expect { invite.accept! }.to change { mappings_into(live_group).count }.from(0).to(1)
      end
    end

    context 'when the tenant has no standard_user group' do
      it 'does not accept the invite, so the next login retries it' do
        allow(Sentry).to receive(:capture_message)

        expect(invite.accept!).to be(false)
        expect(invite.reload.done).to be(false)
        expect(invite.accepted_at).to be_nil
      end

      it 'reports the misconfigured tenant' do
        expect(Sentry).to receive(:capture_message).with(/standard_user/, hash_including(level: :error))

        invite.accept!
      end

      it 'does not raise, so the login flow stays usable' do
        allow(Sentry).to receive(:capture_message)

        expect { invite.accept! }.not_to raise_error
      end
    end

    # `no organization` and `app declares no tenant_profiles` both surface as a nil from
    # Actors::Tenant#profiles_ou_defaults, but only the second says anything about the app.
    # A tenant whose organization node was soft-deleted must still be reported rather than
    # silently accepted - and note the sibling spec above reaches the Sentry branch through
    # the rescue in #standard_user_expected?, not through this distinction
    context 'when the tenant has no organization node' do
      it 'treats the group as expected and reports it' do
        allow_any_instance_of(Actors::Tenant).to receive(:organization).and_return(nil)

        expect(Sentry).to receive(:capture_message).with(/standard_user/, any_args)
        expect(invite.accept!).to be(false)
        expect(invite.reload.done).to be(false)
      end
    end

    # invitable_type 'tenant' is settable for any app's tenant, and other apps declare
    # other groups - identity-management has no tenant_profiles OU at all - so a missing
    # standard_user group is not a misconfiguration there
    context 'when the app does not declare a standard_user group' do
      before { allow(invite).to receive(:standard_user_expected?).and_return(false) }

      it 'accepts the invite instead of retrying it forever' do
        expect(invite.accept!).to be_truthy
        expect(invite.reload.done).to be(true)
      end

      it 'does not report a misconfiguration' do
        expect(Sentry).not_to receive(:capture_message)

        invite.accept!
      end
    end

    # the `system: true` filter is deliberate - a customer-created group of the same
    # name must not be able to hand out the samedis-care-employee role
    context 'when standard_user exists but is not a system group' do
      # created as a system group and then flipped via #set: Actors::Group#safe_role_ids
      # validates non-system groups against the tenant's actor defaults, which are not
      # seeded in the test database
      let!(:custom_group) do
        Actors::Group.create!(name: 'standard_user', parent: tenant_profiles, system: true)
                     .tap { |g| g.set(system: false) }
      end

      it 'ignores it and leaves the invite retryable' do
        allow(Sentry).to receive(:capture_message)

        expect(invite.accept!).to be(false)
        expect(mappings_into(custom_group).count).to eq(0)
        expect(invite.reload.done).to be(false)
      end
    end
  end

  # Samedis-care/samedis-care-issues#2810: Api::V1::App::Tenant::InvitationsController's
  # params_create used to silently strip a caller-supplied valid_until, so every invite
  # created through it fell back to the 30-day expire_time default no matter what the
  # caller intended. valid_until is now permitted there, clamped through this class method.
  describe '.clamp_valid_until' do
    it 'applies the default expiry when none is supplied' do
      expect(Invite.clamp_valid_until(nil)).to be_within(1.minute).of(Invite.expire_time)
    end

    it 'honors a supplied value within the allowed range, instead of silently discarding it' do
      supplied = 1.year.from_now
      expect(Invite.clamp_valid_until(supplied)).to eq(supplied)
    end

    it 'caps a supplied value beyond MAX_VALID_UNTIL so no caller can mint a near-permanent invite' do
      far_future = 10.years.from_now
      expect(Invite.clamp_valid_until(far_future)).to be_within(1.minute).of(Invite::MAX_VALID_UNTIL.from_now)
    end
  end

  # Model-level: an explicit valid_until always reached the model even before this fix
  # (the old `||=` only kicked in on nil) - the actual bug was the controller stripping it
  # via strong params before it got this far. See the params_create spec for that.
  describe 'saving a caller-supplied valid_until' do
    it 'persists it via .create!, unaffected by the clamp/default wiring' do
      invite = Invite.create!(
        email: email,
        tenant: tenant,
        invitable_type: 'tenant',
        invitable_id: tenant.id.to_s,
        auto_accept: true,
        valid_until: 1.year.from_now
      )

      expect(invite.reload.valid_until.to_time.to_i).to be_within(1.minute).of(1.year.from_now.to_i)
    end
  end

  # Review round 1 on Samedis-care/samedis-care-issues#2810: Mongoid's DateTime demongoize
  # turns an unparseable string into nil silently (no raise), so without this check it was
  # indistinguishable from valid_until being omitted - before_save would then fill in the
  # 30-day default and the create would still succeed with a 200, the same silent-downgrade
  # failure mode this issue is about, just moved to a different trigger.
  describe 'saving an unparseable valid_until' do
    it 'fails validation instead of silently downgrading to the 30-day default' do
      invite = Invite.new(
        email: email,
        tenant: tenant,
        invitable_type: 'tenant',
        invitable_id: tenant.id.to_s,
        auto_accept: true,
        valid_until: 'not-a-date'
      )

      expect(invite).not_to be_valid
      expect(invite.errors[:valid_until]).to be_present
    end
  end

  # Review round 2 on Samedis-care/samedis-care-issues#2810: a past valid_until used to
  # persist fine (200) but produced an invite that is simultaneously "created successfully"
  # and permanently outside Invite.valid - which both #accept! and the DELETE endpoint's
  # MODEL_destroy key off, so it could never be accepted or removed again.
  describe 'saving a valid_until in the past' do
    it 'fails validation instead of creating an undeletable dead invite' do
      invite = Invite.new(
        email: email,
        tenant: tenant,
        invitable_type: 'tenant',
        invitable_id: tenant.id.to_s,
        auto_accept: true,
        valid_until: 1.year.ago
      )

      expect(invite).not_to be_valid
      expect(invite.errors[:valid_until]).to be_present
    end

    it 'still allows a future value, so the upper-bound clamp is unaffected' do
      invite = Invite.new(
        email: email,
        tenant: tenant,
        invitable_type: 'tenant',
        invitable_id: tenant.id.to_s,
        auto_accept: true,
        valid_until: 1.year.from_now
      )

      expect(invite).to be_valid
    end
  end

  # #accept! only marks an invite done when the processor reports success, so cover
  # that the other processor still burns its invite
  describe "#accept! with invitable_type 'access_control'" do
    subject(:invite) do
      Invite.create!(
        email: email,
        tenant: tenant,
        invitable_type: 'access_control',
        invitable_id: tenant.id.to_s,
        actions: {},
        auto_accept: true,
        valid_until: 1.day.from_now
      )
    end

    it 'marks the invite as accepted' do
      invite.accept!

      expect(invite.reload.done).to be(true)
    end
  end
end
