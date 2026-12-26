import dream_agent/agent.{type Agent, add_memory}
import dream_agent/memory.{
  type Store, memory, owner_audience, set_audience, set_store,
}
import dream_agent/schema.{type Schema}
import dream_agent/store/file_types.{type File}
import gleam/json.{type Json}

pub fn offer_files(
  agent: Agent(services, input, output),
  store: Store(services, File),
  schema: Schema(File),
  encode: fn(File) -> Json,
) -> Agent(services, input, output) {
  let files =
    memory(name: "files", schema: schema, to_json: encode, describe: fn(file) {
      file.path
    })
    |> set_store(store)
    |> set_audience(owner_audience)
  add_memory(agent, files)
}
