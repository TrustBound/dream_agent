import dream_agent/error.{type AgentError}
import dream_agent/execution.{type Run}
import dream_agent/outcome.{ProviderTurn}
import dream_agent/runtime.{type Runtime, WaitingFor, run_with_activity}
import dream_errors.{type Error}

pub fn provider_activity(
  run: Run,
  runtime: Runtime(services),
  wait: fn() -> value,
) -> Result(value, Error(AgentError)) {
  run_with_activity(
    run,
    runtime,
    path: "lead/helper",
    doing: WaitingFor(ProviderTurn),
    during: wait,
  )
}
