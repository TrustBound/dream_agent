import dream_access.{type Principal}
import dream_agent/agent.{type AgentBinding}
import dream_agent/authorization.{type StandInKey}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type StandInWriter, save_stand_in_grant, save_stand_in_withdrawal,
}
import dream_errors.{type Error}
import gleam/time/timestamp.{type Timestamp}

pub fn grant_consent(
  binding: AgentBinding(services, input, output),
  writer: StandInWriter(connection),
  owner: Principal,
  expiry: Timestamp,
) -> Result(StandInKey, Error(AgentError)) {
  save_stand_in_grant(binding, writer, by: owner, until: expiry)
}

pub fn withdraw_consent(
  grant: StandInKey,
  writer: StandInWriter(connection),
  owner: Principal,
) -> Result(Nil, Error(AgentError)) {
  save_stand_in_withdrawal(grant, writer, by: owner)
}
