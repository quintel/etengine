# frozen_string_literal: true

require 'spec_helper'

describe 'Opening the home page' do
  def sign_in(user, admin:)
    generate_jwt(user)

    payload = jwt_payload(user, scopes: 'openid profile email roles')
    payload['user']['admin'] = admin

    cookies[Identity.config.session_cookie_name] =
      JWT.encode(payload, AuthorizationHelper.key, 'RS256', kid: 'test_key')
  end

  it 'sends a guest to sign in' do
    get '/'
    expect(response).to redirect_to('/auth/identity')
  end

  it 'sends a signed-in user who is not an admin to MyETM' do
    sign_in(create(:user), admin: false)

    get '/'
    expect(response).to redirect_to(Settings.identity.issuer)
  end

  it 'sends an admin to the inspect pages' do
    sign_in(create(:user), admin: true)

    get '/'
    expect(response).to redirect_to(inspect_root_path(api_scenario_id: Scenario.last.id))
  end
end
