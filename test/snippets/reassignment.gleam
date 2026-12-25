import dream_access.{type Principal}
import dream_agent/decision.{
  type AssignmentWriter, type Decision, type DecisionVersion, type Person,
  save_reassignment,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn transfer(
  reviewed: Decision(details),
  writer: AssignmentWriter(connection),
  lead: Principal,
  recipient: Person,
  reason: String,
) -> Result(DecisionVersion, Error(AgentError)) {
  save_reassignment(reviewed, writer, by: lead, to: recipient, reason:)
}
