import dream_access.{type Principal}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type LiveAccess, type LiveRun, type Runtime, get_live_runs,
}
import dream_errors.{type Error}

pub fn observe_workers(
  runtime: Runtime(services),
  access: LiveAccess(transaction),
  operator: Principal,
) -> Result(ManagedResult(List(LiveRun)), Error(AgentError)) {
  get_live_runs(runtime, access, by: operator)
}
