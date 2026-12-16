# frozen_string_literal: true

require 'spec_helper'

# Unauthorized requests to the inspect pages are refused before the scenario is loaded.
# The few pages open to guests show a scenario to anyone who can read it through the API.
describe 'Authorizing the inspect pages', :etsource_fixture do
  let(:scenario) { create(:scenario) }

  def sign_in(user, admin: false, scenario_access: nil)
    generate_jwt(user)

    # The scopes of MyETM's session cookie
    scopes = 'openid profile email roles scenarios:read scenarios:write scenarios:delete'
    payload = jwt_payload(user, scopes:, scenario_access:)
    payload['user']['admin'] = admin

    cookies[Identity.config.session_cookie_name] =
      JWT.encode(payload, AuthorizationHelper.key, 'RS256', kid: 'test_key')
  end

  shared_examples_for 'a refused inspect request' do
    it 'does not load the scenario' do
      allow(Scenario).to receive(:find_for_calculation).and_call_original

      get "/inspect/#{scenario.id}/gqueries/test"

      expect(Scenario).not_to have_received(:find_for_calculation)
    end
  end

  context 'when not signed in' do
    it 'redirects to sign in at MyETM, returning to the page' do
      get "/inspect/#{scenario.id}/gqueries/test"

      return_to = "#{Identity.config.client_uri}/inspect/#{scenario.id}/gqueries/test"
      expect(response).to redirect_to(
        "#{Identity.config.issuer}/identity/sign_in?#{URI.encode_www_form(return_to:)}"
      )
    end

    it 'does not start a session' do
      get "/inspect/#{scenario.id}/gqueries/test"
      expect(response.headers['set-cookie']).to be_blank
    end

    it_behaves_like 'a refused inspect request'
  end

  context 'with a session cookie that is not a valid token' do
    before { cookies[Identity.config.session_cookie_name] = 'not-a-token' }

    it 'leaves the check to Rails, which redirects to sign in' do
      get "/inspect/#{scenario.id}/gqueries/test"
      expect(response).to redirect_to(sign_in_path)
    end

    it_behaves_like 'a refused inspect request'
  end

  context 'when signed in as a non-admin' do
    before { sign_in(create(:user)) }

    it 'responds with 404 Not Found' do
      get "/inspect/#{scenario.id}/gqueries/test"
      expect(response).to have_http_status(:not_found)
    end

    it_behaves_like 'a refused inspect request'
  end

  context 'when signed in as an admin' do
    before { sign_in(create(:user), admin: true) }

    # "_" used to create a new scenario. It is now an unknown ID, which is a 404 in production.
    it 'does not create a scenario for "_" as scenario ID' do
      scenario
      count = Scenario.count

      expect { get '/inspect/_/gqueries/test' }.to raise_error(ActiveRecord::RecordNotFound)
      expect(Scenario.count).to eq(count)
    end

    it 'loads the scenario' do
      allow(Scenario).to receive(:find_for_calculation).and_call_original

      get "/inspect/#{scenario.id}/gqueries/test"

      expect(Scenario).to have_received(:find_for_calculation)
    end
  end

  # InspectSignInGate sends visitors without a session cookie to sign in before Rails.
  # A cookie that is not a valid token gets past it, and Rails treats the visitor as a guest.
  def visit_as_guest
    cookies[Identity.config.session_cookie_name] = 'not-a-token'
  end

  shared_examples_for 'an inspect page open to guests' do |path|
    let(:url) { "/inspect/#{scenario.id}/#{path}" }

    it 'responds with 200 OK to a guest for a public scenario' do
      visit_as_guest
      get url
      expect(response).to have_http_status(:ok)
    end

    context 'when the scenario is private' do
      let(:user) { create(:user) }

      before { scenario.update!(private: true, bound: true) }

      it 'redirects a guest to sign in' do
        visit_as_guest
        get url
        expect(response).to redirect_to(sign_in_path)
      end

      it 'responds with 404 Not Found to a user without access' do
        sign_in(user)
        get url
        expect(response).to have_http_status(:not_found)
      end

      it 'responds with 200 OK to a user with read access' do
        sign_in(user, scenario_access: scenario_grant(read: [scenario.id]))
        get url
        expect(response).to have_http_status(:ok)
      end

      it 'responds with 200 OK to the creator of an unsaved scenario' do
        scenario.update!(bound: false, creator_id: user.id)
        sign_in(user)
        get url
        expect(response).to have_http_status(:ok)
      end

      it 'responds with 200 OK to an admin' do
        sign_in(create(:user), admin: true)
        get url
        expect(response).to have_http_status(:ok)
      end
    end
  end

  describe 'GET the gqueries' do
    it_behaves_like 'an inspect page open to guests', 'gqueries'
  end

  describe 'GET a gquery' do
    it_behaves_like 'an inspect page open to guests', 'gqueries/bar_demand'
  end

  describe 'GET a node' do
    it_behaves_like 'an inspect page open to guests', 'graphs/energy/nodes/foo'
  end

  describe 'GET a layout' do
    it_behaves_like 'an inspect page open to guests', 'layouts/energy.json'
  end
end
