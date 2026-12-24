import dream_agent/agent.{
  type Agent, type Destination, add_handoff, get_handoffs, has_handoff,
}

pub fn destinations(
  source: Agent(services, input, output),
  to target: Agent(services, next_input, next_output),
  description description: String,
) -> #(List(Destination), Bool) {
  let declared = source |> add_handoff(to: target, description:)
  #(get_handoffs(declared), has_handoff(declared, to: target))
}
