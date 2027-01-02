class AgentComputersController < ApplicationController
  include AgentComputers::FeatureGate
  before_action :set_agent_computer, only: %i[show edit update destroy connect stats stop start]
  before_action :require_running, only: %i[connect]

  def index
    @pagy, @agent_computers = pagy(current_account.agent_computers.includes(:cluster, account_user: :user).order(created_at: :desc))
  end

  # A computer opens on its tasks; its machine (status, resources, access commands) is on edit
  def show
    redirect_to agent_computer_agent_posts_path(@agent_computer)
  end

  def edit
  end

  def update
    previous_disk_size = @agent_computer.disk_size
    if @agent_computer.update(model_params)
      if @agent_computer.saved_change_to_disk_size? && @agent_computer.running?
        @agent_computer.update_column(:failure, nil) if @agent_computer.failure.present?
        AgentComputers::ResizeDiskJob.perform_later(@agent_computer, previous_disk_size)
      end
      redirect_to edit_agent_computer_path(@agent_computer), notice: update_notice
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def new
    @agent_computer = AgentComputer.new
    @clusters = available_clusters
  end

  # The cluster comes from the ones this person can use, never straight from the request: any id would otherwise
  # put a VM on another account's cluster, with that account's kubeconfig
  def create
    @agent_computer = current_account_user.agent_computers.new(model_params.merge(name: params.dig(:agent_computer, :name)))
    @agent_computer.cluster = available_clusters.find_by(id: params.dig(:agent_computer, :cluster_id))

    if @agent_computer.save
      AgentComputers::ProvisionJob.perform_later(@agent_computer)
      redirect_to edit_agent_computer_path(@agent_computer), notice: "Computer is being provisioned."
    else
      @clusters = available_clusters
      render :new, status: :unprocessable_entity
    end
  end

  def destroy
    AgentComputers::DestroyJob.perform_later(@agent_computer)
    redirect_to agent_computers_path, status: :see_other, notice: "Computer is being destroyed."
  end

  def stop
    return redirect_to(edit_agent_computer_path(@agent_computer), alert: "Computer must be running to stop it.") unless @agent_computer.running?

    @agent_computer.stopping!
    AgentComputers::StopJob.perform_later(@agent_computer)
    redirect_to edit_agent_computer_path(@agent_computer), notice: "Computer is shutting down. Its files are kept."
  end

  def start
    return redirect_to(edit_agent_computer_path(@agent_computer), alert: "Computer must be stopped to start it.") unless @agent_computer.stopped?

    @agent_computer.starting!
    AgentComputers::StartJob.perform_later(@agent_computer)
    redirect_to edit_agent_computer_path(@agent_computer), notice: "Computer is starting."
  end

  def connect
    render layout: "fullscreen"
  end

  # Loaded lazily into a turbo frame on the overview, since it shells out to the cluster several times
  def stats
    @stats = AgentComputers::Stats.new(@agent_computer, current_user).fetch if @agent_computer.running?
    render layout: false
  rescue StandardError => e
    Rails.logger.error("Failed to fetch stats for computer #{@agent_computer.id}: #{e.message}")
    @error = e.message
    render layout: false
  end

  private

  def require_running
    redirect_to edit_agent_computer_path(@agent_computer), alert: "Computer must be running." unless @agent_computer.running?
  end

  def set_agent_computer
    @agent_computer = current_account.agent_computers.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    return if prompt_switch_for_agent_computer(params[:id])

    raise
  end

  # Clusters this person can see (teams can restrict them) that can run agent computers
  def available_clusters
    Clusters::VisibleToUser.execute(account_user: current_account_user).clusters.running.with_agent_computer.order(:name)
  end

  # What can change after create: a computer's name and cluster are fixed (its namespace and VM live there)
  def model_params
    params.require(:agent_computer).permit(:planning_model, :browse_model, :coding_model, :coding_agent, :memory, :disk_size)
  end

  # A booted VM keeps the memory it started with (StartJob applies it); disk_size grows live when running or on next start
  def update_notice
    if @agent_computer.saved_change_to_disk_size?
      return "Disk size set to #{@agent_computer.disk_size}. Resizing live in the background." if @agent_computer.running?

      return "Disk size set to #{@agent_computer.disk_size}. It will be resized on the next start."
    end
    return "Settings saved." unless @agent_computer.saved_change_to_memory?
    return "Memory set to #{@agent_computer.memory}." if @agent_computer.stopped?

    "Memory set to #{@agent_computer.memory}. Stop and start the computer to apply it."
  end
end
