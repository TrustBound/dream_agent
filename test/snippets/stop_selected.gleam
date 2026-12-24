import dream_agent/error.{type AgentError}
import dream_agent/runtime.{type Runtime, stop_runtime}
import dream_errors.{type Error}

pub fn stop_selected(
  runtime: Runtime(services),
) -> Result(Nil, Error(AgentError)) {
  stop_runtime(runtime)
}
