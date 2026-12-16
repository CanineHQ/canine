require "rails_helper"

RSpec.describe "Sign in with ChatGPT", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:account) { create(:account) }

  before do
    sign_in account.owner
    Flipper.enable(:agent_computers, account)
  end

  it "shows a code, waits while it's pending, then saves the login as the account's ChatGPT key" do
    stub_request(:post, "https://auth.openai.com/api/accounts/deviceauth/usercode")
      .to_return(body: { device_auth_id: "dev-1", user_code: "ABCD-1234", interval: "5" }.to_json)
    poll = stub_request(:post, "https://auth.openai.com/api/accounts/deviceauth/token").to_return(status: 403)
    claims = { email: "me@example.com", "https://api.openai.com/auth" => { chatgpt_account_id: "acct-1" } }
    id_token = "x.#{Base64.urlsafe_encode64(claims.to_json, padding: false)}.sig"
    stub_request(:post, "https://auth.openai.com/oauth/token")
      .with(body: hash_including("grant_type" => "authorization_code", "code" => "auth-code", "code_verifier" => "verifier"))
      .to_return(body: { access_token: "access", refresh_token: "refresh", id_token: }.to_json)

    get agent_computers_path # with nothing set up, the intro walks through a cluster, then agent keys
    expect(response.body).to include("Set up a cluster", "Add agent keys", agent_provider_keys_path)

    post agent_provider_keys_chatgpt_login_path
    follow_redirect!
    expect(response.body).to include("ABCD-1234")

    get agent_provider_keys_chatgpt_login_path(format: :json)
    expect(response.parsed_body).to eq("done" => false)

    poll.to_return(body: { authorization_code: "auth-code", code_verifier: "verifier", code_challenge: "c" }.to_json)
    get agent_provider_keys_chatgpt_login_path(format: :json)
    expect(response.parsed_body).to eq("done" => true, "redirect" => agent_provider_keys_path)

    key = account.agent_provider_keys.sole
    expect(key).to have_attributes(provider: "chatgpt", api_key: "access", refresh_token: "refresh", external_account_id: "acct-1", name: "me@example.com")
    expect(account.agent_provider_keys.for_model("chatgpt/gpt-6.2-sol")).to eq(key)
    get agent_provider_keys_path
    expect(response.body).to include("Signed in with ChatGPT as me@example.com", "Sign out")
    get agent_computers_path
    expect(response.body).to include("line-through\">Add agent keys") # that step's done
  end
end
