# Expiry reminders for tenant API tokens (Samedis-care/samedis-care-issues#3940).
# Safe to run as often as wanted (e.g. hourly from a CronJob): every reminder is
# sent once per token, and a run that missed some days sends only the reminder
# that is due now, not every one that was missed.
namespace :api_tokens do
  desc 'Mail the creator and access control writers of API tokens that expire in 14 or 3 days'
  task send_expiry_reminders: :environment do
    ApiTokens::ExpiryReminders.new.call.each do |days, count|
      puts "#{days}-day reminders: #{count} token(s)"
    end
  end
end
