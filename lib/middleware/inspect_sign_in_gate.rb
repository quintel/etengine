# frozen_string_literal: true

# Sends requests for the inspect pages that carry no session cookie to MyETM's sign-in page, before
# Rails handles them. Only signed-in users see these pages, and a visitor turned away here costs no
# session row, scenario load or calculation.
#
# Only the cookie's presence is checked. Rails verifies the cookie, as for every other request.
class InspectSignInGate
  # Matched against the path as the router normalizes it, which collapses repeated slashes.
  INSPECT_PATH = %r{\A/inspect(?:[/.]|\z)}

  def initialize(app)
    @app = app
  end

  def call(env)
    request = Rack::Request.new(env)

    if inspect_path?(request) && request.cookies[Identity.config.session_cookie_name].blank?
      [302, { 'location' => sign_in_url(request), 'cache-control' => 'no-store' }, []]
    else
      @app.call(env)
    end
  end

  private

  def inspect_path?(request)
    ActionDispatch::Journey::Router::Utils.normalize_path(request.path_info).match?(INSPECT_PATH)
  end

  # MyETM's sign-in page, which sends the visitor back to the requested page afterwards.
  def sign_in_url(request)
    uri = URI.parse(Identity.config.issuer)
    uri.path = '/identity/sign_in'
    uri.query = { return_to: "#{Identity.config.client_uri}#{request.fullpath}" }.to_query

    uri.to_s
  end
end
