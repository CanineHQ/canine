# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Default organization and cross-org permalink switching", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:user) { create(:user) }
  let!(:org_a) { create(:account, owner: user, name: "Alpha Org") }
  let!(:org_b) { create(:account, owner: user, name: "Beta Org") }

  describe "default organization" do
    it "lets a user set a default organization, persists it across sign-in, and clears it on membership removal" do
      sign_in user

      patch set_default_account_path(org_b)
      expect(response).to redirect_to(root_path)
      expect(user.reload.default_account).to eq(org_b)

      sign_out user
      post user_session_path, params: { user: { email: user.email, password: "password" } }
      expect(session[:account_id]).to eq(org_b.id)

      # Removing membership clears default_account_id and falls back safely
      AccountUser.find_by!(user: user, account: org_b).destroy!
      expect(user.reload.default_account_id).to be_nil
      expect(user.preferred_account).to eq(org_a)
    end
  end

  describe "cross-org permalink prompt-to-switch" do
    let!(:cluster_b) { create(:cluster, account: org_b, name: "beta-cluster") }
    let!(:project_b) { create(:project, cluster: cluster_b, account: org_b, name: "beta-app") }
    let!(:add_on_b) { create(:add_on, cluster: cluster_b, name: "beta-redis") }
    let!(:team_b) { create(:team, account: org_b, name: "beta-team") }
    let!(:computer_b) do
      AgentComputer.create!(name: "beta-desk", cluster: cluster_b, account_user: org_b.account_users.find_by!(user: user))
    end
    let!(:other_org) { create(:account, name: "Secret Org") }
    let!(:other_cluster) { create(:cluster, account: other_org, name: "secret-cluster") }
    let!(:other_project) { create(:project, cluster: other_cluster, account: other_org, name: "secret-app") }

    before do
      sign_in user
      put switch_account_path(org_a)
    end

    it "prompts to switch on accessible cross-org permalinks (top-level and nested) and redirects back after switching" do
      # Top-level project permalink
      get project_path(project_b)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Switch organization?")
      expect(response.body).to include("Beta Org")
      expect(response.body).to include("beta-app")
      expect(session[:account_id]).to eq(org_a.id)

      # Nested project permalink
      get project_environment_variables_path(project_b)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Switch organization?")
      expect(response.body).to include("Beta Org")

      # Cluster permalink
      get cluster_path(cluster_b)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("beta-cluster")
      expect(response.body).to include("Beta Org")

      # Add-on permalink
      get add_on_path(add_on_b)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("beta-redis")
      expect(response.body).to include("Beta Org")

      # Team permalink
      get team_path(team_b)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("beta-team")
      expect(response.body).to include("Beta Org")

      # Agent computer permalink (even when feature flag is off on org_a)
      Flipper.enable(:agent_computers, org_b)
      get edit_agent_computer_path(computer_b)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("beta-desk")
      expect(response.body).to include("Beta Org")

      # Confirming switch updates session and redirects back to the permalink
      put switch_account_path(org_b, return_to: project_environment_variables_path(project_b))
      expect(session[:account_id]).to eq(org_b.id)
      expect(response).to redirect_to(project_environment_variables_path(project_b))
    end

    it "does not prompt for inaccessible orgs, team-restricted resources, or non-GET requests, and blocks open redirects" do
      # Inaccessible org -> no leakage
      get project_path(other_project)
      expect(response).to redirect_to(projects_path)
      expect(response.body).not_to include("Secret Org")

      # Team-restricted member in org_b cannot see project_b -> no prompt
      member = create(:user)
      create(:account_user, account: org_a, user: member, role: :member)
      create(:account_user, account: org_b, user: member, role: :member)
      create(:team, account: org_b, name: "Restricted Team")

      sign_in member
      put switch_account_path(org_a)
      get project_path(project_b)
      expect(response).to redirect_to(projects_path)
      expect(response.body).not_to include("Beta Org")

      # Non-GET request never prompts
      sign_in user
      put switch_account_path(org_a)
      delete project_path(project_b)
      expect(response).to redirect_to(projects_path)

      # Open redirect protection on switch
      put switch_account_path(org_b, return_to: "https://evil.example/phish")
      expect(response).to redirect_to(root_path)

      put switch_account_path(org_b, return_to: "//evil.example/phish")
      expect(response).to redirect_to(root_path)
    end
  end
end
