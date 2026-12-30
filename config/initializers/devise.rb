# Apple Auth
Rails.application.config.middleware.use OmniAuth::Builder do
  provider :apple, ENV['APPLE_CLIENT_ID'], '',
           {
             scope: 'name email',
             team_id: ENV["APPLE_TEAM_ID"],
             key_id: ENV["APPLE_KEY_ID"],
             provider_ignores_state: true, # necessary to use state or CSRF error gets triggered
             pem: (File.read('config/apple.pem') + "\n" rescue nil) # newline at end of file required
           }

  provider :google_oauth2,
           ENV['GOOGLE_OAUTH_CLIENT_ID'],
           ENV['GOOGLE_OAUTH_SECRET'], {
           scope: 'userinfo.email, userinfo.profile',
           image_aspect_ratio: 'square',
           image_size: 800
  }

  # control skipping domain verification for microsoft graph
  # https://github.com/advisories/GHSA-5g66-628f-7cvj
  # which breaks everything if not skipped for practically every
  # login attempt as it requires complicated settings in azure AD
  # that seemingly don't even work.
  # Skipping it here leaves nOAuth open no wider: User.from_omniauth checks the same
  # (SocialEmailTrust) itself, and only where it matters -- an email that would find or
  # open an account. A login already linked by the Microsoft user id passes regardless.
  # So AZURE_SKIP_DOMAIN_VERIFICATION only controls the gem's check: listing a domain no
  # longer lets an email on it find or open an account without passing SocialEmailTrust.
  skip_domain_verification = true
  if ENV['AZURE_SKIP_DOMAIN_VERIFICATION'].to_s.to_boolean === false
    # allows setting this to false via application.yml
    # currently this is set to true as domain verification
    # will break microsoft_graph logins
    skip_domain_verification = false
  else
    # this also allows skipping only for an array of domains
    # test for these (allow multiple space separated domains)
    skip_domains = ENV['AZURE_SKIP_DOMAIN_VERIFICATION'].to_s.split(' ')
                                                        .collect(&:strip)
                                                        .reject(&:blank?)
                                                        .select do |d|
                                                          URI.parse("http://#{d}").host rescue false
                                                        end
    skip_domain_verification = skip_domains if skip_domains.any?
  end
  provider :microsoft_graph,
           ENV['AZURE_APPLICATION_CLIENT_ID'], 
           ENV['AZURE_APPLICATION_CLIENT_SECRET'], {
           scope: 'openid profile User.read email',
           skip_domain_verification:,
           provider_ignores_state: true # necessary to use state or CSRF error gets triggered
  }
  # provider :facebook, ENV["FACEBOOK_KEY"], ENV["FACEBOOK_SECRET"], {
  #   scope: "email",
  #   provider_ignores_state: true, # necessary to use state or CSRF error gets triggered
  #   client_options: { # use newer api endpoint that supports state
  #                     site: 'https://graph.facebook.com/v5.0',
  #                     authorize_url: "https://www.facebook.com/v5.0/dialog/oauth"
  #   }
  # }

  # provider :twitter, ENV["TWITTER_OAUTH_KEY"], ENV["TWITTER_OAUTH_SECRET"], {
  #   scope: "email"
  # }
end

