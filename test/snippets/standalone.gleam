import dream_agent/agent.{type Agent, agent, get_name}

pub fn standalone() -> String {
  let helper: Agent(Nil, String, String) = agent(name: "helper")
  get_name(helper)
}
