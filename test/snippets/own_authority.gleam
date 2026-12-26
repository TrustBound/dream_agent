import dream_access.{type AgentRef, type Rules, allow, itself, permission, rules}
import dream_agent/access.{type MemoryRef, type Operation, ReadMemory}

pub fn build_index_rules(
  indexer: AgentRef,
  collection: MemoryRef,
) -> Rules(Operation) {
  rules() |> allow(itself(indexer), to: permission(ReadMemory(collection)))
}
