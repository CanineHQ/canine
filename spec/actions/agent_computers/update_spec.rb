require "rails_helper"

RSpec.describe AgentComputers::Update do
  let(:account_user) { create(:account_user) }
  let(:cluster) { create(:cluster, account: account_user.account) }
  let(:computer) { AgentComputer.create!(name: "desk", cluster:, account_user:, status: :running) }

  it "updates settings and returns a generic notice when memory and disk_size didn't change" do
    result = described_class.call(computer, { coding_agent: "pi" })

    expect(result).to be_success
    expect(result.notice).to eq("Settings saved.")
    expect(computer.reload.coding_agent).to eq("pi")
  end

  it "updates memory and tells the user to restart when running, or confirms immediately when stopped" do
    result = described_class.call(computer, { memory: "16Gi" })
    expect(result).to be_success
    expect(result.notice).to eq("Memory set to 16Gi. Stop and start the computer to apply it.")

    computer.update!(status: :stopped)
    result = described_class.call(computer, { memory: "32Gi" })
    expect(result).to be_success
    expect(result.notice).to eq("Memory set to 32Gi.")
  end

  it "enqueues ResizeDiskJob and clears stale failure when growing disk on a running computer" do
    computer.update!(failure: "previous resize error")

    result = nil
    expect {
      result = described_class.call(computer, { disk_size: "100Gi" })
    }.to have_enqueued_job(AgentComputers::ResizeDiskJob).with(computer, "60Gi")

    expect(result).to be_success
    expect(result.notice).to eq("Disk size set to 100Gi. Resizing live in the background.")
    expect(computer.reload).to have_attributes(disk_size: "100Gi", failure: nil)
  end

  it "saves disk_size without enqueuing ResizeDiskJob when stopped" do
    computer.update!(status: :stopped)

    result = nil
    expect {
      result = described_class.call(computer, { disk_size: "100Gi" })
    }.not_to have_enqueued_job(AgentComputers::ResizeDiskJob)

    expect(result).to be_success
    expect(result.notice).to eq("Disk size set to 100Gi. It will be resized on the next start.")
    expect(computer.reload.disk_size).to eq("100Gi")
  end

  it "fails cleanly without enqueuing ResizeDiskJob when validation fails" do
    computer.update!(disk_size: "100Gi")

    result = nil
    expect {
      result = described_class.call(computer, { disk_size: "60Gi" })
    }.not_to have_enqueued_job(AgentComputers::ResizeDiskJob)

    expect(result).to be_failure
    expect(result.message).to include("cannot be smaller than the current size (100Gi)")
    expect(computer.reload.disk_size).to eq("100Gi")
  end
end
