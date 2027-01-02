module AgentComputers
  # Expands a running agent computer's root disk in place (PVC if expandable, disk.img via virsh blockresize,
  # guest GPT partition + btrfs filesystem). Leaves the computer running even if resizing fails: reverts disk_size
  # if the host disk image wasn't grown yet, and records the error on `failure` so the edit page explains why.
  class ResizeDiskJob < ApplicationJob
    queue_as :agent_computers

    def perform(agent_computer, previous_disk_size = nil)
      return unless agent_computer.running?

      AgentComputers::DiskResize.new(agent_computer).call(force_guest: true)
      agent_computer.update!(failure: nil) if agent_computer.failure.present?
    rescue StandardError => e
      attrs = { failure: "Disk resize to #{agent_computer.disk_size} failed: #{e.message}", updated_at: Time.current }
      if previous_disk_size.present? && !e.is_a?(AgentComputers::DiskResize::GuestResizeError)
        attrs[:disk_size] = previous_disk_size
      end
      agent_computer.update_columns(attrs)
      Rails.logger.error("Failed to resize disk for agent computer #{agent_computer.id}: #{e.message}")
      raise
    end
  end
end
