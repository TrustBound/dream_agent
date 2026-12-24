import dream_agent/evaluation.{
  type LiveEvaluation, type LiveResult, type LiveSource, run_sampled_evaluation,
}

pub fn score_live_run(
  source: LiveSource,
  plan: LiveEvaluation(budget, value, failure),
) -> LiveResult(value, failure) {
  run_sampled_evaluation(source, plan)
}
