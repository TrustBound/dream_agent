import dream_agent/error.{type AgentError}
import dream_agent/history.{type History}
import dream_agent/summary.{
  type SummaryDriver, type SummaryRequest, type SummaryResult, run_summary,
}
import dream_errors.{type Error}

pub fn summarize_prefix(
  prefix: History,
  job: SummaryRequest,
  driver: SummaryDriver(turn, budget),
) -> Result(SummaryResult(budget), Error(AgentError)) {
  run_summary(prefix, job, driver)
}