Rails.application.reloader.to_prepare do
  # include ::CommonEncryption
  class CustomFailureApp < Devise::FailureApp
    include JsonApi
    include BaseControllerMethods

    def respond
      json_error_response
    end

    def json_error_response
      self.status = 401
      self.content_type = 'application/json'
      self.response_body = {
        meta: {
          locale: I18n.locale,
          msg: {
            success: false,
            message: I18n.t('auth.error.token_invalid'),
            error: 'invalid_token'
          }
        }
      }.to_json
    end
  end

  class GoogleOauth2
  end

  # Use this hook to configure devise mailer, warden hooks and so forth.
  # Many of these configuration options can be set straight in your model.
  Devise.setup do |config|
    Devise::Doorkeeper.configure_devise(config)

    # The secret key used by Devise. Devise uses this key to generate
    # random tokens. Changing this key will render invalid all existing
    # confirmation, reset password and unlock tokens in the database.
    # Devise will use the `secret_key_base` as its `secret_key`
    # by default. You can change it below and use your own secret key.
    # config.secret_key = '4f0e361fcf44e78b126193e4ca4a9c3c1714fafb7a541019702753f3bbf04beda23d7092aaea597bbc7b9f7911a7f69e36e59367540cc753db0e5e8292739900'

    # ==> Mailer Configuration
    # Configure the e-mail address which will be shown in Devise::Mailer,
    # note that it will be overwritten if you use your own mailer class
    # with default "from" parameter.
    config.mailer_sender = 'Ident Services <info@ident.services>'
    config.secret_key = ENV['DEVISE_SECRET_KEY']

    # Configure the class responsible to send e-mails.
    # config.mailer = 'Devise::Mailer'
    config.mailer = 'DeviseMailer'
    # config.parent_controller = 'ApiApplicationController'

    # Configure the parent class responsible to send e-mails.
    # config.parent_mailer = 'ActionMailer::Base'

    # ==> ORM configuration
    # Load and configure the ORM. Supports :active_record (default) and
    # :mongoid (bson_ext recommended) by default. Other ORMs may be
    # available as additional gems.
    require 'devise/orm/mongoid'

    # ==> Configuration for any authentication mechanism
    # Configure which keys are used when authenticating a user. The default is
    # just :email. You can configure it to use [:username, :subdomain], so for
    # authenticating a user, both parameters are required. Remember that those
    # parameters are used only when authenticating and not when retrieving from
    # session. If you need permissions, you should implement that in a before filter.
    # You can also supply a hash where the value is a boolean determining whether
    # or not authentication should be aborted when the value is not present.
    config.authentication_keys = [:email, :username]

    # Configure parameters from the request object used for authentication. Each entry
    # given should be a request method and it will automatically be passed to the
    # find_for_authentication method and considered in your model lookup. For instance,
    # if you set :request_keys to [:subdomain], :subdomain will be used on authentication.
    # The same considerations mentioned for authentication_keys also apply to request_keys.
    # config.request_keys = []

    # Configure which authentication keys should be case-insensitive.
    # These keys will be downcased upon creating or modifying a user and when used
    # to authenticate or find a user. Default is :email.
    config.case_insensitive_keys = [:email]

    # Configure which authentication keys should have whitespace stripped.
    # These keys will have whitespace before and after removed upon creating or
    # modifying a user and when used to authenticate or find a user. Default is :email.
    config.strip_whitespace_keys = [:email]

    # Tell if authentication through request.params is enabled. True by default.
    # It can be set to an array that will enable params authentication only for the
    # given strategies, for example, `config.params_authenticatable = [:database]` will
    # enable it only for database (email + password) authentication.
    # config.params_authenticatable = true

    # Tell if authentication through HTTP Auth is enabled. False by default.
    # It can be set to an array that will enable http authentication only for the
    # given strategies, for example, `config.http_authenticatable = [:database]` will
    # enable it only for database authentication. The supported strategies are:
    # :database      = Support basic authentication with authentication key + password
    # config.http_authenticatable = false

    # If 401 status code should be returned for AJAX requests. True by default.
    # config.http_authenticatable_on_xhr = true

    # The realm used in Http Basic Authentication. 'Application' by default.
    # config.http_authentication_realm = 'Application'

    # It will change confirmation, password recovery and other workflows
    # to behave the same regardless if the e-mail provided was right or wrong.
    # Does not affect registerable.
    # config.paranoid = true

    # By default Devise will store the user in session. You can skip storage for
    # particular strategies by setting this option.
    # Notice that if you are skipping storage for all authentication paths, you
    # may want to disable generating routes to Devise's sessions controller by
    # passing skip: :sessions to `devise_for` in your config/routes.rb
    config.skip_session_storage = [:http_auth] # this is the default devise config
    config.skip_session_storage << :doorkeeper # disable session storage for oauth requests

    # By default, Devise cleans up the CSRF token on authentication to
    # avoid CSRF token fixation attacks. This means that, when using AJAX
    # requests for sign in and sign up, you need to get a new CSRF token
    # from the server. You can disable this option at your own risk.
    # config.clean_up_csrf_token_on_authentication = true

    # When false, Devise will not attempt to reload routes on eager load.
    # This can reduce the time taken to boot the app but if your application
    # requires the Devise mappings to be loaded during boot time the application
    # won't boot properly.
    # config.reload_routes = true

    # ==> Configuration for :database_authenticatable
    # For bcrypt, this is the cost for hashing the password and defaults to 11. If
    # using other algorithms, it sets how many times you want the password to be hashed.
    #
    # Limiting the stretches to just one in testing will increase the performance of
    # your test suite dramatically. However, it is STRONGLY RECOMMENDED to not use
    # a value less than 10 in other environments. Note that, for bcrypt (the default
    # algorithm), the cost increases exponentially with the number of stretches (e.g.
    # a value of 20 is already extremely slow: approx. 60 seconds for 1 calculation).
    config.stretches = Rails.env.test? ? 1 : 11

    # Set up a pepper to generate the hashed password.
    # config.pepper = '52a4eb3e944502015b8db8d6c06c157be2085f5451d896f47c91f8a687626af3d936788bd75138ccefba7359c9915ef65ac1151a76ffd2aeca211cc183fd9b9f'

    # Send a notification email when the user's password is changed
    config.send_password_change_notification = true

    # ==> Configuration for :confirmable
    # A period that the user is allowed to access the website even without
    # confirming their account. For instance, if set to 2.days, the user will be
    # able to access the website for two days without confirming their account,
    # access will be blocked just in the third day. Default is 0.days, meaning
    # the user cannot access the website without confirming their account.
    # config.allow_unconfirmed_access_for = 2.days

    # A period that the user is allowed to confirm their account before their
    # token becomes invalid. For example, if set to 3.days, the user can confirm
    # their account within 3 days after the mail was sent, but on the fourth day
    # their account can't be confirmed with the token any more.
    # Default is nil, meaning there is no restriction on how long a user can take
    # before confirming their account.
    # config.confirm_within = 3.days

    # If true, requires any email changes to be confirmed (exactly the same way as
    # initial account confirmation) to be applied. Requires additional unconfirmed_email
    # db field (see migrations). Until confirmed, new email is stored in
    # unconfirmed_email column, and copied to email column on successful confirmation.
    config.reconfirmable = true

    config.send_email_changed_notification = true

    # Defines which key will be used when confirming an account
    # config.confirmation_keys = [:email]

    # ==> Configuration for :rememberable
    # The time the user will be remembered without asking for credentials again.
    # config.remember_for = 2.weeks

    # Invalidates all the remember me tokens when the user signs out.
    config.expire_all_remember_me_on_sign_out = true

    # If true, extends the user's remember period when remembered via cookie.
    # config.extend_remember_period = false

    # Options to be passed to the created cookie. For instance, you can set
    # secure: true in order to force SSL only cookies.
    # config.rememberable_options = {}

    # ==> Configuration for :validatable
    # Range for password length. Minimum matches identity-management-frontend's
    # CreateAccount.tsx (minPwLen = 8) — issue #2425.
    config.password_length = 8..128

    # Email regex used to validate email formats. It simply asserts that
    # one (and only one) @ exists in the given string. This is mainly
    # to give user feedback and not to assert the e-mail validity.
    config.email_regexp = /\A[^@\s]+@[^@\s]+\z/

    # ==> Configuration for :timeoutable
    # The time you want to timeout the user session without activity. After this
    # time the user will be asked for credentials again. Default is 30 minutes.
    # config.timeout_in = 30.minutes

    # ==> Configuration for :lockable
    # Defines which strategy will be used to lock an account.
    # :failed_attempts = Locks an account after a number of failed attempts to sign in.
    # :none            = No lock strategy. You should handle locking by yourself.
    config.lock_strategy = :failed_attempts

    # Defines which key will be used when locking and unlocking an account
    config.unlock_keys = [:email]

    # Defines which strategy will be used to unlock an account.
    # :email = Sends an unlock link to the user email
    # :time  = Re-enables login after a certain amount of time (see :unlock_in below)
    # :both  = Enables both strategies
    # :none  = No unlock strategy. You should handle unlocking by yourself.
    config.unlock_strategy = :email

    # Number of authentication tries before locking an account if lock_strategy
    # is failed attempts.
    config.maximum_attempts = 5

    # Time interval to unlock the account if :time is enabled as unlock_strategy.
    # config.unlock_in = 1.hour

    # Warn on the last attempt before the account is locked.
    # config.last_attempt_warning = true # !! THIS WORKS VIA FLASH AND HTML VIEWS NOT FOR API MODE

    # ==> Configuration for :recoverable
    #
    # Defines which key will be used when recovering the password for an account
    # config.reset_password_keys = [:email]

    # Time interval you can reset your password with a reset password key.
    # Don't put a too small interval or your users won't have the time to
    # change their passwords.
    config.reset_password_within = 24.hours

    # When set to false, does not sign a user in automatically after their password is
    # reset. Defaults to true, so a user is signed in automatically after a reset.
    # config.sign_in_after_reset_password = true

    # ==> Configuration for :encryptable
    # Allow you to use another hashing or encryption algorithm besides bcrypt (default).
    # You can use :sha1, :sha512 or algorithms from others authentication tools as
    # :clearance_sha1, :authlogic_sha512 (then you should set stretches above to 20
    # for default behavior) and :restful_authentication_sha1 (then you should set
    # stretches to 10, and copy REST_AUTH_SITE_KEY to pepper).
    #
    # Require the `devise-encryptable` gem when using anything other than bcrypt
    # config.encryptor = :sha512

    # ==> Scopes configuration
    # Turn scoped views on. Before rendering "sessions/new", it will first check for
    # "users/sessions/new". It's turned off by default because it's slower if you
    # are using only default views.
    # config.scoped_views = false

    # Configure the default scope given to Warden. By default it's the first
    # devise role declared in your routes (usually :user).
    # config.default_scope = :user

    # Set this configuration to false if you want /users/sign_out to sign out
    # only the current scope. By default, Devise signs out all scopes.
    # config.sign_out_all_scopes = true

    # ==> Navigation configuration
    # Lists the formats that should be treated as navigational. Formats like
    # :html, should redirect to the sign in page when the user does not have
    # access, but formats like :xml or :json, should return 401.
    #
    # If you have any extra navigational formats, like :iphone or :mobile, you
    # should add them to the navigational formats lists.
    #
    # The "*/*" below is required to match Internet Explorer requests.
    # config.navigational_formats = ['*/*', :html]
    config.navigational_formats = []# [:json]

    # The default HTTP method used to sign out a resource. Default is :delete.
    config.sign_out_via = :delete

    # ==> OmniAuth
    # Add a new OmniAuth provider. Check the wiki for more information on setting
    # up on your models and hooks.
    # config.omniauth :github, 'APP_ID', 'APP_SECRET', scope: 'user,public_repo'

    # ==> Warden configuration
    # If you want to use other strategies, that are not supported by Devise, or
    # change the failure app, you can configure them inside the config.warden block.
    #
    # config.warden do |manager|
    #   manager.intercept_401 = false
    #   manager.default_strategies(scope: :user).unshift :some_external_strategy
    # end

    config.warden do |manager|
      manager.failure_app = CustomFailureApp
    end

    # ==> Mountable engine configurations
    # When using Devise inside an engine, let's call it `MyEngine`, and this engine
    # is mountable, there are some extra configurations to be taken into account.
    # The following options are available, assuming the engine is mounted as:
    #
    #     mount MyEngine, at: '/my_engine'
    #
    # The router that invoked `devise_for`, in the example above, would be:
    # config.router_name = :my_engine
    #
    # When using OmniAuth, Devise cannot automatically set OmniAuth path,
    # so you need to do it manually. For the users scope, it would be:
    # config.omniauth_path_prefix = '/my_engine/users/auth'
  end
