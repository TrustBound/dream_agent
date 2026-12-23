import dream_access.{type AgentRef}
import dream_agent/config.{type Registry, find_active_pin}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type DefinitionVersion}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn current_pin(
  reference: AgentRef,
  registry: Registry(services),
) -> Result(DefinitionVersion, Error(AgentError)) {
  use pin <- try(find_active_pin(reference, registry))
  Ok(pin.version)
}
