import dream_agent/error.{type AgentError}
import dream_agent/evaluation.{
  type Judge, type JudgeInput, type JudgedReport, type Observation, type Score,
  Expectation, add_case, dataset, judge, run_judged_evaluation,
}
import dream_agent/goal.{Unmet}
import dream_agent/outcome.{ExecutionCompleted}
import dream_agent/provider.{type Model}
import dream_errors.{type Error}
import gleam/option.{None}

pub fn score_reply(
  model: Model,
  observe: fn(String) -> Result(Observation(evaluator), Error(AgentError)),
  identify: fn(String) -> reference,
  score: fn(Judge, JudgeInput(String)) -> Result(Score(value), Error(failure)),
) -> JudgedReport(reference, evaluator, value, failure) {
  let reviewer =
    judge(name: "clarity", model: model, rubric: "Does the reply explain why?")
  dataset(name: "refunds")
  |> add_case(
    name: "declined",
    input: "order A",
    expect: Expectation(ExecutionCompleted, Unmet, None),
  )
  |> run_judged_evaluation(
    observe,
    judged_by: reviewer,
    identify: identify,
    score: score,
  )
}
