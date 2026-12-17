require 'rails_helper'

# /api-docs/v1/swagger.yaml and other guessed file names raised ActionView::MissingTemplate (500),
# and an unknown name without an extension showed the first spec, the internal one.
RSpec.describe 'API docs', :aggregate_failures, type: :request do
  %w[/api-docs /api-docs/v1/public /api-docs/v1/public.html /api-docs/v1/public/index.html].each do |path|
    it "shows the public spec at #{path}" do
      get path

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('text/html')
      expect(response.body).to include("const currentSpecUrl = '/api-docs/v1/public.yaml'")
    end
  end

  it 'serves the published bundle' do
    get '/api-docs/v1/public.yaml'

    expect(response).to have_http_status(:ok)
    expect(response.body).to start_with('---').or start_with('openapi:')
  end

  %w[
    /api-docs/v1/swagger.yaml
    /api-docs/v1/public.json
    /api-docs/v1/swagger
    /api-docs/v1/swagger/index.html
    /api-docs/v9/public
  ].each do |path|
    it "answers 404 at #{path}" do
      get path

      expect(response).to have_http_status(:not_found)
      expect(response.body).to be_empty
    end
  end
end
