import dream_agent/agent.{type AgentBinding}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/handoff.{
  type HandoffRequest, type HandoffResult, type HandoffStore, run_handoff,
}
import dream_errors.{type Error}

pub fn transfer(
  request: HandoffRequest,
  store: HandoffStore(transaction, caller, services),
  by caller: caller,
  to agent: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
) -> Result(ManagedResult(HandoffResult), Error(AgentError)) {
  run_handoff(request, store, by: caller, to: agent, definition:)
}
