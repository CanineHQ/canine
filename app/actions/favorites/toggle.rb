# frozen_string_literal: true

module Favorites
  class Toggle
    extend LightService::Action

    expects :user, :account, :favoriteable
    promises :favorite, :action_taken

    executed do |context|
      existing = context.user.favorites.find_by(
        account: context.account,
        favoriteable: context.favoriteable
      )

      if existing
        existing.destroy
        context.favorite = nil
        context.action_taken = :removed
      else
        context.favorite = context.user.favorites.create!(
          account: context.account,
          favoriteable: context.favoriteable
        )
        context.action_taken = :added
      end
    end
  end
end
