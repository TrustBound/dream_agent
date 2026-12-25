import dream_agent/error.{type AgentError}
import dream_agent/execution.{type Run}
import dream_agent/runtime.{
  type Runtime, type TracedActivity, run_traced_activity,
}
import dream_agent/trace.{type Trace}
import dream_errors.{type Error}

pub fn traced_activity(
  run: Run,
  runtime: Runtime(services),
  parent: Trace(handle),
  activity: TracedActivity,
  work: fn(Trace(handle)) -> Result(value, Error(AgentError)),
) -> Result(value, Error(AgentError)) {
  run_traced_activity(
    run,
    runtime,
    path: "lead/helper",
    doing: activity,
    parent: parent,
    during: work,
  )
}
