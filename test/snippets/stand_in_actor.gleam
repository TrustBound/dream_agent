import dream_access.{type Actor, type Principal}
import dream_agent/agent.{type AgentBinding}
import dream_agent/authorization.{type StandInKey}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{create_stand_in_actor}
import dream_errors.{type Error}

pub fn identify_delegate(
  binding: AgentBinding(services, input, output),
  owner: Principal,
  key: StandInKey,
) -> Result(Actor, Error(AgentError)) {
  create_stand_in_actor(binding, owner, key)
}
