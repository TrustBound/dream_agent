import dream_access.{
  type Actor, type Matcher, type Principal, Actor, ForPerson, anyone,
  create_agent_ref, through,
}
import dream_agent/agent.{type Agent, agent, create_binding, get_agent_ref}
import dream_uuid.{type Uuid}

pub fn registration(
  stored_id: Uuid,
  by person: Principal,
) -> #(Matcher, Actor) {
  let definition: Agent(Nil, String, String) = agent(name: "Support")
  let support =
    create_binding(definition, reference: create_agent_ref(stored_id))
  let key = get_agent_ref(support)
  #(through(anyone(), key), Actor(ForPerson(person), [key]))
}
