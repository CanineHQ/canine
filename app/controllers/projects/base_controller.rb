class Projects::BaseController < ApplicationController
  include ProjectsHelper
  before_action :set_project

  def active_connection
    @_active_connection ||= K8::Connection.new(@project, current_user)
  end
  helper_method :active_connection

  private
  def set_project
    @project = current_account.projects.find(params[:project_id])
  rescue ActiveRecord::RecordNotFound
    return if prompt_switch_for_project(params[:project_id])

    raise
  end
end
