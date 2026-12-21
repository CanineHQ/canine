# frozen_string_literal: true

class FavoritesController < ApplicationController
  include ActionView::RecordIdentifier
  def toggle
    @favoriteable = find_favoriteable

    result = Favorites::Toggle.execute(
      user: current_user,
      account: current_account,
      favoriteable: @favoriteable
    )

    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [
          turbo_stream.replace(
            dom_id(@favoriteable, :favorite),
            partial: "favorites/button",
            locals: { favoriteable: @favoriteable }
          ),
          turbo_stream.replace(
            dom_id(current_user, "sidebar"),
            partial: "layouts/sidebars/dynamic",
            locals: { open_section: @favoriteable.class.name.pluralize.underscore },
          )
        ]
      end
      format.json do
        render json: {
          action: result.action_taken,
          favorited: result.action_taken == :added
        }
      end
    end
  end

  private

  def find_favoriteable
    case params[:favoriteable_type]
    when "Project"
      Projects::VisibleToUser.execute(account_user: current_account_user).projects.find(params[:favoriteable_id])
    when "Cluster"
      Clusters::VisibleToUser.execute(account_user: current_account_user).clusters.find(params[:favoriteable_id])
    when "AddOn"
      AddOns::VisibleToUser.execute(account_user: current_account_user).add_ons.find(params[:favoriteable_id])
    else
      raise ActionController::BadRequest, "Invalid favoriteable type"
    end
  end
end
