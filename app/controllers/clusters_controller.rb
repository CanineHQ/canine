class ClustersController < ApplicationController
  include BillableEnforcement

  before_action :set_cluster, only: [
    :show, :edit, :update, :destroy,
    :test_connection, :download_kubeconfig, :logs, :download_yaml,
    :retry_install, :transfer_ownership
  ]

  def index
    sortable_column = params[:sort] || "created_at"
    clusters = Clusters::List.call(account_user: current_account_user, params: params).clusters
    @pagy, @clusters = pagy(clusters.order(sortable_column => "asc"))
    @plan_usage = current_account.plan_usage(:clusters) if Rails.configuration.cloud_mode

    respond_to do |format|
      format.html
      format.json { render json: @clusters.map { |c| { id: c.id, name: c.name } } }
    end
  end

  def show
  end

  def new
    @cluster = Cluster.new
    if Rails.configuration.cloud_mode
      @plan_usage = current_account.plan_usage(:clusters)
    end
  end

  def edit
  end

  def logs
  end

  def check_k3s_ip_address
    ip_address = params[:ip_address]
    port = 6443
    timeout = 5

    begin
      Timeout.timeout(timeout) do
        TCPSocket.new(ip_address, port).close
      end
      render json: { success: true }
    rescue Errno::ECONNREFUSED
      render json: { success: false, error: "Connection refused" }, status: :unprocessable_entity
    rescue Errno::EHOSTUNREACH
      render json: { success: false, error: "Host unreachable" }, status: :unprocessable_entity
    rescue Timeout::Error
      render json: { success: false, error: "Connection timed out" }, status: :unprocessable_entity
    rescue StandardError => e
      render json: { success: false, error: e.message }, status: :unprocessable_entity
    end
  end

  def retry_install
    Clusters::InstallJob.perform_later(@cluster, current_user)
    redirect_to @cluster, notice: "Retrying installation for cluster..."
  end

  def test_connection
    client = K8::Client.new(K8::Connection.new(@cluster, current_user))
    if client.can_connect?
      render turbo_stream: turbo_stream.replace("test_connection_frame", partial: "clusters/connection_success")
    else
      render turbo_stream: turbo_stream.replace("test_connection_frame", partial: "clusters/connection_failed")
    end
  end

  def download_yaml
    result = Clusters::ExportYaml.execute(
      cluster: @cluster,
      include_configmaps: params[:include_configmaps] == "1",
      include_secrets: params[:include_secrets] == "1"
    )

    send_data(result.zip_data,
      filename: result.filename,
      type: "application/zip"
    )
  end

  def download_kubeconfig
    connection = K8::Connection.new(@cluster, current_user)
    send_data connection.kubeconfig.to_yaml, filename: "#{@cluster.name}-kubeconfig.yml", type: "application/yaml"
  end

  def create
    enforce_plan_limit!(:clusters)
    return if performed?

    result = Clusters::Create.call(params, current_account_user)
    @cluster = result.cluster

    respond_to do |format|
      if result.success?
        # Kick off cluster job
        Clusters::InstallJob.perform_later(@cluster, current_user)
        format.html { redirect_to @cluster, notice: "Cluster was successfully created." }
        format.json { render :show, status: :created, location: @cluster }
      else
        format.html { render :new, status: :unprocessable_entity }
        format.json { render json: @cluster.errors, status: :unprocessable_entity }
      end
    end
  end

  def update
    respond_to do |format|
      cluster_params = Clusters::ParseParams.parse_params(params)
      if @cluster.update(cluster_params)
        format.html { redirect_to @cluster, notice: "Cluster was successfully updated." }
        format.json { render :show, status: :ok, location: @cluster }
      else
        format.html { render :edit, status: :unprocessable_entity }
        format.json { render json: @cluster.errors, status: :unprocessable_entity }
      end
    end
  end

  def destroy
    @cluster.destroy!
    respond_to do |format|
      format.html { redirect_to clusters_url, status: :see_other, notice: "Cluster was successfully destroyed." }
      format.json { head :no_content }
    end
  end

  def edit
  end

  def destroy
    Clusters::DestroyJob.perform_later(@cluster, current_user)
    respond_to do |format|
      format.html { redirect_to clusters_url, status: :see_other, notice: "Cluster is being deleted... It may take a few minutes to complete." }
      format.json { head :no_content }
    end
  end

  def transfer_ownership
    target_account = current_user.accounts.find(params[:cluster][:account_id])
    @cluster.update(account: target_account)
    redirect_to cluster_url(@cluster), notice: "Cluster ownership transferred successfully"
  end

  private

  def set_cluster
    clusters = Clusters::VisibleToUser.execute(account_user: current_account_user).clusters
    @cluster = clusters.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    return if prompt_switch_for_cluster(params[:id])

    redirect_to clusters_path
  end
end
