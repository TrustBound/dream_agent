import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type ControlDriver, type Run, type RunControl, run_control,
}
import dream_errors.{type Error}

pub fn control_worker(
  run: Run,
  driver: ControlDriver(transaction, caller),
  by caller: caller,
  change change: RunControl,
) -> Result(ManagedResult(Run), Error(AgentError)) {
  run_control(run, driver, by: caller, change:)
}
