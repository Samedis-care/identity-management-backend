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
      # Graph's userPrincipalName is the UPN in the tenant that signed in, also for a guest
      microsoft?(email: auth.info&.email, upn: auth.extra&.raw_info&.userPrincipalName) do
        verified_id_token_claims(auth.extra&.params&.[]('id_token'))['xms_edov']
      end
    else false
    end
  end

  # Native logins: claims of an id_token SocialTokenVerifier has already verified.
  def id_token?(provider, claims)
    return false if claims['email'].blank?
    return verified?(claims['email_verified']) unless provider.to_s == 'microsoft'
    # A guest's token names the guest's home sign-in name in preferred_username, not a name on a
    # domain the signing tenant verified.
    return false if guest?(claims)

    microsoft?(email: claims['email'], upn: claims['preferred_username']) { claims['xms_edov'] }
  end

  # the block returns the xms_edov claim; it is only asked for when the domains differ
  def microsoft?(email:, upn:)
    email_domain = domain(email)
    return false if email_domain.blank?
    return true if email_domain.casecmp?(domain(upn).to_s)

    block_given? && verified?(yield)
  end

  # Microsoft writes idp only when another identity provider authenticated the user: the guest's
  # home tenant (in the v1 form https://sts.windows.net/{tid}/), one-time passcodes, or a
  # federated SAML/WS-Fed IdP, whose issuer URI the signing tenant's admin chooses. So only the
  # exact issuer forms of the token's own tenant mark a member, never a URI that merely contains
  # its tid.
  def guest?(claims)
    idp = claims['idp'].to_s.downcase
    return false if idp.blank? || idp == claims['iss'].to_s.downcase

    tid = claims['tid'].to_s.downcase
    return true if tid.blank?

    !["https://sts.windows.net/#{tid}/", "https://login.microsoftonline.com/#{tid}/v2.0"].include?(idp)
  end

  def verified?(value)
    [true, 'true', 1, '1'].include?(value)
  end

  def domain(address)
    parts = address.to_s.split('@')
    parts.last.presence if parts.size > 1
  end

  # The id_token of the browser login's token response, checked like a native one: the strategy
  # can also take a token response from request parameters, and those are the user's to choose.
  def verified_id_token_claims(id_token)
    return {} if id_token.blank?

    SocialTokenVerifier.new(provider: 'microsoft', id_token:).verify!
  rescue SocialTokenVerifier::VerificationError
    {}
  end
end
