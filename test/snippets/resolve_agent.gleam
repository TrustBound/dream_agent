import dream_access.{type AgentRef}
import dream_agent/agent.{type AgentBinding, find_binding, get_agent, get_name}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn resolve_agent(
  reference: AgentRef,
  in bindings: List(AgentBinding(services, input, output)),
) -> Result(String, Error(AgentError)) {
  use binding <- try(find_binding(reference, in: bindings))
  Ok(get_name(get_agent(binding)))
}
