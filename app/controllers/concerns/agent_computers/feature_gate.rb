# Agent computer pages 404 for accounts without the agent_computers flag (AgentComputer.enabled_for?)
module AgentComputers::FeatureGate
  extend ActiveSupport::Concern

  included do
    before_action :require_agent_computers_feature
  end

  private

  def require_agent_computers_feature
    return if AgentComputer.enabled_for?(current_account)

    agent_computer_id = params[:agent_computer_id] || params[:id]
    return if agent_computer_id.present? && prompt_switch_for_agent_computer(agent_computer_id)

    raise ActionController::RoutingError, "Not Found"
  end
end
