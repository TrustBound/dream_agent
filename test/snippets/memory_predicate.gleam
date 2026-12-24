import dream_access.{type Actor, type Rules, authorize_audience}
import dream_agent/access.{
  type MemoryRef, type Operation, type StorePredicate, ReadMemory,
  audience_to_predicate,
}
import gleam/option.{type Option}

pub fn memory_predicate(
  collection: MemoryRef,
  policy: Rules(Operation),
  by actor: Actor,
  readers readers: List(Option(Actor)),
) -> StorePredicate {
  authorize_audience(policy, ReadMemory(collection), by: actor, readers:)
  |> audience_to_predicate
}
