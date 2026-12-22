module ApiTokens
  # Sends the reminders that are due for tenant API tokens
  # (Samedis-care/samedis-care-issues#3940): 14 and 3 days before expiry, to the
  # creator and every access-control.writer of the token's tenant.
  #
  # A token is marked as reminded before its mails go out, so a failure halfway
  # through never sends a recipient the same reminder twice; it may instead
  # leave the rest of that token's recipients without it, which is logged.
  class ExpiryReminders
    def initialize(now: Time.current)
      @now = now
    end

    # @return {Hash} days => number of tokens reminded
    def call
      ApiToken::REMINDER_DAYS.index_with do |days|
        ApiToken.due_for_reminder(days, now: @now).to_a.count { |api_token| remind(api_token, days) }
      end
    end

    private

    def remind(api_token, days)
      return false unless api_token.usable? # e.g. its tenant was deleted

      field = ApiToken.reminder_field(days)
      # claim the reminder atomically: a second run at the same time skips it
      claimed = ApiToken.where(_id: api_token.id, field => nil).find_one_and_update('$set' => { field => @now })
      return false unless claimed

      api_token.reminder_recipients.each do |user|
        I18n.with_locale(locale_of(user)) do
          ApiTokenMailer.expiry_reminder(api_token, user).deliver_now
        end
      rescue StandardError => e
        Rails.logger.error("API token #{api_token.id}: expiry reminder to user #{user.id} failed: #{e.message}")
        Sentry.capture_exception(e)
      end
      true
    end

    def locale_of(user)
      locale = user.get_locale.to_s.split('_').first.to_s.to_sym
      I18n.available_locales.include?(locale) ? locale : I18n.default_locale
    end
  end
end
