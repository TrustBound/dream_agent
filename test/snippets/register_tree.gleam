import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{
  type Config, type Definition, add_child, add_registration, create_registration,
}

pub fn register_tree(
  config: Config(services),
  lead: AgentBinding(services, String, String),
  text: Definition(String, String),
  helper: AgentBinding(services, Int, Int),
  numbers: Definition(Int, Int),
) -> Config(services) {
  let child = create_registration(helper, definition: numbers)
  let tree = create_registration(lead, definition: text) |> add_child(child)
  add_registration(config, tree)
}
