# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Tenant query scoping", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:account) { create(:account) }
  let(:user) { account.owner }
  let(:other_account) { create(:account) }

  before { sign_in user }

  it "refuses to favorite resources outside the current account or hidden by teams, and allows visible ones" do
    own_cluster = create(:cluster, account: account)
    own_project = create(:project, cluster: own_cluster, account: account)
    other_cluster = create(:cluster, account: other_account)
    other_project = create(:project, cluster: other_cluster, account: other_account)
    other_add_on = create(:add_on, cluster: other_cluster)

    expect {
      post toggle_favorites_path, params: { favoriteable_type: "Project", favoriteable_id: other_project.id }, as: :json
      post toggle_favorites_path, params: { favoriteable_type: "Cluster", favoriteable_id: other_cluster.id }, as: :json
      post toggle_favorites_path, params: { favoriteable_type: "AddOn", favoriteable_id: other_add_on.id }, as: :json
    }.not_to change(Favorite, :count)

    expect {
      post toggle_favorites_path, params: { favoriteable_type: "Project", favoriteable_id: own_project.id }, as: :json
    }.to change(Favorite, :count).by(1)
    expect(response).to have_http_status(:ok)
  end

  it "refuses to add users outside the current account to a team, and allows current account members" do
    team = create(:team, account: account)
    outsider = create(:user)
    member = create(:user)
    create(:account_user, account: account, user: member, role: :member)

    expect {
      post team_team_memberships_path(team), params: { user_id: outsider.id }
    }.not_to change(TeamMembership, :count)

    expect {
      post team_team_memberships_path(team), params: { user_id: member.id }
    }.to change(TeamMembership, :count).by(1)
  end

  it "refuses to transfer a cluster to an account the user does not belong to, and allows transfer to own accounts" do
    cluster = create(:cluster, account: account)
    second_account = create(:account, owner: user)

    post transfer_ownership_cluster_path(cluster), params: { cluster: { account_id: other_account.id } }
    expect(cluster.reload.account).to eq(account)

    post transfer_ownership_cluster_path(cluster), params: { cluster: { account_id: second_account.id } }
    expect(cluster.reload.account).to eq(second_account)
  end
end
