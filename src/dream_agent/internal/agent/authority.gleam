//// Resolve the organization that supplies an actor's authority.

import dream_access.{
  type Actor, type Principal, AsItself, ForPerson, StandingInFor,
}

import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub type SponsorLoader(services) {
  SponsorLoader(
    load: fn(String, services) -> Result(List(Principal), Error(AgentError)),
  )
}

pub fn get_organization(actor: Actor) -> String {
  case actor.authority {
    ForPerson(person) | StandingInFor(person, _) -> person.organization
    AsItself(_, organization, _) -> organization
  }
}
