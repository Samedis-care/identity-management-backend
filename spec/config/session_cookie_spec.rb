require 'rails_helper'

# The session cookie carries the OAuth state of a login round trip and must not go out over
# plain HTTP in production (samedis-care-issues#4029).
describe 'session cookie' do # rubocop:disable RSpec/DescribeClass
  let(:session_options) do
    Rails.application.middleware.find { |m| m.klass == ActionDispatch::Session::CookieStore }.args.last
  end

  it 'is Secure exactly in production' do
    expect(session_options).to eq(secure: Rails.env.production?)
  end

  # With secure: true, Rack only commits the session for requests it sees as HTTPS. TLS ends at
  # the proxy in front of the app, so the session (and with it every OAuth login) depends on the
  # proxy sending X-Forwarded-Proto.
  describe 'with the production setting' do
    let(:app) do
      inner = lambda do |env|
        env['rack.session'][:probe] = 1
        [200, {}, []]
      end
      ActionDispatch::Cookies.new(ActionDispatch::Session::CookieStore.new(inner, **session_options, secure: true))
    end

    def set_cookie(headers = {})
      env = Rack::MockRequest.env_for('http://example.org/api/v1/users/auth/google_oauth2', method: 'POST')
      env.merge!(Rails.application.env_config, headers)
      Array(app.call(env)[1]['set-cookie']).join("\n")
    end

    it 'writes a Secure session cookie behind a TLS-terminating proxy' do
      expect(set_cookie('HTTP_X_FORWARDED_PROTO' => 'https')).to match(/\A_session_id=[^;]+;.*\bsecure\b/i)
    end

    it 'writes a Secure session cookie on a direct HTTPS request' do
      expect(set_cookie('HTTPS' => 'on')).to match(/\A_session_id=[^;]+;.*\bsecure\b/i)
    end

    it 'writes no session cookie over plain HTTP' do
      expect(set_cookie).not_to include('_session_id=')
    end
  end
end
