source 'https://rubygems.org'
git_source(:github) { |repo| "https://github.com/#{repo}.git" }

gem 'rails', '~> 8.1'

gem 'bcrypt'
gem 'bootsnap', require: false
gem 'csv'
gem 'enumerize'
gem 'ffaker'
# Pinned explicitly: SafeHtmlValidator depends on it directly as a security
# control, not just via actionview/rails-html-sanitizer's transitive resolution.
gem 'loofah'
gem 'mongoid'
gem 'mongoid-locker'
gem 'mongoid_rails_migrations'
gem 'mongoid_search'
gem 'mongoid-tree', require: 'mongoid/tree'
gem 'nokogiri'
gem 'psych'
gem 'snappy'
gem 'strip_attributes'

gem 'oj'

# Fastest solution for JSON:API serialization
gem 'jsonapi-serializer'

gem 'kaminari-mongoid'

# Integration rspec tests as source for describing swagger 2.0
gem 'json-schema_builder'
gem 'rspec'
gem 'rspec-rails'

# Replacement for ActiveStorage to use S3 stored file uploads with mongodb
gem 'aws-sdk-s3'
gem 'aws-sdk-sesv2'
gem 'shrine'
gem 'shrine-mongoid'

# For imageprocessing in shrine uploaders
gem 'image_processing'
# used directly by DeviseMailer#build_logo to sniff the configured mail logo;
# otherwise only a transitive dependency (activestorage, which we do not load)
gem 'marcel'
gem 'ruby-vips'

# HTTP client for microservice communication
gem 'sawyer'

# user registration and login
# use fork of active_model_otp with updated dependencies
gem 'active_model_otp', git: 'https://github.com/neongrau/active_model_otp.git'
gem 'devise-doorkeeper'
gem 'doorkeeper'
gem 'doorkeeper-mongodb', '~> 5'
gem 'figjam'
gem 'omniauth', '>= 1.9.2'
gem 'omniauth-apple'
gem 'omniauth-google-oauth2'
gem 'omniauth-microsoft_graph'
gem 'omniauth-rails_csrf_protection'
gem 'recaptcha', require: 'recaptcha/rails'
gem 'tzinfo-data'
# server-side password strength check (mirrors identity-management-frontend's
# react-password-strength-bar, which also wraps zxcvbn) — issue #2425
gem 'zxcvbn-ruby', require: 'zxcvbn'

# Browser detection for account activity
gem 'browser', require: 'browser/browser'
gem 'geocoder'
gem 'maxminddb'

# monitoring
gem 'httparty'
gem 'sentry-rails'
gem 'sentry-ruby'

# excel generator
gem 'caxlsx'

gem 'rqrcode'

# HTTP server
gem 'puma'

gem 'awesome_print'

gem 'parallel'
gem 'ruby-progressbar'

gem 'rbtrace'

group :development, :test, :live, :local_dev, :staging do
  # Call 'byebug' anywhere in the code to stop execution and get a debugger console
  gem 'abbrev'
  gem 'brakeman'
  gem 'byebug', platforms: [:mri, :mingw, :x64_mingw]
  gem 'clipboard'
  gem 'colorize'
  gem 'mongo_logs_on_roids'
  gem 'prism'
  gem 'rubocop', require: false
  gem 'rubocop-factory_bot', require: false
  gem 'rubocop-rails', require: false
  gem 'rubocop-rspec', require: false
  gem 'rubocop-rspec_rails', require: false
end

group :development do
  gem 'listen'
end

group :local_dev, :live, :dev do
  # Held below 5.3: config/environments/local_dev.rb requires it late (after the engine's
  # before_configuration hook), which crashes RAILS_ENV=local_dev on >= 5.3
  # (NoMethodError record_call_sites_in_development). Tracked in
  # Samedis-care/samedis-care-issues#3884; lift once the require moves into Bundler.require.
  gem 'rails_semantic_logger', '< 5.3', require: false
end

