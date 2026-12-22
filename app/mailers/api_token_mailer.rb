# Reminder that a tenant's API token expires soon
# (Samedis-care/samedis-care-issues#3940). Sent by
# `rake api_tokens:send_expiry_reminders` to the token's creator and every
# access-control.writer of its tenant, in each recipient's language and with
# the app's mail settings, like the account mails of DeviseMailer.
class ApiTokenMailer < DeviseMailer
  def expiry_reminder(api_token, user)
    headers ApplicationMailer.default_headers

    self.app_context = api_token.app
    @app = app
    prepare_logo
    use_styles

    @user = user
    vars = {
      name: api_token.name,
      prefix: api_token.prefix,
      tenant: api_token.tenant&.title.presence || api_token.tenant&.name,
      date: I18n.l(api_token.expires_at.to_date)
    }
    @texts = %i[header message action reason].index_with do |key|
      I18n.t("api_token_mailer.expiry_reminder.#{key}", **vars)
    end

    mail(
      to: user.email,
      from: @app.config.mailer.from,
      reply_to: @app.config.mailer.reply_to,
      subject: I18n.t('api_token_mailer.expiry_reminder.subject', app_name: @app.full_name, **vars),
      template_path: 'api_token_mailer'
    )
  end
end
