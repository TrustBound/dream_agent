import dream_agent/agent.{type Agent, agent_to_mermaid}

pub fn draw_agent(definition: Agent(services, input, output)) -> String {
  agent_to_mermaid(definition)
}
