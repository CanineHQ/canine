class AccountsController < ApplicationController
  before_action :authorize_account, only: %i[update]

  def switch
    @account = current_user.accounts.friendly.find(params[:id])
    session[:account_id] = @account.id
    redirect_to safe_return_to(params[:return_to]) || root_path
  end

  def set_default
    @account = current_user.accounts.friendly.find(params[:id])
    current_user.update!(default_account: @account)
    redirect_back fallback_location: root_path, notice: "#{@account.name} set as your default organization."
  end

  def edit
    @account = current_account
  end

  def create
    account = Account.create!(
      name: account_params[:name],
      owner: current_user
    )
    AccountUser.create!(account: account, user: current_user, role: :owner)
    session[:account_id] = account.id
    redirect_to root_path
  end

  def update
    if current_account.update(account_params)
      redirect_to edit_account_path(current_account), notice: "Account settings updated."
    else
      redirect_to edit_account_path(current_account), alert: current_account.errors.full_messages.to_sentence
    end
  end

  private

  def account_params
    params.require(:account).permit(:name, :allow_mcp)
  end

  def authorize_account
    authorize current_account, :update?
  end

  def safe_return_to(path)
    return nil unless path.is_a?(String) && path.start_with?("/")
    return nil if path.start_with?("//", "/\\")

    uri = URI.parse(path)
    return nil unless uri.scheme.nil? && uri.host.nil? && uri.path.start_with?("/")
    return nil if uri.path.start_with?("//")

    path
  rescue URI::InvalidURIError
    nil
  end
end
