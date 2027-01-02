require "rails_helper"

RSpec.describe AgentComputers::DiskResize do
  let(:account_user) { create(:account_user) }
  let(:cluster) { create(:cluster, account: account_user.account) }
  let(:computer) { AgentComputer.create!(name: "desk", cluster:, account_user:, disk_size: "100Gi") }
  let(:connection) { instance_double(K8::Connection) }
  let(:kubectl) { instance_double(K8::Kubectl) }
  let(:shell) { instance_double(AgentComputers::GuestShell) }
  let(:service) { described_class.new(computer, connection:, kubectl:) }

  let(:gib) { 1024**3 }
  let(:pod_name) { "virt-launcher-desk-abc12" }

  def stub_pod_lookup
    allow(kubectl).to receive(:call).with(
      %W[get pods -n #{computer.namespace} -l vm.kubevirt.io/name=desk --field-selector=status.phase=Running -o jsonpath={.items[0].metadata.name}]
    ).and_return(pod_name)
  end

  def stub_compute_exec(command_pattern, output)
    allow(kubectl).to receive(:call).with(
      array_including("exec", "-n", computer.namespace, pod_name, "-c", "compute", "--", "sh", "-c", a_string_matching(command_pattern))
    ).and_return(output)
  end

  before do
    stub_pod_lookup
    allow(AgentComputers::GuestShell).to receive(:open).with(computer, connection).and_yield(shell)
  end

  it "grows disk.img live via virsh and expands partition + btrfs on local-path (non-expandable StorageClass)" do
    stub_compute_exec(/qemu-img info/, { "virtual-size" => 60 * gib }.to_json)
    allow(kubectl).to receive(:call).with(%W[get pvc desk-root -n #{computer.namespace} -o json]).and_return(
      { "spec" => { "storageClassName" => "local-path" }, "status" => { "capacity" => { "storage" => "68289980007" } } }.to_json
    )
    allow(kubectl).to receive(:call).with(%w[get sc local-path -o jsonpath={.allowVolumeExpansion}]).and_return("")
    stub_compute_exec(/df -B1/, "#{200 * gib} #{140 * gib}\n")

    expect(kubectl).to receive(:call).with(
      [ "exec", "-n", computer.namespace, pod_name, "-c", "compute", "--", "sh", "-c",
        a_string_including("virsh blockresize \"$dom\" /var/run/kubevirt-private/vmi-disks/root/disk.img #{100 * gib}B") ]
    ).and_return("")

    expect(shell).to receive(:run).with("sudo blockdev --getsize64 /dev/vda").and_return("#{100 * gib}\n")
    expect(shell).to receive(:run).with(a_string_including("sfdisk --no-reread -N 2", "partx -u /dev/vda", "btrfs filesystem resize max /")).and_return("")

    expect(service.call).to eq(true)
  end

  it "patches the PVC first when its StorageClass supports allowVolumeExpansion" do
    stub_compute_exec(/qemu-img info/, { "virtual-size" => 60 * gib }.to_json)
    allow(kubectl).to receive(:call).with(%W[get pvc desk-root -n #{computer.namespace} -o json]).and_return(
      { "spec" => { "storageClassName" => "hcloud-volumes" }, "status" => { "capacity" => { "storage" => "64Gi" } } }.to_json
    )
    allow(kubectl).to receive(:call).with(%w[get sc hcloud-volumes -o jsonpath={.allowVolumeExpansion}]).and_return("true")
    allow(kubectl).to receive(:call).with(%w[get cdiconfig config -o jsonpath={.status.filesystemOverhead}]).and_return(
      { "global" => "0.06" }.to_json
    )

    desired_pvc_bytes = (100 * gib * 1.06).ceil
    expect(kubectl).to receive(:call).with(
      %W[patch pvc desk-root -n #{computer.namespace} --type merge -p #{{ spec: { resources: { requests: { storage: desired_pvc_bytes.to_s } } } }.to_json}]
    ).and_return("")
    allow(kubectl).to receive(:call).with(
      %W[get pvc desk-root -n #{computer.namespace} -o jsonpath={.status.capacity.storage}]
    ).and_return(desired_pvc_bytes.to_s)

    stub_compute_exec(/df -B1/, "#{106 * gib} #{80 * gib}\n")
    stub_compute_exec(/virsh blockresize/, "")
    allow(shell).to receive(:run).with("sudo blockdev --getsize64 /dev/vda").and_return("#{100 * gib}\n")
    allow(shell).to receive(:run).with(a_string_including("btrfs filesystem resize max /")).and_return("")

    expect(service.call).to eq(true)
  end

  it "raises Error with current_disk_size when target exceeds node filesystem size" do
    stub_compute_exec(/qemu-img info/, { "virtual-size" => 60 * gib }.to_json)
    allow(kubectl).to receive(:call).with(%W[get pvc desk-root -n #{computer.namespace} -o json]).and_return(
      { "spec" => { "storageClassName" => "local-path" } }.to_json
    )
    allow(kubectl).to receive(:call).with(%w[get sc local-path -o jsonpath={.allowVolumeExpansion}]).and_return("")
    stub_compute_exec(/df -B1/, "#{80 * gib} #{50 * gib}\n")

    expect { service.call }.to raise_error(described_class::Error, /node filesystem is only 80Gi total/) do |err|
      expect(err.current_disk_size).to eq("60Gi")
    end
  end

  it "is a fast no-op when disk.img is already at target size and force_guest is false" do
    stub_compute_exec(/qemu-img info/, { "virtual-size" => 100 * gib }.to_json)
    expect(AgentComputers::GuestShell).not_to receive(:open)

    expect(service.call).to eq(false)
  end

  it "raises GuestResizeError if guest expansion fails after virsh blockresize" do
    stub_compute_exec(/qemu-img info/, { "virtual-size" => 60 * gib }.to_json)
    allow(kubectl).to receive(:call).with(%W[get pvc desk-root -n #{computer.namespace} -o json]).and_return(
      { "spec" => { "storageClassName" => "local-path" } }.to_json
    )
    allow(kubectl).to receive(:call).with(%w[get sc local-path -o jsonpath={.allowVolumeExpansion}]).and_return("")
    stub_compute_exec(/df -B1/, "#{200 * gib} #{140 * gib}\n")
    stub_compute_exec(/virsh blockresize/, "")
    allow(AgentComputers::GuestShell).to receive(:open).and_raise(AgentComputers::GuestShell::Error, "ssh timeout")

    expect { service.call }.to raise_error(described_class::GuestResizeError, /ssh timeout/)
  end
end
