import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition, type Registry}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type Run, get_output}
import dream_errors.{type Error}

pub fn read_typed_output(
  run: Run,
  registry: Registry(services),
  binding: AgentBinding(services, input, output),
  definition: Definition(input, output),
) -> Result(output, Error(AgentError)) {
  get_output(run, registry, of: binding, definition:)
}
