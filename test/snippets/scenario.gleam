import dream_agent/mock_model.{
  type Exchange, type Script, type ScriptEvent, create_mock_provider,
  start_script,
}
import dream_agent/provider.{type Capabilities, type Provider}
import gleam/erlang/process.{type Subject}

pub fn scenario(
  exchanges: List(Exchange),
  observed: Subject(ScriptEvent),
  describe: fn(String) -> Capabilities,
) -> #(Script, Provider) {
  let script = start_script(exchanges, observed:)
  #(script, create_mock_provider(script, describe:))
}
