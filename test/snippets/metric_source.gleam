import dream_access.{type Principal}
import dream_agent/runtime.{
  type MetricSource, type MetricTimer, type Runtime, start_metrics, stop_metrics,
}

pub fn register_source(
  runtime: Runtime(services),
  timer: MetricTimer(transaction, handle, problem),
  operator: Principal,
) -> Result(MetricSource(handle, problem), problem) {
  start_metrics(runtime, timer, by: operator)
}

pub fn release_source(
  source: MetricSource(handle, problem),
) -> Result(Nil, problem) {
  stop_metrics(source)
}
