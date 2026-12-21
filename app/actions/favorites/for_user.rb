# frozen_string_literal: true

module Favorites
  class ForUser
    extend LightService::Action

    expects :user, :account
    promises :favorited_projects, :favorited_clusters, :favorited_add_ons

    executed do |context|
      favorites = context.user.favorites.where(account: context.account)

      context.favorited_projects = context.account.projects
        .where(id: favorites.where(favoriteable_type: "Project").select(:favoriteable_id))
        .order(name: :asc)

      context.favorited_clusters = context.account.clusters
        .where(id: favorites.where(favoriteable_type: "Cluster").select(:favoriteable_id))
        .order(name: :asc)

      context.favorited_add_ons = context.account.add_ons
        .where(id: favorites.where(favoriteable_type: "AddOn").select(:favoriteable_id))
        .order(name: :asc)
    end
  end
end
