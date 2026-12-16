# How agents call models, per account: OpenRouter keys (shown masked, never in full) and the ChatGPT sign-in
# (AgentProviderKeys::ChatgptLoginsController).
class AgentProviderKeysController < AgentComputers::BaseController
  skip_before_action :set_agent_computer # the account's keys, not one computer's

  def index
    @keys = current_account.agent_provider_keys.order(:created_at)
    @key = AgentProviderKey.new
  end

  def create
    @key = current_account.agent_provider_keys.new(params.require(:agent_provider_key).permit(:name, :api_key).merge(provider: "openrouter"))
    if @key.save
      redirect_to agent_provider_keys_path, notice: "Key added."
    else
      @keys = current_account.agent_provider_keys.order(:created_at)
      render :index, status: :unprocessable_entity
    end
  end

  def destroy
    current_account.agent_provider_keys.find(params[:id]).destroy!
    redirect_to agent_provider_keys_path, status: :see_other, notice: "Key deleted."
  end
end
