import dream_access.{type Principal}
import dream_agent/agent.{type AgentBinding}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{type StandIn, type StandInReader, load_stand_in}
import dream_errors.{type Error}

pub fn check_consent(
  binding: AgentBinding(services, input, output),
  reader: StandInReader(connection),
  owner: Principal,
) -> Result(StandIn, Error(AgentError)) {
  load_stand_in(binding, reader, by: owner)
}
