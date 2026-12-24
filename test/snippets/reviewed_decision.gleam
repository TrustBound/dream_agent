import dream_access.{type Principal}
import dream_agent/decision.{
  type Decision, type DecisionStore, type Person, load_decision, to_person,
}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type DecisionId}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn review(
  id: DecisionId,
  store: DecisionStore(connection, details),
  reviewer: Principal,
) -> Result(Option(Decision(details)), Error(AgentError)) {
  load_decision(id, store, by: reviewer)
}

pub fn recipient(id: String) -> Person {
  to_person(id)
}
