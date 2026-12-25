import dream_access.{type Principal}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type LiveAccess, type LiveMetrics, type Runtime, get_live_metrics,
}
import dream_errors.{type Error}
import gleam/time/timestamp.{type Timestamp}

pub fn sample_workers(
  runtime: Runtime(services),
  access: LiveAccess(transaction),
  operator: Principal,
  now: Timestamp,
) -> Result(ManagedResult(LiveMetrics), Error(AgentError)) {
  get_live_metrics(runtime, access, by: operator, at: now)
}
