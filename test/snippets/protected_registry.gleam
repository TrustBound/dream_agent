import dream_agent/config.{
  type Registry, add_provider, add_secret_text, create_config, get_secrets,
  validate_config,
}
import dream_agent/error.{type AgentError}
import dream_agent/protection.{remove_secrets}
import dream_agent/provider.{type Provider}
import dream_errors.{type Error}

pub fn protected_registry(
  provider: Provider,
  token: String,
) -> Result(Registry(services), Error(AgentError)) {
  create_config()
  |> add_secret_text(token)
  |> add_provider(provider)
  |> validate_config
}

pub fn protected_text(text: String, registry: Registry(services)) -> String {
  remove_secrets(text, get_secrets(registry))
}
