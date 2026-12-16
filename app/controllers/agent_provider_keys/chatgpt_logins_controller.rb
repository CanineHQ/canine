# "Sign in with ChatGPT" (Llm::ChatgptLogin): create asks OpenAI for a code and shows it; the page polls show until the
# person has entered it at OpenAI, then saves the login as the account's ChatGPT key. The pending login lives in the
# (encrypted) session cookie, so nothing is stored until it's done.
class AgentProviderKeys::ChatgptLoginsController < AgentComputers::BaseController
  skip_before_action :set_agent_computer # the account's keys, not one computer's

  def create
    session[:chatgpt_login] = Llm::ChatgptLogin.start.merge(started_at: Time.current.to_i)
    redirect_to agent_provider_keys_chatgpt_login_path
  rescue Llm::Error => e
    redirect_to agent_provider_keys_path, alert: e.message
  end

  # HTML: the code and where to enter it. JSON (the page's poller): whether it's done yet.
  def show
    @login = session[:chatgpt_login]&.symbolize_keys
    return redirect_to(agent_provider_keys_path) unless @login

    respond_to do |format|
      format.html
      format.json { render json: poll }
    end
  end

  private

  def poll
    if Time.zone.at(@login[:started_at]) < Llm::ChatgptLogin::EXPIRES_IN.ago
      session.delete(:chatgpt_login)
      flash[:alert] = "The code expired. Sign in again."
      return { done: true, redirect: agent_provider_keys_path }
    end

    tokens = Llm::ChatgptLogin.poll(@login)
    return { done: false } unless tokens

    key = current_account.agent_provider_keys.find_or_initialize_by(provider: "chatgpt")
    key.assign_chatgpt_tokens(tokens)
    key.save!
    session.delete(:chatgpt_login)
    flash[:notice] = "Signed in with ChatGPT#{" as #{tokens.email}" if tokens.email}."
    { done: true, redirect: agent_provider_keys_path }
  rescue Llm::Error => e
    session.delete(:chatgpt_login)
    flash[:alert] = e.message
    { done: true, redirect: agent_provider_keys_path }
  end
end
