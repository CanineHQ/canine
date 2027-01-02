require "rails_helper"

RSpec.describe AgentComputers::ResizeDiskJob do
  let(:account_user) { create(:account_user) }
  let(:cluster) { create(:cluster, account: account_user.account) }
  let(:computer) { AgentComputer.create!(name: "desk", cluster:, account_user:, status: :running, disk_size: "100Gi") }
  let(:resizer) { instance_double(AgentComputers::DiskResize) }

  before do
    allow(AgentComputers::DiskResize).to receive(:new).with(computer).and_return(resizer)
  end

  it "resizes the disk and clears any previous failure" do
    computer.update!(failure: "old error")
    expect(resizer).to receive(:call).with(force_guest: true).and_return(true)

    described_class.perform_now(computer, "60Gi")
    expect(computer.reload).to have_attributes(status: "running", disk_size: "100Gi", failure: nil)
  end

  it "reverts disk_size and records failure without stopping the VM on pre-resize errors" do
    allow(resizer).to receive(:call).with(force_guest: true).and_raise(AgentComputers::DiskResize::Error, "node filesystem is only 80Gi total")

    expect { described_class.perform_now(computer, "60Gi") }.to raise_error(AgentComputers::DiskResize::Error)
    expect(computer.reload).to have_attributes(
      status: "running",
      disk_size: "60Gi",
      failure: "Disk resize to 100Gi failed: node filesystem is only 80Gi total"
    )
  end

  it "keeps the new disk_size if only the guest expansion step failed" do
    allow(resizer).to receive(:call).with(force_guest: true).and_raise(AgentComputers::DiskResize::GuestResizeError, "ssh timeout")

    expect { described_class.perform_now(computer, "60Gi") }.to raise_error(AgentComputers::DiskResize::GuestResizeError)
    expect(computer.reload).to have_attributes(
      status: "running",
      disk_size: "100Gi",
      failure: "Disk resize to 100Gi failed: ssh timeout"
    )
  end

  it "does nothing when the computer is not running" do
    computer.update!(status: :stopped)
    expect(AgentComputers::DiskResize).not_to receive(:new)

    described_class.perform_now(computer, "60Gi")
  end
end
