module Actors

  class App < Actor
    has_many :contents, inverse_of: :actors_app

    has_many :app_functionalities, class_name: 'Functionality', inverse_of: :actors_app, order: [:module.asc, :ident.asc]
    has_many :app_roles, class_name: 'Role', inverse_of: :actors_app, order: :name.asc

    embeds_one :config, autobuild: true

    def dump_path_candos
      "config/apps/#{name}/seeds"
    end
    def dump_path_roles
      "config/apps/#{name}/seeds"
    end
    def dump_path_cando_locales
      "config/apps/#{name}/locales/candos"
    end
    def dump_path_role_locales
      "config/apps/#{name}/locales/roles"
    end

    before_save do |record|
      record.parent = Actor.app_container if record.is_app?
    end

    class Config
      include Mongoid::Document
      embedded_in :app
      embeds_one :mailer, autobuild: true
      embeds_one :theme, autobuild: true

      def host
        _parent.host
      end

      class Mailer
        include Mongoid::Document

        attr_accessor :image

        validates_length_of :logo_b64, minimum: 1, maximum: 1.megabyte, allow_blank: true

        embeds_one :smtp_settings, autobuild: true, class_name: 'SmtpSettings'

        embedded_in :config
        field :from, type: String
        field :reply_to, type: String
        field :support_email, type: String
        field :logo_b64, type: String
        field :footer_html, type: String, localize: true

        # https://guides.rubyonrails.org/action_mailer_basics.html#:~:text=and%20Log4r%20loggers.-,smtp_settings,-Allows%20detailed%20configuration
        class SmtpSettings
          include Mongoid::Document

          embedded_in :mailer

          field :address, type: String
          field :port, type: Integer
          field :domain, type: String
          field :user_name, type: String
          field :password, type: String
          field :authentication, type: StringifiedSymbol
          field :enable_starttls, type: Boolean
          field :enable_starttls_auto, type: Boolean
          field :openssl_verify_mode, type: String
          field :ssl, type: Boolean
          field :open_timeout, type: Integer
          field :read_timeout, type: Integer

          def password=(_password)
            super(_password) unless _password == "-CENSORED-"
          end

          def delivery_method_options
            @delivery_method_options = begin
              _settings = attributes.symbolize_keys.except(:_id).reject{|_,v| v.is_a?(String) && v.blank? || v.nil? }
              return {} unless _settings[:address].present?
              _settings
            end
          end
        end

        def from
          @from ||= super ||"info@#{_parent.host}"
        end

        def reply_to
          @reply_to ||= super ||"no-reply@#{_parent.host}"
        end

        # logo must be locally stored as we don't want cloud interaction when sending
        # mails with the app logo
        # so form encoded uploads need to be converted to base64
        def logo_b64=(img)
          super Actors::App.ensure_base64(img)
        end

        def footer_html=(unsafe_html)
          _html = begin
            if unsafe_html.present?
              Actors::App.cleanup_html(unsafe_html)
            else
              nil
            end
          end
          super _html
        end
        def footer_html
          (Actors::App.cleanup_html super) || I18n.t("mailer.footer_html")
        end

        # fallbacks to locale yml content if available
        def footer_html_translations
          _footer = super
          if _footer.keys.empty?
            I18n.available_locales.map do |l|
              [l, I18n.t("mailer.footer_html", locale: l)]
            end.to_h
          else
            _footer
          end
        end


      end

      class Theme
        include Mongoid::Document
        embedded_in :config
        embeds_one :primary, autobuild: true
        embeds_one :secondary, autobuild: true
        embeds_one :background, autobuild: true
        embeds_one :components_care, autobuild: true

        field :mode, type: String, default: 'light'

        class Primary
          include Mongoid::Document
          embedded_in :theme
          field :main, type: String, default: "rgb(8, 105, 179)"
          field :dark, type: String, default: nil
          field :light, type: String, default: "rgb(57, 135, 194)"
        end
        class Secondary < Primary
          field :main, type: String, default: "rgb(185, 215, 240)"
          field :dark, type: String, default: nil
          field :light, type: String, default: nil
        end
        class Background
          include Mongoid::Document
          embedded_in :theme
          field :default, type: String, default: "rgb(185, 215, 240)"
          field :advanced, type: String
        end
        class ComponentsCare
          include Mongoid::Document
          embedded_in :theme
          embeds_one :ui_kit, autobuild: true
          class UiKit
            include Mongoid::Document
            embedded_in :components_care
            embeds_one :action_button, autobuild: true
            class ActionButton
              include Mongoid::Document
              embedded_in :ui_kit
              field :background_color, type: String, default: "rgb(8, 105, 179)"
            end
          end
        end
      end

      field :url, type: String
      field :uses_bearer_token, type: Boolean, default: true
      field :locales, type: Array, default: ['de-DE']
      field :default_locale, type: String, default: 'de-DE'

      alias_attribute :bearer_token, :uses_bearer_token

      # The default redirects come from Actor.default_settings (see Actor#settings). A second,
      # independent memoized copy of the same YAML lived here (default_settings and #redirects) with
      # no callers left anywhere (Samedis-care/samedis-care-issues#2859).
    end

    def host
      @host ||= URI.parse(config&.url).host rescue '127.0.0.1'
    end

    def self.app_actor_defaults_path(app_name)
      "config/apps/#{app_name}/actor_defaults"
    end
    def app_actor_defaults_filepath
      "config/apps/#{name}/actor_defaults/#{name}.yml"
    end

    def required_documents
      Content.acceptance_required(self.name).keys
    end

    # remapping to association
    def functionalities
      app_functionalities
    end

    # remapping to association
    def roles
      app_roles
    end

    def tenants
      container_tenants.children.where(_type: Actors::Tenant)
    end

    def container_tenants
      children.find_by(_type: Actors::ContainerTenants)
    end

    def organization
      children.available.find_by(_type: Actors::Organization)
    end

    def admins
      children.where(name: 'app-admins', _type: Actors::Group).first
    end

    def tenant_admins
      children.where(name: 'tenant-admins', _type: Actors::Group).first
    end

    def enterprises
      container_enterprises.children.where(_type: Actors::Enterprise)
    end

    def container_enterprises
      children.find_by(_type: Actors::ContainerEnterprises)
    end

    def app_container_users
      children.where(name: :users, _type: Actors::Group).first
    end

    def container_users
      app_container_users
    end

    def users
      ::User.where(:actor_id.in => container_users.children.mappings.pluck(:map_actor_id))
    end

    def self.im
      find_by(name: 'identity-management')
    end

    # the 2 letter language ident of the configured default locale
    def default_language
      @default_language ||= (config&.default_locale || I18n.default_locale).to_s.split('-').first.downcase
    end

    # the 2 letter language idents of the configured app locales
    # default locale with be the first
    def languages
      @languages ||= begin
        config.reload if config.persisted?
        ([default_language] + config.locales.collect {|l| l.to_s.split('-').first.downcase }.sort).compact.uniq
      end
    end

    def available_languages
      @available_languages ||= I18n.available_locales.collect &:to_s
    end

    # helper to build schema validations for required language keys in an object
    def language_json_schema
      languages.collect do |l|
        # only first (primary language is required)
        if languages.first.eql?(l)
          [l, { type: :string }]
        else
          [l, { anyOf: [{ type: :string }, { type: :null }] }]
        end
      end.to_h
    end

    # helper to filter localized mongoid field hashes
    # to only leave language data the app is configured for
    # and ensure all language keys present with empty values
    def translations(data={})
      @translations ||= languages.collect{|k| [k,nil] }.to_h
      @translations.merge(data.slice(*languages))
    end

    def auto_translate_organization!
      self.organization.descendants.each do |_actor|
        ap "#{_actor.name} - #{self.languages} - #{_actor.path}"
        ap _actor.title_translation_auto *self.languages
        _actor.save validate: false
        puts "-" *80
      end
    end

    # Schema used to verify YML format for role seed
    def role_schema
      Role::SeedSchema.schema(self).to_h
    end

    # Schema used to verify YML format for role locales
    def role_locale_schema
      Role::LocaleSchema.schema(self).to_h
    end

    # Schema used to verify YML format for cando seed
    def cando_schema
      Functionality::SeedSchema.schema(self).to_h
    end

    # Schema used to verify YML format for cando locales
    def cando_locale_schema
      Functionality::LocaleSchema.schema(self).to_h
    end

    # Helper regex to validate if a cando is properly formatted
    def cando_regex
      Regexp.new("^#{self.name}/[a-z\-]+\.[a-z\-]+$")
    end

    # Parses a candos/roles/actor_defaults/tenant YML source and raises if any
    # mapping in it declares the same key twice. Psych allows duplicate
    # mapping keys and silently keeps the last one, so a duplicate is
    # otherwise invisible: the earlier declaration is discarded before
    # JSON::Validator (or any other consumer) ever sees the parsed Hash, and
    # both a schema check and a plain YAML.load succeed as if nothing were
    # wrong (samedis-care-issues#2657, #2658).
    #
    # Walks the Psych parse tree instead of the loaded value, since a loaded
    # Hash can no longer show that a key was ever repeated. Used in place of
    # YAML.load / YAML.load_file wherever this app's config YAML (or an
    # equivalent upload through AppAdminController) is parsed. Pass `path:`
    # when the source is a real file, so a duplicate-key error names the file
    # the way Psych.load_file's own syntax errors already do -- important
    # here because several callers loop over Dir.glob(*.yml).
    def self.load_yaml_no_dupes(yaml_source, path: nil)
      dupes = []
      find_duplicate_mapping_keys = lambda do |node|
        case node
        when Psych::Nodes::Mapping
          seen = {}
          node.children.each_slice(2) do |key_node, value_node|
            # A mapping key is ordinarily a scalar, but YAML also allows an
            # explicit complex key (`? [a, b]` / `? {a: b}`), which has no
            # single #value to compare or report. Such a key can't usefully
            # participate in this check either way, so skip past it rather
            # than crash -- the schema validation each caller runs right
            # after this will reject it on its own terms.
            if key_node.is_a?(Psych::Nodes::Scalar)
              key = key_node.value
              if seen.key?(key)
                dupes << "'#{key}' (line #{seen[key]}, again at line #{key_node.start_line + 1})"
              else
                seen[key] = key_node.start_line + 1
              end
            end
            find_duplicate_mapping_keys.call(value_node)
          end
        when Psych::Nodes::Sequence, Psych::Nodes::Document, Psych::Nodes::Stream
          node.children.each { |child| find_duplicate_mapping_keys.call(child) }
        end
      end
      find_duplicate_mapping_keys.call(Psych.parse_stream(yaml_source, filename: path))

      if dupes.any?
        location = "#{path}: " if path
        raise "#{location}Duplicate YAML mapping key(s) found, refusing to import: #{dupes.join(', ')}"
      end

      YAML.load(yaml_source, filename: path)
    end

    # Getter for turning this app's roles to yaml
    def import_roles
      app_roles.available
               .includes(:functionalities)
               .collect(&:seed_dump)
    end

    # Setter to import YML formatted roles into the app
    def import_roles=(data)
      _yaml_data = data.is_a?(String) ? self.class.load_yaml_no_dupes(data) : data
      # this will throw an exception if the data isn't valid to the schema
      _yaml_data.each do |role|
        begin
          JSON::Validator.validate!(role_schema, role)
        rescue => e
          puts "=" * 80
          puts "Error at role: #{JSON.pretty_generate(role)}"
          puts "-" * 80
          puts JSON.pretty_generate(role_schema)
          puts "=" * 80
          puts e.message
          raise e
        end
      end

      _yaml_data.each do |r|
        r = r.with_indifferent_access
        puts "importing role named: #{r[:name]}"
        role = roles.named(r[:name]).first_or_initialize
        role.attributes = r.slice(:name, :title, :title_translations, :description_translations)
        role.functionality_ids = r[:candos].collect do |c|
          f = app_functionalities.available.cando(c).first_or_create(title:"IMPORTED: #{c}", description:"IMPORTED: #{c}")
          f.id
        end.uniq.sort
        role.save!
      end
      # cache expiry
      ::User.cache_expire!
      true
    end

    # Getter for turning this app's roles locales to yaml
    def locale_import_roles
      _locales = translations.dup
      app_roles.order(name: 1).each do |role|
        _rld = role.locale_dump
        _locales.each do |l, _|
          _locales[l] ||= {}
          _locales[l].merge! _rld[l].compact # remove nil values
        end
      end
      _locales
    end

    # Setter to import YML formatted role locales into the app
    def locale_import_roles=(data)
      _yaml_data = data.is_a?(String) ? self.class.load_yaml_no_dupes(data) : data

      # this will throw an exception if the data isn't valid to the schema
      JSON::Validator.validate!(role_locale_schema, _yaml_data)

      _yaml_data.slice(*languages).each do |l, role_locales|
        I18n.locale = l
        role_locales.each do |role_name, attrs|
          r = app_roles.available.includes(:functionalities).find_by(name: role_name)
          next unless r.is_a?(Role)
          r.attributes = attrs.slice(*%w(title description)).reject{|k,v|v.blank?}.compact
          r.save! if r.changes.any?
        end
      end
      I18n.locale = I18n.default_locale
      true
    end

    # Seeds roles of an app via YML file into the database
    def seed_roles!
      _file = "#{dump_path_roles}/roles.yml"
      return false unless File.exist? _file rescue debugger
      puts "Seeding Roles for: #{name}"
      # pre-parsed here (rather than handing the raw text to the setter)
      # so a duplicate-key error names _file, same as its three siblings
      self.import_roles = self.class.load_yaml_no_dupes(File.read(_file), path: _file)
      true
    end

    # Seeds roles of all apps via YML files into the database
    def self.seed_roles!
      available.each do |app|
        app.seed_roles!
      end
    end

    # Writes the role locales of this app into YML files (one per language)
    def dump_role_locales
      FileUtils.mkdir_p dump_path_role_locales
      _roles = locale_import_roles
      return unless _roles.any?
      _roles.each do |lang, locales|
        { lang => locales }.to_yaml.to_file "#{dump_path_role_locales}/#{lang}.yml"
      end
    end

    # Writes the role locales of all apps into YML files (app dir with one file per language)
    def self.dump_role_locales
      available.each do |app|
        app.dump_role_locales
      end
    end

    # Writes dumps of an app's roles to YML file
    def dump_roles
      FileUtils.mkdir_p dump_path_roles
      _roles = import_roles
      return unless _roles.any?
      _roles.to_yaml.to_file "#{dump_path_roles}/roles.yml"
    end

    # Writes each app's roles to YML files
    def self.dump_roles
      available.each do |app|
        app.dump_roles
      end
    end

    # Updates the locales of an app's roles
    def seed_role_locales!
      Dir.glob("#{dump_path_role_locales}/*.yml").each do |yml_file|
        _locale = File.basename(yml_file, '.yml')
        puts "Seeding Role locales for (#{_locale}) app: #{name} from #{"#{dump_path_role_locales}/*.yml"}"
        # pre-parsed here (rather than handing the raw text to the setter)
        # so a duplicate-key error names yml_file -- the setter itself has
        # no way to know which of the Dir.glob'd files it was given
        self.locale_import_roles = self.class.load_yaml_no_dupes(File.read(yml_file), path: yml_file)
      end
    end

    # Updates the locales of each app's roles
    def self.seed_role_locales!
      available.each do |app|
        app.seed_role_locales!
      end
    end

    # All app candos as a Hash
    def import_candos
      app_functionalities.available.collect(&:seed_dump)
    end

    # Updates or creates app candos from a YML String or Hash
    def import_candos=(data)
      _yaml_data = data.is_a?(String) ? self.class.load_yaml_no_dupes(data) : data

      # this will throw an exception if the data isn't valid to the schema
      _yaml_data.each do |cando|
        begin
          JSON::Validator.validate!(cando_schema, cando)
        rescue => e
          puts "=" * 80
          puts "Error at cando: #{JSON.pretty_generate(cando)}"
          puts "=" * 80
          raise e
        end
      end
      _yaml_data.each do |c|
        c = c.with_indifferent_access
        f = app_functionalities.available.cando(c[:cando]).first_or_initialize
        f.attributes = c.slice(:title, :description)
        f.save!
      end
      true
    end

    # All locales to the candos of an app as a Hash
    def locale_import_candos
      _locales = translations.dup
      app_functionalities.order(module: 1, ident: 1).each do |func|
        _fld = func.locale_dump
        _locales.each do |l, _|
          _locales[l] ||= {}
          _locales[l].merge! _fld[l].compact # remove nil values
        end
      end
      _locales
    end

    # Updates or creates app cando locales from a YML String or Hash
    def locale_import_candos=(data)
      _yaml_data = data.is_a?(String) ? self.class.load_yaml_no_dupes(data) : data

      # this will throw an exception if the data isn't valid to the schema
      JSON::Validator.validate!(cando_locale_schema, _yaml_data)

      _yaml_data.slice(*languages).each do |l, candos|
        I18n.locale = l
        candos.each do |c, attrs|
          f = app_functionalities.available.cando(c).first
          next unless f.is_a?(Functionality)
          f.attributes = attrs.slice(*%w(title description)).reject{|k,v|v.blank?}.compact
          f.save! if f.changes.any?
        end
      end
      I18n.locale = I18n.default_locale
      true
    end

    # Writes the cando locales of this app to one YML file per language
    def dump_cando_locales
      FileUtils.mkdir_p dump_path_cando_locales
      _candos = locale_import_candos
      return unless _candos.any?
      _candos.each do |lang, locales|
        { lang => locales }.to_yaml.to_file "#{dump_path_cando_locales}/#{lang}.yml"
      end
    end

    # Writes each app's cando locales to one YML file per language
    def self.dump_cando_locales
      available.each do |app|
        app.dump_cando_locales
      end
    end

    # Imports all locales of an app's candos from YML files into database
    def seed_cando_locales!
      Dir.glob("#{dump_path_cando_locales}/*.yml").each do |yml_file|
        _locale = File.basename(yml_file, '.yml')
        puts "Seeding Cando locales (#{_locale}) for app: #{name}"
        # pre-parsed here (rather than handing the raw text to the setter)
        # so a duplicate-key error names yml_file -- the setter itself has
        # no way to know which of the Dir.glob'd files it was given
        self.locale_import_candos = self.class.load_yaml_no_dupes(File.read(yml_file), path: yml_file)
      end
    end

    # Imports all locales of each app's candos from YML files into database
    def self.seed_cando_locales!
      available.each do |app|
        app.seed_cando_locales!
      end
    end

    # Writes seed files of candos for an app to YML files
    def dump_candos
      FileUtils.mkdir_p dump_path_candos
      _candos = import_candos
      return unless _candos.any?
      _candos.to_yaml.to_file "#{dump_path_candos}/candos.yml"
    end

    # Writes seed files of candos for each app to YML files
    def self.dump_candos
      available.each do |app|
        app.dump_candos
      end
    end

    # Imports all candos for this app from YML files into database
    def seed_candos!
      _file = "#{dump_path_candos}/candos.yml"
      return false unless File.exist? _file

      # the duplicate-key check happens right here, with _file in hand for
      # the error message -- import_candos= receives an already-parsed,
      # already-checked Array (its `: data` branch) and just assigns it.
      # This used to run backwards: YAML.load_file parsed first with no
      # check at all, and the pre-parsed value bypassed import_candos='s
      # own check too, since that only fires on its String branch.
      self.import_candos = self.class.load_yaml_no_dupes(File.read(_file), path: _file)
      true
    end

    # Imports all candos of each app from YML files into database
    def self.seed_candos!
      available.each do |app|
        puts "Seeded Candos for: #{app.name}" if app.seed_candos!
      end
    end

    # dump everything of this app into YML files
    def dump
      dump_roles
      dump_role_locales
      dump_candos
      dump_cando_locales
    end

    # dump everything of each app into YML files
    def self.dump
      available.each &:dump
    end

    # login look of a new app, set when the app is created (by seed_app! on db:seed for every app of
    # config/apps, or by ensure_im_app! for the IM app): the light theme of the IM frontend
    # (src/theme.ts, palette `light`), i.e. primary, secondary, background and the page gradient (brand.pageGradient).
    # Secondary must stay set, the login page cannot build a palette without it.
    # Admins can change it in the app settings later.
    IM_DEFAULT_THEME = {
      mode: 'light',
      primary: { main: '#00788A', light: nil, dark: nil },
      secondary: { main: '#002D50', light: nil, dark: nil },
      background: {
        default: '#FFFFFF',
        advanced: 'linear-gradient(270deg, #00AFC3 0%, #0869B3 60%, #0A4F86 100%)'
      },
      components_care: { ui_kit: { action_button: { background_color: '#00788A' } } }
    }.freeze

    def self.im_default_theme
      Config::Theme.new(IM_DEFAULT_THEME.deep_dup)
    end

    # locales an app starts with when db:seed creates it
    SEED_LOCALES = %w(de-DE en-US fr-FR nl-NL ru-KG).freeze

    # Creates the app of config/apps/<app_name> on the first db:seed and returns it; an existing app is
    # returned as it is. A new app gets the IM login theme: without a stored theme its login pages show
    # the field defaults of Config::Theme (the old blue). config/apps/identity-management exists too, so
    # the IM app is created here as well, before seed! runs ensure_im_app!, whose create block then never runs.
    def self.seed_app!(app_name)
      available.named(app_name).first_or_create(
        system: true,
        short_name: app_name,
        parent: app_container,
        config: { locales: SEED_LOCALES }
      ) do |app|
        app.config.theme = im_default_theme
      end
    end

    def self.ensure_im_app!
      # Create Admin account
      ::User.global_admin.set(system: true, actor_id: Actors::User.global_admin.id)
      Actors::User.global_admin.set(system: true)

      app_im = Actors::App.available.named('identity-management').first_or_create(
        system: true,
        short_name: 'identity-management',
        parent: Actors::App.app_container
      ) do |app|
        app.config.theme = im_default_theme
      end

      app_im.ensure_defaults!

      # ensure default admin tenant with the default admin user as member
      admin_tenant = Actors::Tenant.where(name: 'system', parent: app_im.container_tenants).first_or_initialize(
        short_name: 'System',
        full_name: 'System',
        title: 'System',
        system: true
      )
      admin_tenant.save
      admin_tenant.ensure_defaults!
      admin_tenant.organization.ensure_defaults!

      app_im.admins.map_into! Actors::User.global_admin
    end

    def access_control
      @access_control ||= AccessControl.for_app(id)
    end

    # seed everything of this app from YML files to database
    def seed!
      ensure_defaults!
      _original_locales = config.locales.dup
      config.locales = %w(en-US de-DE fr-FR ru-RU nl-NL)
      seed_roles!
      seed_role_locales!
      seed_candos!
      seed_cando_locales!
      config.locales = _original_locales
      ensure_defaults!
      self.organization.app_defaults_import!
    end

    # seed everything of each app from YML files to database
    def self.seed!
      ensure_im_app!
      available.each &:seed!
      ensure_im_app!
    end

    def self.apps_for_views
      available.where(:name.ne => 'identity-management')
    end

    def self.create_app_views!
      apps_for_views.each &:create_app_view!
    end

    def self.drop_app_views!
      apps_for_views.each &:drop_app_view!
    end

    def view_name
      "view_#{name.underscore}_actors"
    end

    def create_app_view!
      _command = {
        create: view_name,
        viewOn: 'actors',
        pipeline: [
          {
            '$match' => {
              'deleted' => false
            }
          }, {
            '$match' => {
              '$or' => [
                { '_id' => id },
                { 'parent_ids' => id },
              ]
            }
          }
        ]
      }
      drop_app_view! # drop if exists
      Mongoid.client(:default).command **_command
    end

    def drop_app_view!
      Mongoid.client(:default)[view_name].drop
    end

  end

end
