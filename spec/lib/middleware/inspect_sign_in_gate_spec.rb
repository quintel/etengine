# frozen_string_literal: true

require 'spec_helper'

describe InspectSignInGate do
  let(:app) { ->(_env) { [200, {}, ['app']] } }
  let(:gate) { Rack::MockRequest.new(described_class.new(app)) }
  let(:cookie) { "#{Identity.config.session_cookie_name}=token" }

  # A full URL, so a path starting with "//" is not read as a host.
  def request_path(path, env = {})
    gate.get("http://www.example.com#{path}", env)
  end

  def sign_in_redirect?(response)
    response.status == 302 && response.location.start_with?("#{Identity.config.issuer}/identity/sign_in?")
  end

  inspect_paths = %w[
    /inspect /inspect/ /inspect.json /inspect/1/gqueries //inspect/1/gqueries /inspect//1/gqueries
  ]

  inspect_paths.each do |path|
    it "sends #{path} without a session cookie to sign in" do
      expect(sign_in_redirect?(request_path(path))).to be(true)
    end

    it "passes #{path} with a session cookie" do
      expect(request_path(path, 'HTTP_COOKIE' => cookie).body).to eq('app')
    end
  end

  %w[/ /api/v3/scenarios/1 /inspector /auth/identity].each do |path|
    it "passes #{path} without a session cookie" do
      expect(request_path(path).body).to eq('app')
    end
  end

  it 'sends an empty session cookie to sign in' do
    response = request_path('/inspect', 'HTTP_COOKIE' => "#{Identity.config.session_cookie_name}=")
    expect(sign_in_redirect?(response)).to be(true)
  end

  it 'returns to the requested page, query included' do
    location = URI.parse(request_path('/inspect/1/gqueries?search=bar').location)

    expect(Rack::Utils.parse_query(location.query)['return_to'])
      .to eq("#{Identity.config.client_uri}/inspect/1/gqueries?search=bar")
  end
end
