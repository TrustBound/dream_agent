import dream_agent/error.{type AgentError}
import dream_agent/runtime.{type Runtime, type RuntimeName, start_runtime}
import dream_errors.{type Error}

pub fn local_runtime(
  name: RuntimeName(services),
) -> Result(Runtime(services), Error(AgentError)) {
  start_runtime(name)
}
