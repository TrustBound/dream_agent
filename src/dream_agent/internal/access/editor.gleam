//// Match the authenticated editor to a fresh membership. Use the current
//// roles when applying rules, even when the original session carried others.

import dream_access.{type Principal, Actor, ForPerson}
import dream_agent/authorization.{type ManagedAuthority}
import dream_agent/error.{type AgentError}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{RuleScopeMismatch}
import dream_errors.{type Error}

pub fn validate_editor(
  authority: ManagedAuthority,
  person: Principal,
) -> Result(Nil, Error(AgentError)) {
  case authority.actor, authority.organization {
    Actor(ForPerson(current), _), organization
      if current.id == person.id
      && current.organization == person.organization
      && organization == person.organization
    -> Ok(Nil)
    _, _ -> Error(create_error(RuleScopeMismatch))
  }
}
