# Installs KubeVirt (VMs on Kubernetes) and CDI (disk importer), which agent computers run on. Reuses an existing
# KubeVirt install and never removes one Canine didn't install.
class ClusterPackage::Installer::KubeVirt < ClusterPackage::Installer::Base
  KUBEVIRT_VERSION = "v1.9.0"
  CDI_VERSION = "v1.66.1"
  KUBEVIRT_URL = "https://github.com/kubevirt/kubevirt/releases/download/#{KUBEVIRT_VERSION}"
  CDI_URL = "https://github.com/kubevirt/containerized-data-importer/releases/download/#{CDI_VERSION}"
  MANIFESTS = [
    "#{KUBEVIRT_URL}/kubevirt-operator.yaml", "#{KUBEVIRT_URL}/kubevirt-cr.yaml",
    "#{CDI_URL}/cdi-operator.yaml", "#{CDI_URL}/cdi-cr.yaml"
  ].freeze
  KVM_CHECKS = 12
  KVM_CHECK_INTERVAL = 10 # seconds: two minutes in all

  class NoKvmError < StandardError; end

  def install!(kubectl)
    cluster = package.cluster

    if deployed?(kubectl)
      cluster.info("KubeVirt and CDI already installed, reusing them", color: :yellow)
    else
      MANIFESTS.each { |url| kubectl.(%W[apply -f #{url}]) }
      package.update!(config: package.config.merge("installed_by_canine" => true))
      cluster.info("Waiting for KubeVirt and CDI to become available...", color: :yellow)
      kubectl.(%w[wait kubevirt/kubevirt -n kubevirt --for=condition=Available --timeout=10m])
      kubectl.(%w[wait cdi/cdi --for=condition=Available --timeout=10m])
    end

    ensure_kvm!(kubectl)
  end

  def uninstall!(kubectl)
    cluster = package.cluster
    raise "Delete this cluster's agent computers before uninstalling KubeVirt" if cluster.agent_computers.exists?
    return cluster.info("KubeVirt was installed outside Canine; leaving it in place", color: :yellow) unless package.config["installed_by_canine"]

    kubectl.(%w[delete kubevirt/kubevirt -n kubevirt --ignore-not-found --wait=true])
    kubectl.(%w[delete cdi/cdi --ignore-not-found --wait=true])
    MANIFESTS.reverse.each { |url| kubectl.(%W[delete -f #{url} --ignore-not-found]) }
  end

  private

  def deployed?(kubectl)
    reader = output_reader(kubectl)
    reader.(%w[get kubevirt -A -o jsonpath={.items[*].status.phase}]).include?("Deployed") &&
      reader.(%w[get cdi -A -o jsonpath={.items[*].status.phase}]).include?("Deployed")
  rescue Cli::CommandFailedError
    false
  end

  # KubeVirt's node agent (virt-handler) advertises KVM as a node resource once it finds /dev/kvm; without it VMs
  # would fall back to (very slow) emulation or not start. Right after an install the agent can take a minute to
  # report, so it's checked a few times before failing, and the failure says what's wrong and what to do.
  def ensure_kvm!(kubectl)
    reader = output_reader(kubectl)
    nodes = []
    KVM_CHECKS.times do |i|
      nodes = JSON.parse(reader.(%w[get nodes -o json]))["items"]
      return if nodes.any? { |node| kvm?(node) }

      sleep(KVM_CHECK_INTERVAL) if i < KVM_CHECKS - 1
    end
    raise NoKvmError, no_kvm_message(nodes, virt_handlers_ready?(reader))
  end

  def kvm?(node)
    count = node.dig("status", "allocatable", "devices.kubevirt.io/kvm").to_s
    count.to_i.positive? || count.end_with?("k")
  end

  def virt_handlers_ready?(reader)
    ready = reader.(%w[get daemonset virt-handler -n kubevirt -o jsonpath={.status.numberReady}]).to_i
    ready.positive?
  rescue Cli::CommandFailedError
    false
  end

  def no_kvm_message(nodes, handlers_ready)
    names = nodes.map { |n| n.dig("metadata", "name") }
    unless handlers_ready
      return "KubeVirt's node agent (virt-handler) isn't running on any node yet, so it couldn't check for KVM. " \
             "Check the pods in the kubevirt namespace (kubectl get pods -n kubevirt), then press Retry."
    end

    listed = "#{names.first(5).join(", ")}#{", …" if names.size > 5}"
    which = names.size == 1 ? "this cluster's only node (#{listed}) doesn't" : "none of this cluster's #{names.size} nodes (#{listed})"
    <<~MESSAGE.squish
      Agent computers need hardware virtualization (/dev/kvm), and #{which} have it. #{kvm_hint(nodes)}
      Once a node has /dev/kvm, press Retry.
    MESSAGE
  end

  # What to change, for where the nodes run (from their provider IDs and OS)
  def kvm_hint(nodes)
    provider = nodes.map { |n| n.dig("spec", "providerID").to_s.split("://").first }.compact_blank.first
    os = nodes.map { |n| n.dig("status", "nodeInfo", "osImage").to_s }.first.to_s
    case provider
    when "aws" then "On AWS, use a bare-metal instance type (such as m5.metal or c5.metal) for the node group."
    when "gce" then "On Google Cloud, create a GKE Standard node pool with nested virtualization enabled (--enable-nested-virtualization); Autopilot and E2 machines can't run it."
    when "azure" then "On Azure, use a VM size that supports nested virtualization (Dv3/Ev3 or newer) for the node pool."
    when "kind", "k3d" then "Local clusters in Docker don't get /dev/kvm on macOS or Windows; run the cluster on a Linux machine with KVM, or on cloud nodes that have it."
    else
      local = os.match?(/Docker Desktop|minikube|OrbStack/i) || nodes.any? { |n| n.dig("metadata", "name").to_s.match?(/docker-desktop|minikube|orbstack|colima|kind-|k3d-/) }
      if local
        "Local clusters on a Mac or Windows machine (Docker Desktop, OrbStack, minikube, kind, k3d) can't use KVM; run the cluster on a Linux machine with KVM, or on cloud nodes that have it."
      else
        "Use bare-metal nodes, or VMs with nested virtualization turned on. You can check a node with: ls -l /dev/kvm."
      end
    end
  end

  # The install job's kubectl logs output to the cluster and returns the exit status, so reads need their own
  def output_reader(kubectl)
    K8::Kubectl.new(kubectl.connection)
  end
end
