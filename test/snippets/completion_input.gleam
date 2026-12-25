import dream_agent/config.{
  type Branch, type Registry, type StoredInput, type StoredOutput,
  serialize_completion,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn prepare_completion(
  output: StoredOutput,
  source: Branch(services, input, result),
  target: Branch(services, result, final),
  registry: Registry(services),
) -> Result(StoredInput, Error(AgentError)) {
  serialize_completion(output, from: source, to: target, using: registry)
}
