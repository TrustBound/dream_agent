import dream_agent/config.{
  type Config, type Registry, set_offline, validate_config,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn offline_registry(
  config: Config(services),
) -> Result(Registry(services), Error(AgentError)) {
  config |> set_offline() |> validate_config()
}
