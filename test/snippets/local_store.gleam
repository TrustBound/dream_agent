import dream_access.{type AudienceAccess}
import dream_agent/history.{type Source}
import dream_agent/memory.{type Search, type Store}
import dream_agent/store/in_memory.{
  type Collection, create_in_memory_store, start_collection, stop_collection,
}
import dream_agent/tool.{type Tool}

pub fn collection(
  matches: fn(Search, String) -> Bool,
  visible: fn(Source, AudienceAccess) -> Bool,
) -> Collection(String) {
  start_collection(matches:, visible:)
}

pub fn notes(
  collection: Collection(String),
  writer: AudienceAccess,
  tools: fn() -> List(Tool(services)),
) -> Store(services, String) {
  create_in_memory_store(collection, writer:, tools:)
}

pub fn close(collection: Collection(String)) -> Nil {
  stop_collection(collection)
}
