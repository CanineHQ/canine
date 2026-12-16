require "rails_helper"

RSpec.describe Llm::Chatgpt do
  let(:account) { create(:account) }
  let(:key) do
    account.agent_provider_keys.create!(provider: "chatgpt", api_key: "old-token", refresh_token: "refresh-1",
                                        expires_at: 1.minute.from_now, external_account_id: "acct-1")
  end

  def jwt(claims) = "x.#{Base64.urlsafe_encode64(claims.to_json, padding: false)}.sig"

  it "refreshes an expiring token, sends a Responses request and reads the streamed reply as a chat message" do
    stub_request(:post, "https://auth.openai.com/oauth/token")
      .with(body: hash_including("grant_type" => "refresh_token", "refresh_token" => "refresh-1"))
      .to_return(body: { access_token: jwt(exp: 1.hour.from_now.to_i), refresh_token: "refresh-2" }.to_json)
    completed = { type: "response.completed", response: {
      status: "completed", usage: { input_tokens: 12, output_tokens: 3, input_tokens_details: { cached_tokens: 4 } },
      output: [ { type: "message", content: [ { type: "output_text", text: "On it" } ] },
                { type: "function_call", call_id: "call_2", name: "finish", arguments: '{"summary":"done"}' } ]
    } }
    request = stub_request(:post, "https://chatgpt.com/backend-api/codex/responses")
      .with(headers: { "chatgpt-account-id" => "acct-1" })
      .to_return(body: "event: response.created\ndata: {\"type\":\"response.created\"}\n\nevent: response.completed\ndata: #{completed.to_json}\n\n")

    reply = key.client.chat(model: "chatgpt/gpt-6.2-sol", tools: [ { type: "function", function: { name: "finish", parameters: {} } } ], messages: [
      { role: "system", content: "Be helpful" }, { role: "user", content: "Start now." },
      { role: "assistant", content: nil, tool_calls: [ { "id" => "call_1", "function" => { "name" => "look", "arguments" => "{}" } } ] },
      { role: "tool", tool_call_id: "call_1", content: "a page" }
    ])

    expect(request.with { |r|
      body = JSON.parse(r.body)
      body["model"] == "gpt-6.2-sol" && body["instructions"] == "Be helpful" && body["stream"] && body["store"] == false &&
        body["input"].map { |i| i["type"] || i["role"] } == %w[user function_call function_call_output] &&
        body["tools"] == [ { "type" => "function", "name" => "finish", "parameters" => {}, "strict" => false } ]
    }).to have_been_made
    expect(key.reload.refresh_token).to eq("refresh-2")
    expect(reply.message).to eq("role" => "assistant", "content" => "On it", "tool_calls" => [
      { "id" => "call_2", "type" => "function", "function" => { "name" => "finish", "arguments" => '{"summary":"done"}' } }
    ])
    expect(reply.usage).to include(input_tokens: 12, output_tokens: 3, cached_tokens: 4, cost_usd: 0.0, finish_reason: "tool_calls")
  end
end
