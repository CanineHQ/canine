module AgentComputers
  class EnqueueDiskResize
    extend LightService::Action

    expects :agent_computer, :previous_disk_size

    executed do |context|
      agent_computer = context.agent_computer
      next unless agent_computer.saved_change_to_disk_size? && agent_computer.running?

      agent_computer.update_column(:failure, nil) if agent_computer.failure.present?
      AgentComputers::ResizeDiskJob.perform_later(agent_computer, context.previous_disk_size)
    end
  end
end
