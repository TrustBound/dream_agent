//// Resolve the organization that supplies an actor's authority.

import dream_access.{type Actor, AsItself, ForPerson, StandingInFor}

pub fn get_organization(actor: Actor) -> String {
  case actor.authority {
    ForPerson(person) | StandingInFor(person, _) -> person.organization
    AsItself(_, organization, _) -> organization
  }
}
