import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type RuntimeConfig, type RuntimeName, create_runtime_name,
}
import dream_errors.{type Error}

pub fn named_definition(
  config: RuntimeConfig(services),
) -> Result(RuntimeName(services), Error(AgentError)) {
  create_runtime_name(config)
}
