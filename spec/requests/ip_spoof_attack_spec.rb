require 'rails_helper'

# Samedis-care/samedis-care-issues#4017: a request whose Client-IP header is not among its
# X-Forwarded-For addresses makes the first request.remote_ip call raise
# ActionDispatch::RemoteIp::IpSpoofAttackError (RemoteIp installs a lazy GetIp; at log level :info
# that first call is Rails::Rack::Logger). That happens in the middleware stack, outside ShowExceptions
# and Sentry::Rails::CaptureExceptions, so no controller rescue_from sees it and the request ends as
# a Puma 500; the Puma integration (Sentry::Puma#lowlevel_error) then reported it to Sentry. Anyone
# can send these headers, so it is junk traffic that must not create events.
RSpec.describe 'Client-IP / X-Forwarded-For mismatch', type: :request do
  let(:spoofed_headers) { { 'HTTP_CLIENT_IP' => '1.2.3.4', 'HTTP_X_FORWARDED_FOR' => '5.6.7.8' } }
  let(:error) { ActionDispatch::RemoteIp::IpSpoofAttackError.new('IP spoofing attack?!') }

  it 'is raised by the middleware stack, with no controller frame (why a rescue_from cannot handle it)',
     :aggregate_failures do
    expect { get '/health', headers: spoofed_headers }
      .to raise_error(ActionDispatch::RemoteIp::IpSpoofAttackError) { |e| expect(e.backtrace.grep(%r{app/controllers})).to be_empty }
  end

  it 'is excluded from Sentry reporting' do
    expect(Sentry.configuration.exception_class_allowed?(error)).to be(false)
  end

  it 'still reports other exceptions' do
    expect(Sentry.configuration.exception_class_allowed?(RuntimeError.new('boom'))).to be(true)
  end
end
