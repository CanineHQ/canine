# frozen_string_literal: true

module CrossAccountResourceFallback
  extend ActiveSupport::Concern

  private

  def promptable_cross_account_request?
    user_signed_in? &&
      current_account.present? &&
      request.get? &&
      request.format.html? &&
      !turbo_frame_request?
  end

  def prompt_switch_for_project(id)
    return false unless promptable_cross_account_request?
    return false unless id.to_s.match?(/\A\d+\z/)

    project = Project.includes(cluster: :account).find_by(id: id)
    account_user = other_account_user_for(project&.account)
    return false unless account_user

    visible = Projects::VisibleToUser.execute(account_user: account_user).projects.exists?(id: project.id)
    return false unless visible

    render_switch_account_prompt(resource: project, target_account: project.account, resource_label: "project")
  end

  def prompt_switch_for_cluster(id)
    return false unless promptable_cross_account_request?
    return false unless id.to_s.match?(/\A\d+\z/)

    cluster = Cluster.includes(:account).find_by(id: id)
    account_user = other_account_user_for(cluster&.account)
    return false unless account_user

    visible = Clusters::VisibleToUser.execute(account_user: account_user).clusters.exists?(id: cluster.id)
    return false unless visible

    render_switch_account_prompt(resource: cluster, target_account: cluster.account, resource_label: "cluster")
  end

  def prompt_switch_for_add_on(id)
    return false unless promptable_cross_account_request?
    return false unless id.to_s.match?(/\A\d+\z/)

    add_on = AddOn.includes(cluster: :account).find_by(id: id)
    account_user = other_account_user_for(add_on&.account)
    return false unless account_user

    visible = AddOns::VisibleToUser.execute(account_user: account_user).add_ons.exists?(id: add_on.id)
    return false unless visible

    render_switch_account_prompt(resource: add_on, target_account: add_on.account, resource_label: "add-on")
  end

  def prompt_switch_for_agent_computer(id)
    return false unless promptable_cross_account_request?
    return false unless id.to_s.match?(/\A\d+\z/)

    agent_computer = AgentComputer.includes(account_user: :account).find_by(id: id)
    target_account = agent_computer&.account
    return false unless AgentComputer.enabled_for?(target_account)
    return false unless other_account_user_for(target_account)

    render_switch_account_prompt(resource: agent_computer, target_account: target_account, resource_label: "agent computer")
  end

  def prompt_switch_for_team(id)
    return false unless promptable_cross_account_request?
    return false if id.blank?

    team = Team.includes(:account).friendly.find(id)
    account_user = other_account_user_for(team.account)
    return false unless account_user

    policy = AccountPolicy.new(account_user, team.account)
    permission = :"#{action_name}?"
    return false unless policy.respond_to?(permission) && policy.public_send(permission)

    render_switch_account_prompt(resource: team, target_account: team.account, resource_label: "team")
  rescue ActiveRecord::RecordNotFound
    false
  end

  def other_account_user_for(target_account)
    return nil unless target_account && target_account != current_account

    current_user.account_users.find_by(account: target_account)
  end

  def render_switch_account_prompt(resource:, target_account:, resource_label:)
    @target_account = target_account
    @resource_name = resource.try(:name)
    @resource_label = resource_label
    @return_to = request.fullpath

    render "shared/switch_account_prompt", layout: "application", status: :ok
    true
  end
end
