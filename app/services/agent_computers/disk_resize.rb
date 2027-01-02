module AgentComputers
  # Grows an agent computer's root disk while the VM is running (no reboot needed):
  #   1. If the root PVC's StorageClass has allowVolumeExpansion=true, patches the PVC request (including CDI's
  #      filesystem overhead) and waits for Kubernetes to report the expanded capacity. On local-path (k3s default),
  #      PVC size isn't enforced by the host directory so this step is skipped.
  #   2. Verifies the backing filesystem has enough total space, then grows disk.img live via `virsh blockresize`
  #      inside the virt-launcher compute container so QEMU immediately exposes the larger /dev/vda to the guest.
  #   3. Inside the guest (over GuestShell), waits for /dev/vda to report the new size, relocates the GPT backup
  #      header and extends partition 2 with sfdisk, informs the kernel with partx, and grows btrfs online.
  #
  # Idempotent: when disk.img is already at least the target size and `force_guest` is false (the StartJob path),
  # returns false after a single qemu-img check without opening an SSH session.
  class DiskResize
    class Error < StandardError
      attr_reader :current_disk_size

      def initialize(message = nil, current_disk_size: nil)
        @current_disk_size = current_disk_size
        super(message)
      end
    end
    # Raised if disk.img was already resized on the host and only the in-guest partition/filesystem step failed
    class GuestResizeError < Error; end

    DISK_DIR = "/var/run/kubevirt-private/vmi-disks/root"
    DISK_PATH = "#{DISK_DIR}/disk.img"
    DEFAULT_CDI_OVERHEAD = 0.06
    GIB = 1024**3
    PVC_RESIZE_TIMEOUT = 2.minutes
    PVC_POLL_INTERVAL = 3.seconds
    GUEST_BLOCKDEV_TIMEOUT = 15.seconds
    GUEST_POLL_INTERVAL = 1.second

    QUANTITY_MULTIPLIERS = {
      "" => 1,
      "Ki" => 1024, "Mi" => 1024**2, "Gi" => 1024**3, "Ti" => 1024**4,
      "K" => 1000, "M" => 1000**2, "G" => 1000**3, "T" => 1000**4
    }.freeze

    def initialize(agent_computer, connection: nil, kubectl: nil)
      @computer = agent_computer
      @connection = connection || K8::Connection.new(agent_computer.cluster, agent_computer.user)
      @kubectl = kubectl || K8::Kubectl.new(@connection)
    end

    def call(force_guest: false)
      target_bytes = @computer.disk_size_gib * GIB
      raise Error, "Invalid target disk size: #{@computer.disk_size}" unless target_bytes.positive?

      pod = running_launcher_pod
      raise Error, "Computer VM isn't running" unless pod

      current_bytes = disk_image_virtual_bytes(pod)
      @current_disk_size = "#{current_bytes / GIB}Gi"
      return false if current_bytes >= target_bytes && !force_guest

      if current_bytes < target_bytes
        expand_pvc_if_supported!(target_bytes)
        verify_host_space!(pod, target_bytes)
        resize_block_device!(pod, target_bytes)
      end

      expand_guest_filesystem!(target_bytes)
      true
    rescue Error
      raise
    rescue Cli::CommandFailedError, JSON::ParserError => e
      raise Error.new(e.message, current_disk_size: @current_disk_size)
    end

    private

    def pvc_name = "#{@computer.name}-root"

    def running_launcher_pod
      pod = @kubectl.(%W[get pods -n #{@computer.namespace} -l vm.kubevirt.io/name=#{@computer.name}
                         --field-selector=status.phase=Running -o jsonpath={.items[0].metadata.name}]).strip
      pod.presence
    end

    def exec_compute(pod, command)
      @kubectl.([ "exec", "-n", @computer.namespace, pod, "-c", "compute", "--", "sh", "-c", command ])
    end

    def disk_image_virtual_bytes(pod)
      raw = exec_compute(pod, "qemu-img info --output=json #{DISK_PATH}")
      JSON.parse(raw).fetch("virtual-size").to_i
    end

    def expand_pvc_if_supported!(target_bytes)
      pvc = JSON.parse(@kubectl.(%W[get pvc #{pvc_name} -n #{@computer.namespace} -o json]))
      sc_name = pvc.dig("spec", "storageClassName")
      return if sc_name.blank?

      expandable = @kubectl.(%W[get sc #{sc_name} -o jsonpath={.allowVolumeExpansion}]).strip == "true"
      return unless expandable

      overhead = cdi_filesystem_overhead(sc_name)
      desired_pvc_bytes = (target_bytes * (1 + overhead)).ceil
      current_pvc_bytes = parse_quantity(pvc.dig("status", "capacity", "storage"))
      return if current_pvc_bytes >= desired_pvc_bytes

      patch = { spec: { resources: { requests: { storage: desired_pvc_bytes.to_s } } } }
      @kubectl.(%W[patch pvc #{pvc_name} -n #{@computer.namespace} --type merge -p #{patch.to_json}])

      deadline = PVC_RESIZE_TIMEOUT.from_now
      until Time.current > deadline
        cap = parse_quantity(@kubectl.(%W[get pvc #{pvc_name} -n #{@computer.namespace} -o jsonpath={.status.capacity.storage}]).strip)
        return if cap >= desired_pvc_bytes

        sleep PVC_POLL_INTERVAL
      end
      raise Error.new("PVC #{pvc_name} didn't expand to #{@computer.disk_size} within #{PVC_RESIZE_TIMEOUT.inspect}", current_disk_size: @current_disk_size)
    end

    def cdi_filesystem_overhead(sc_name)
      raw = @kubectl.(%w[get cdiconfig config -o jsonpath={.status.filesystemOverhead}])
      overhead = JSON.parse(raw)
      (overhead.dig("storageClass", sc_name) || overhead["global"] || DEFAULT_CDI_OVERHEAD).to_f
    rescue Cli::CommandFailedError, JSON::ParserError
      DEFAULT_CDI_OVERHEAD
    end

    def verify_host_space!(pod, target_bytes)
      output = exec_compute(pod, "df -B1 --output=size,avail #{DISK_DIR} | tail -n1")
      fs_total_bytes, _fs_avail_bytes = output.strip.split.map(&:to_i)
      return unless fs_total_bytes.positive? && target_bytes > fs_total_bytes

      raise Error.new("Cannot resize disk to #{@computer.disk_size}: node filesystem is only #{fs_total_bytes / GIB}Gi total.", current_disk_size: @current_disk_size)
    end

    def resize_block_device!(pod, target_bytes)
      cmd = <<~SH.squish
        dom=$(virsh list --name | head -n1);
        [ -n "$dom" ] || { echo "No running libvirt domain found" >&2; exit 1; };
        virsh blockresize "$dom" #{DISK_PATH} #{target_bytes}B
      SH
      exec_compute(pod, cmd)
    end

    def expand_guest_filesystem!(target_bytes)
      GuestShell.open(@computer, @connection) do |shell|
        wait_for_guest_blockdev!(shell, target_bytes)
        shell.run('echo ", +" | sudo sfdisk --no-reread -N 2 --force /dev/vda && sudo partx -u /dev/vda && sudo btrfs filesystem resize max /')
      end
    rescue GuestShell::Error => e
      raise GuestResizeError, e.message
    end

    def wait_for_guest_blockdev!(shell, target_bytes)
      deadline = GUEST_BLOCKDEV_TIMEOUT.from_now
      size = 0
      until Time.current > deadline
        size = shell.run("sudo blockdev --getsize64 /dev/vda").strip.to_i
        return if size >= target_bytes

        sleep GUEST_POLL_INTERVAL
      end
      raise GuestResizeError, "Guest /dev/vda stayed at #{size / GIB}Gi instead of #{@computer.disk_size}"
    end

    def parse_quantity(str)
      match = str.to_s.strip.match(/\A(\d+(?:\.\d+)?)\s*(Ki|Mi|Gi|Ti|K|M|G|T)?\z/)
      return 0 unless match

      (match[1].to_f * QUANTITY_MULTIPLIERS.fetch(match[2].to_s, 1)).to_i
    end
  end
end
