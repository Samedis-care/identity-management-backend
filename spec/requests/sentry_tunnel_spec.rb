require 'rails_helper'

# Samedis-care/samedis-care-issues#4014: the unauthenticated Sentry tunnel raised for every request
# that was not an envelope for our own DSN, and the rescue reported that to Sentry. A single scanner
# produced thousands of events. Client errors are now a plain 400; only our own misconfiguration
# is still an error.
RSpec.describe 'Sentry tunnel' do
  let(:dsn) { 'https://abc123@sentry.domain.local/2' }
  let(:path) { '/api/error-reporting' }
  let(:envelope_headers) { { 'CONTENT_TYPE' => 'application/x-sentry-envelope' } }

  def envelope(dsn_value)
    header = dsn_value.nil? ? {} : { dsn: dsn_value }
    "#{JSON.generate(header)}\n{\"type\":\"event\"}\n{}"
  end

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('SENTRY_DSN_FRONTEND').and_return(dsn)
    allow(Sentry).to receive(:capture_exception)
    allow(Net::HTTP).to receive(:start)
  end

  shared_examples 'a rejected request' do
    it 'answers 400 without reporting to Sentry or forwarding', :aggregate_failures do
      post_body

      expect(response).to have_http_status(:bad_request)
      expect(Sentry).not_to have_received(:capture_exception)
      expect(Net::HTTP).not_to have_received(:start)
    end
  end

  context 'with a body that is not a Sentry envelope (scanner traffic)' do
    let(:post_body) { post path, params: { foo: 'bar' } } # multipart form, as the scanner sent it

    it_behaves_like 'a rejected request'
  end

  context 'with an empty body' do
    let(:post_body) { post path, params: '', headers: envelope_headers }

    it_behaves_like 'a rejected request'
  end

  context 'with a binary body that is not valid UTF-8' do
    let(:post_body) { post path, params: "\xFF\xFE\x00\n\x80".b, headers: envelope_headers }

    it_behaves_like 'a rejected request'
  end

  context 'with a header that is valid JSON but not an object' do
    let(:post_body) { post path, params: "[1,2]\n{}", headers: envelope_headers }

    it_behaves_like 'a rejected request'
  end

  context 'with an unparsable dsn' do
    let(:post_body) { post path, params: envelope('http://bad host/2'), headers: envelope_headers }

    it_behaves_like 'a rejected request'
  end

  context 'with a dsn for another host' do
    let(:post_body) { post path, params: envelope('https://abc123@evil.example.com/2'), headers: envelope_headers }

    it_behaves_like 'a rejected request'
  end

  context 'with a dsn for another project id' do
    let(:post_body) { post path, params: envelope('https://abc123@sentry.domain.local/99'), headers: envelope_headers }

    it_behaves_like 'a rejected request'
  end

  context 'with a valid envelope for our own dsn' do
    let(:upstream) { instance_double(Net::HTTPOK, code: '200', body: '') }

    before do
      http = instance_double(Net::HTTP)
      allow(http).to receive(:request).and_return(upstream)
      allow(Net::HTTP).to receive(:start).and_yield(http)
    end

    it 'forwards it to the project envelope endpoint and answers 200', :aggregate_failures do
      post path, params: envelope(dsn), headers: envelope_headers

      expect(response).to have_http_status(:ok)
      expect(Net::HTTP).to have_received(:start).with('sentry.domain.local', 443, hash_including(use_ssl: true))
    end
  end

  context 'when the tunnel is not configured' do
    let(:dsn) { '' }

    it 'is still an error and is reported', :aggregate_failures do
      post path, params: envelope('https://abc123@sentry.domain.local/2'), headers: envelope_headers

      expect(response).to have_http_status(:internal_server_error)
      expect(Sentry).to have_received(:capture_exception)
    end
  end
end