end

# Override to allow finishing unconfirmed (email) registrations of a user
# and resend the confirmation instructions (normally only during create)
module Devise
  module Models
    module Registerable
      module ClassMethods

        def new_with_session(params, session)
          # instead of just `new(params)`
          # also try to find an existing unconfirmed user
          _params = params.with_indifferent_access
          _user = where(email: _params[:email].to_s.downcase, confirmed_at: nil).first_or_initialize(_params)
          if _user.persisted? # it already existed
            # update fields
            _user.attributes = _params.except :password, :password_confirmation

            # update password in case it's different from first registration attempt
            if _params[:password].eql?(_params[:password_confirmation])
              # set latest password and avoid changed password email
              _user.set_password = _params[:password]
            end

            # reset the fields to allow resending the confirmation mail
            _user.confirmation_sent_at = nil
            _user.confirmation_token = nil
          end
          _user
        end

      end
    end
  end
end

# simple alias to user bearer=... in development
module Doorkeeper
  module OAuth
    class Token
      class << self
        def from_bearer_param(request)
          request.parameters[:bearer_token] || request.parameters[:bearer]
        end
      end
    end
  end
end

OmniAuth.config.full_host = ENV['API_HOST']

# Only a person's token authenticates a User (Samedis-care/samedis-care-issues#3940).
# An API token's access token has no resource owner; devise-doorkeeper would call
# User.find(nil) on it and raise, which BaseControllerMethods turns into a 404.
# Declaring the strategy not applicable instead leaves current_user nil, so
# authenticate_user! answers 401 on every IM endpoint that does not let such a
# token in itself: GET /api/v1/:app/user and the actions named with
# ApiTokenAccess.allow_api_token. A later token kind (MCP, #4185) is kept out
# the same way until it is let in on purpose.
module DeviseDoorkeeperUserTokensOnly
  def valid?
    return false unless super

    token = ::Doorkeeper.authenticate(request)
    token.nil? || TokenContext.user_token?(token)
  end
end
Devise::Strategies::Doorkeeper.prepend(DeviseDoorkeeperUserTokensOnly)
