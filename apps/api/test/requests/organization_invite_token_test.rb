require "test_helper"

class OrganizationInviteTokenTest < ActionDispatch::IntegrationTest
  test "no response carries the invite token, whatever the environment" do
    admin = users(:admin)
    token = Auth::IssueSessionService.call(user: admin, request_id: "req_invite", trace_id: "trace_invite").token
    headers = { "Authorization" => "Bearer #{token}" }

    %w[development test production].each do |environment|
      in_environment(environment) do
        post "/api/v1/organization/invites", params: { invite: { email: "#{environment}@example.com", role: "operator" } }, headers: headers, as: :json
        assert_response :created
        assert_no_token environment

        get "/api/v1/organization", headers: headers
        assert_response :ok
        assert_no_token environment
      end
    end
  end

  private

  def assert_no_token(environment)
    assert_no_match(/token/i, response.body, environment)
    digests = OrganizationInvite.pluck(:token_digest)
    candidates = response.body.scan(/[\w-]{20,}/)
    assert_empty candidates.map { |value| Auth::TokenService.digest(value) } & digests, environment
  end

  def in_environment(name)
    original = Rails.env
    Rails.env = name
    yield
  ensure
    Rails.env = original
  end
end
