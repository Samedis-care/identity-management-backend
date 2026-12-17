class OpenapiSpecsController < ActionController::Base

  require "#{Rails.root}/lib/generators/openapi_spec/lib/helpers"

  # Published bundles (public/api-docs/v1/*.yaml) are served as static files, so a request that gets
  # here with an extension other than .html names a file that does not exist.
  def show
    @specs = OpenapiSpec::Helpers.available_specs
    spec = @specs.find { |s| s[:version] == params[:version] && s[:name] == params[:spec] }
    return head :not_found if spec.nil? || [nil, 'html'].exclude?(params[:format])

    @current_spec_url = spec[:url]

    render 'openapi_specs/show', formats: [:html]
  end

end
