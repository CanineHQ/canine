require "rails_helper"

RSpec.describe ClusterPackage::Installer::KubeVirt do
  let(:package) { create(:cluster).cluster_packages.create!(name: "kubevirt") }
  let(:installer) { described_class.new(package) }
  let(:reader) { instance_double(K8::Kubectl) }

  def node(name, kvm: nil, provider: nil)
    { "metadata" => { "name" => name }, "spec" => { "providerID" => provider }.compact,
      "status" => { "allocatable" => { "devices.kubevirt.io/kvm" => kvm }.compact, "nodeInfo" => { "osImage" => "Ubuntu" } } }
  end

  before do
    allow(installer).to receive(:output_reader).and_return(reader)
    allow(installer).to receive(:sleep)
  end

  it "waits for a node to report KVM, and otherwise says which nodes lack /dev/kvm and what to change" do
    allow(reader).to receive(:call).with(%w[get nodes -o json])
      .and_return({ items: [ node("a") ] }.to_json, { items: [ node("a", kvm: "1k") ] }.to_json)
    expect { installer.send(:ensure_kvm!, :kubectl) }.not_to raise_error # reported on the second check

    allow(reader).to receive(:call).with(%w[get nodes -o json]).and_return({ items: [ node("ip-10-0-1-2", provider: "aws:///us-east-1a/i-1") ] }.to_json)
    allow(reader).to receive(:call).with(%w[get daemonset virt-handler -n kubevirt -o jsonpath={.status.numberReady}]).and_return("1")
    expect { installer.send(:ensure_kvm!, :kubectl) }.to raise_error(described_class::NoKvmError) { |e|
      expect(e.message).to include("this cluster's only node (ip-10-0-1-2) doesn't have it", "bare-metal instance type", "press Retry")
    }

    allow(reader).to receive(:call).with(%w[get daemonset virt-handler -n kubevirt -o jsonpath={.status.numberReady}]).and_return("0")
    expect { installer.send(:ensure_kvm!, :kubectl) }.to raise_error(described_class::NoKvmError, /virt-handler\) isn't running/)

    package.failed_with!(described_class::NoKvmError.new("no kvm"))
    expect(package.reload).to have_attributes(status: "failed", error_message: "no kvm")
    package.installed!
    expect(package.reload.error_message).to be_nil
  end
end
