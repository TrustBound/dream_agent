import dream_agent/error.{type AgentError}
import dream_agent/runtime.{type Runtime, type RuntimeName, find_runtime}
import dream_errors.{type Error}

pub fn locate_runtime(
  name: RuntimeName(services),
) -> Result(Runtime(services), Error(AgentError)) {
  find_runtime(name)
}
