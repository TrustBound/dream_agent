import dream_agent/agent.{type AgentBinding}
import dream_agent/execution.{
  type InputSource, type RunRequest, create_continuation, set_source,
}
import dream_agent/identity.{type SessionId}

pub fn continued_session(
  session: SessionId,
  agent agent: AgentBinding(services, input, output),
  source source: InputSource,
) -> RunRequest(services, input, output) {
  create_continuation(session, agent:)
  |> set_source(source)
}
