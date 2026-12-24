import dream_access.{type Principal}
import dream_agent/agent.{type AgentBinding}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type Run, type RunStore, create_request, run_agent, set_input, set_readers,
}
import dream_errors.{type Error}

pub fn answer_in_channel(
  agent: AgentBinding(services, String, output),
  question: String,
  channel_members: List(Principal),
  commands: RunStore(store, services, String, output),
  by member: Principal,
) -> Result(Run, Error(AgentError)) {
  create_request(agent:)
  |> set_input(question)
  |> set_readers(channel_members)
  |> run_agent(commands, by: member)
}
