# Decides whether the email of a social login proves that the person signing in owns that
# mailbox. Only such an email may find an existing account or open a new one
# (User.from_omniauth); any other login is matched by the provider's immutable user id alone.
#
# Microsoft is the reason this exists ("nOAuth"): its email comes from the `mail` attribute,
# which the admin of any Entra tenant can set to any address. Our Azure app is multi-tenant, so
# a genuinely Microsoft-signed token can carry someone else's email. An email counts as proven
# for Microsoft only if its domain is a verified domain of the signing tenant: the sign-in name
# (UPN) must be on one, or the optional `xms_edov` claim says so.
# https://learn.microsoft.com/en-us/entra/identity-platform/migrate-off-email-claim-authorization
module SocialEmailTrust
  module_function

  # Browser (OmniAuth) logins. custom_auth_provider: CustomAuthProvider#auth has already
  # refused any email outside the provider's trusted domains.
  def omniauth?(auth, custom_auth_provider: nil)
    return auth.info&.email.present? if custom_auth_provider

    case auth.provider
    # the strategy puts only a verified email into info.email (an unverified one goes to unverified_email)
    when 'google_oauth2' then auth.info&.email.present?
    when 'apple' then auth.info&.email.present? && verified?(auth.info.email_verified)
    when 'microsoft_graph'
      microsoft?(email: auth.info&.email,
                 upn: auth.extra&.raw_info&.userPrincipalName,
                 xms_edov: back_channel_id_token_claims(auth)['xms_edov'])
    else false
    end
  end

  # Native logins: claims of an id_token SocialTokenVerifier has already verified.
  def id_token?(provider, claims)
    return false if claims['email'].blank?

    if provider.to_s == 'microsoft'
      microsoft?(email: claims['email'], upn: claims['preferred_username'], xms_edov: claims['xms_edov'])
    else
      # a missing email_verified is not verified
      verified?(claims['email_verified'])
    end
  end

  def microsoft?(email:, upn:, xms_edov:)
    email_domain = domain(email)
    return false if email_domain.blank?
    return true if verified?(xms_edov)

    email_domain.casecmp?(domain(upn).to_s)
  end

  def verified?(value)
    [true, 'true', 1, '1'].include?(value)
  end

  def domain(address)
    parts = address.to_s.split('@')
    parts.last.presence if parts.size > 1
  end

  # The id_token of the browser flow came straight from Microsoft's token endpoint over TLS, which
  # OpenID Connect Core 3.1.3.7 accepts in place of a signature check.
  def back_channel_id_token_claims(auth)
    id_token = auth.extra&.params&.[]('id_token')
    return {} if id_token.blank?

    JWT.decode(id_token, nil, false).first || {}
  rescue JWT::DecodeError
    {}
  end
end
