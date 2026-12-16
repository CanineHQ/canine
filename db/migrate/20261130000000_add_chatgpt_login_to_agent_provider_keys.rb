class AddChatgptLoginToAgentProviderKeys < ActiveRecord::Migration[7.2]
  def change
    # For "Sign in with ChatGPT" keys: api_key holds the access token, refreshed with refresh_token before expires_at
    add_column :agent_provider_keys, :refresh_token, :text
    add_column :agent_provider_keys, :expires_at, :datetime
    add_column :agent_provider_keys, :external_account_id, :string
  end
end
