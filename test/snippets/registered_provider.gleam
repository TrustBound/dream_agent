import dream_agent/config.{type Registry, find_provider}
import dream_agent/error.{type AgentError}
import dream_agent/provider.{type Model, get_name}
import dream_errors.{type Error}
import gleam/result.{map}

pub fn registered_provider(
  model: Model,
  registry: Registry(services),
) -> Result(String, Error(AgentError)) {
  find_provider(model, registry) |> map(get_name)
}
