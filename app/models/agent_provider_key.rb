# == Schema Information
#
# Table name: agent_provider_keys
#
#  id                  :bigint           not null, primary key
#  api_key             :text             not null
#  expires_at          :datetime
#  last_used_at        :datetime
#  name                :string
#  provider            :string           default("openrouter"), not null
#  refresh_token       :text
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  account_id          :bigint           not null
#  external_account_id :string
#
# Indexes
#
#  index_agent_provider_keys_on_account_id  (account_id)
#
# Foreign Keys
#
#  fk_rails_...  (account_id => accounts.id)
#
class AgentProviderKey < ApplicationRecord
  # openrouter: an OpenRouter API key. chatgpt: a "Sign in with ChatGPT" login (Llm::ChatgptLogin), whose api_key is
  # an access token refreshed as it expires, and whose calls are paid by the person's ChatGPT plan.
  PROVIDERS = { "openrouter" => "OpenRouter", "chatgpt" => "ChatGPT" }.freeze
  CHATGPT_PREFIX = "chatgpt/" # models run on a ChatGPT login are named "chatgpt/<model>"; every other id is OpenRouter's

  belongs_to :account

  validates :api_key, presence: true
  validates :provider, inclusion: { in: PROVIDERS.keys }

  def self.provider_for(model)
    model.to_s.start_with?(CHATGPT_PREFIX) ? "chatgpt" : "openrouter"
  end

  # The account's key that can run this model (in a scope: account.agent_provider_keys.for_model(model))
  def self.for_model(model)
    find_by(provider: provider_for(model))
  end

  def chatgpt? = provider == "chatgpt"

  # The client that calls models with this key: Llm::OpenRouter or Llm::Chatgpt, which answer the same way
  def client
    chatgpt? ? Llm::Chatgpt.new(self) : Llm::OpenRouter.new(api_key)
  end

  def masked
    chatgpt? ? "signed in" : "#{api_key.first(6)}…#{api_key.last(4)}"
  end

  # Store a ChatGPT login's tokens (Llm::ChatgptLogin::Tokens)
  def assign_chatgpt_tokens(tokens)
    assign_attributes(provider: "chatgpt", api_key: tokens.access_token, refresh_token: tokens.refresh_token, expires_at: tokens.expires_at,
                      external_account_id: tokens.account_id || external_account_id, name: tokens.email || name)
  end

  # A ChatGPT login's access token, refreshed first if it's about to expire (or force). Locked, so runs going at once
  # don't each spend the refresh token: OpenAI rejects one used twice.
  def fresh_access_token!(force: false)
    return api_key unless chatgpt?
    return api_key unless force || expires_at.nil? || expires_at < Llm::Chatgpt::REFRESH_BEFORE.from_now

    seen = api_key
    with_lock do
      # Another run refreshed it while this one waited for the lock
      next if api_key != seen && expires_at&.future?

      assign_chatgpt_tokens(Llm::ChatgptLogin.refresh(refresh_token))
      save!
    end
    api_key
  end
end
