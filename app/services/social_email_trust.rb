# Decides whether the email of a social login proves that the person signing in owns that
# mailbox. Only such an email may find an existing account or open a new one
# (User.from_omniauth); any other login is matched by the provider's immutable user id alone.
#
# Microsoft is the reason this exists ("nOAuth"): its email comes from the `mail` attribute,
# which the admin of any Entra tenant can set to any address. Our Azure app is multi-tenant, so
# a genuinely Microsoft-signed token can carry someone else's email. An email counts as proven
# for Microsoft only if its domain is a verified domain of the signing tenant: the sign-in name
# (UPN) must be on one, or the optional `xms_edov` claim says so, or (browser login) Graph lists it
# among the verified domains of the user's own tenant. A domain can be verified in one tenant only,
# so an attacker's tenant cannot list a victim's domain. The last check matters because many
# customer tenants sign in with a UPN on another domain than their mail.
# https://learn.microsoft.com/en-us/entra/identity-platform/migrate-off-email-claim-authorization
module SocialEmailTrust
  module_function

  GRAPH_ORGANIZATION_URL = URI('https://graph.microsoft.com/v1.0/organization?$select=id,verifiedDomains')

  # Browser (OmniAuth) logins. custom_auth_provider: CustomAuthProvider#auth has already
  # refused any email outside the provider's trusted domains.
  def omniauth?(auth, custom_auth_provider: nil)
    return auth.info&.email.present? if custom_auth_provider

    case auth.provider
    # the strategy puts only a verified email into info.email (an unverified one goes to unverified_email)
    when 'google_oauth2' then auth.info&.email.present?
    when 'apple' then auth.info&.email.present? && verified?(auth.info.email_verified)
    when 'microsoft_graph' then microsoft_graph?(auth)
    else false
    end
  end

  # Native logins: claims of an id_token SocialTokenVerifier has already verified.
  def id_token?(provider, claims)
    return microsoft_id_token?(claims) if provider.to_s == 'microsoft'
    return false if claims['email'].blank?

    verified?(claims['email_verified'])
  end

  # The access token is the one the strategy fetched raw_info (uid, email, UPN) with, so Graph
  # answers about the same tenant.
  def microsoft_graph?(auth)
    email = auth.info&.email
    org = nil
    # Graph's userPrincipalName is the UPN in the tenant that signed in, also for a guest
    rule = microsoft_rule(email:, upn: auth.extra&.raw_info&.userPrincipalName) do
      if verified?(verified_id_token_claims(auth.extra&.params&.[]('id_token'))['xms_edov'])
        'xms_edov'
      else
        org = tenant_organization(auth.credentials&.token)
        'verified_domains' if org[:domains].any? { |d| d.casecmp?(domain(email)) }
      end
    end
    log_microsoft('browser', rule:, email:, upn: auth.extra&.raw_info&.userPrincipalName,
                             tid: org&.dig(:tid), verified_domains: org&.dig(:domains))
    rule.present?
  end

  def microsoft_id_token?(claims)
    # A guest's token names the guest's home sign-in name in preferred_username, not a name on a
    # domain the signing tenant verified.
    guest = guest?(claims)
    rule = unless guest
             microsoft_rule(email: claims['email'], upn: claims['preferred_username']) do
               'xms_edov' if verified?(claims['xms_edov'])
             end
           end
    log_microsoft('native', rule:, email: claims['email'], upn: claims['preferred_username'],
                            tid: claims['tid'], guest:)
    rule.present?
  end

  # Which rule proves the email: 'upn', or what the block returns (it is only asked for when the
  # domains differ); nil if none does.
  def microsoft_rule(email:, upn:)
    email_domain = domain(email)
    return if email_domain.blank?
    return 'upn' if email_domain.casecmp?(domain(upn).to_s)

    yield if block_given?
  end

  # The id and verified domains of the tenant the access token belongs to. User.Read, which the
  # login already asks for, is enough. Any failure leaves the email unproven.
  def tenant_organization(access_token)
    return { domains: [] } if access_token.blank?

    uri = GRAPH_ORGANIZATION_URL
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 5) do |http|
      http.request(Net::HTTP::Get.new(uri, 'Authorization' => "Bearer #{access_token}"))
    end
    unless response.is_a?(Net::HTTPSuccess)
      Rails.logger.info("[SocialEmailTrust] Graph organization lookup failed: HTTP #{response.code}")
      return { domains: [] }
    end

    org = JSON.parse(response.body)['value']&.first || {}
    { tid: org['id'], domains: Array(org['verifiedDomains']).filter_map { |d| d['name'].presence } }
  rescue StandardError => e # network, TLS or JSON errors
    Rails.logger.warn("[SocialEmailTrust] Graph organization lookup failed: #{e.class}")
    { domains: [] }
  end

  # One line per Microsoft login: which rule proved the email, or why none did. Domains only,
  # never the address.
  # extra: tid, verified_domains (nil when Graph was not asked), guest
  def log_microsoft(flow, rule:, email:, upn:, **extra)
    parts = ["trusted=#{rule.present?}", "rule=#{rule || 'none'}", "email_domain=#{domain(email) || '-'}",
             "upn_domain=#{domain(upn) || '-'}", "tid=#{extra[:tid].presence || '-'}"]
    parts << 'guest=true' if extra[:guest]
    parts << "verified_domains=#{extra[:verified_domains].first(20).join(',')}" unless extra[:verified_domains].nil?
    Rails.logger.info("[SocialEmailTrust] microsoft #{flow}: #{parts.join(' ')}")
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
