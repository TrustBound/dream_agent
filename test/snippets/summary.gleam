import dream_agent/outcome.{
  type ExecutionSummary, Completed, TextOutput, outcome_to_summary,
}

pub fn summary() -> ExecutionSummary {
  outcome_to_summary(Completed(TextOutput("private")))
}
