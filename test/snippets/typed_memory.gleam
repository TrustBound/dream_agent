import dream_agent/error.{type AgentError}
import dream_agent/history.{type Origin}
import dream_agent/memory.{
  type Memory, type Store, item_to_text, memory, owner_audience, parse_item,
  save_item, serialize_item, set_audience, set_store,
}
import dream_agent/schema.{string_schema}
import dream_errors.{type Error}
import gleam/function.{identity}
import gleam/json.{string}

pub fn notes(store: Store(services, String)) -> Memory(services, String) {
  memory(
    name: "notes",
    schema: string_schema(),
    to_json: string,
    describe: identity,
  )
  |> set_store(store)
  |> set_audience(owner_audience)
}

pub fn round_trip(
  definition: Memory(services, String),
  note: String,
) -> Result(String, Error(AgentError)) {
  let encoded = serialize_item(definition, note)
  parse_item(definition, encoded)
}

pub fn record(
  definition: Memory(services, String),
  note: String,
  source: Origin,
) -> Result(Nil, Error(AgentError)) {
  save_item(definition, note, origin: source)
}

pub fn preview(definition: Memory(services, String), note: String) -> String {
  item_to_text(definition, note)
}
