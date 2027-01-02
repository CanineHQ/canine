module AgentComputers
  class Update
    extend LightService::Organizer

    def self.call(agent_computer, params)
      with(
        agent_computer:,
        params:
      ).reduce(
        AgentComputers::Save,
        AgentComputers::EnqueueDiskResize,
        AgentComputers::BuildUpdateNotice
      )
    end
  end
end
