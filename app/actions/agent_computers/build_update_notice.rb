module AgentComputers
  class BuildUpdateNotice
    extend LightService::Action

    expects :agent_computer
    promises :notice

    executed do |context|
      agent_computer = context.agent_computer
      context.notice = if agent_computer.saved_change_to_disk_size?
        if agent_computer.running?
          "Disk size set to #{agent_computer.disk_size}. Resizing live in the background."
        else
          "Disk size set to #{agent_computer.disk_size}. It will be resized on the next start."
        end
      elsif agent_computer.saved_change_to_memory?
        if agent_computer.stopped?
          "Memory set to #{agent_computer.memory}."
        else
          "Memory set to #{agent_computer.memory}. Stop and start the computer to apply it."
        end
      else
        "Settings saved."
      end
    end
  end
end
