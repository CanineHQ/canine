module AgentComputers
  class Save
    extend LightService::Action

    expects :agent_computer, :params
    promises :agent_computer, :previous_disk_size

    executed do |context|
      agent_computer = context.agent_computer
      context.previous_disk_size = agent_computer.disk_size

      unless agent_computer.update(context.params)
        context.fail_and_return!(agent_computer.errors.full_messages.to_sentence)
      end
    end
  end
end
