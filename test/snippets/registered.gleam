import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{
  type Definition, type Registry, Codec, Definition, add_agent,
  add_historical_agent, add_provider, create_config, validate_config,
}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type DefinitionVersion}
import dream_agent/provider.{type Provider}
import dream_errors.{type Error}
import gleam/dynamic/decode
import gleam/json

pub fn text_definition(
  version: DefinitionVersion,
) -> Definition(String, String) {
  let text = Codec(json.string, decode.string)
  Definition(version, text, text)
}

pub fn registered(
  active: AgentBinding(services, String, String),
  previous: AgentBinding(services, String, String),
  provider: Provider,
  current version: DefinitionVersion,
  prior historical: DefinitionVersion,
) -> Result(Registry(services), Error(AgentError)) {
  create_config()
  |> add_provider(provider)
  |> add_agent(active, definition: text_definition(version))
  |> add_historical_agent(previous, definition: text_definition(historical))
  |> validate_config
}
