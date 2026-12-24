import dream_access.{type Principal}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type DrainReceipt, type DrainStore, type Runtime, start_drain,
}
import dream_errors.{type Error}

pub fn close_intake(
  runtime: Runtime(services),
  store: DrainStore(services, transaction),
  operator: Principal,
) -> Result(ManagedResult(DrainReceipt), Error(AgentError)) {
  start_drain(runtime, store, by: operator)
}
