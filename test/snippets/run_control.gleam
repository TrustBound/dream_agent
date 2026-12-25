import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type ControlStore, type Run, type RunControl, apply_run_control,
}
import dream_errors.{type Error}

pub fn control_snapshot(
  run: Run,
  store: ControlStore(transaction, caller),
  by caller: caller,
  change change: RunControl,
) -> Result(ManagedResult(Run), Error(AgentError)) {
  apply_run_control(run, store, by: caller, change:)
}
