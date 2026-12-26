import dream_access.{type AgentRef, type Principal}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type SponsorChange, type SponsorChangeWriter, type SponsorStatus,
  save_sponsor_change,
}
import dream_errors.{type Error}

pub fn change_starts(
  agent: AgentRef,
  writer: SponsorChangeWriter(transaction, services),
  person: Principal,
  change: SponsorChange,
) -> Result(ManagedResult(SponsorStatus), Error(AgentError)) {
  save_sponsor_change(agent, writer, by: person, change:)
}
