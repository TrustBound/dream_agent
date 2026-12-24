import dream_agent/error.{type AgentError}
import dream_agent/evaluation.{
  type Observation, type Report, Expectation, add_case, dataset, run_evaluation,
}
import dream_agent/goal.{Achieved, Unmet}
import dream_agent/outcome.{ExecutionCompleted, ExecutionFailed}
import dream_errors.{type Error}
import gleam/option.{None, Some}

pub fn evaluate_refunds(
  observe: fn(String) -> Result(Observation(evaluator), Error(AgentError)),
) -> Report(evaluator) {
  dataset(name: "refunds")
  |> add_case(
    name: "declined",
    input: "order A",
    expect: Expectation(ExecutionCompleted, Unmet, Some("refund")),
  )
  |> add_case(
    name: "confirmed before failure",
    input: "order B",
    expect: Expectation(ExecutionFailed, Achieved, None),
  )
  |> run_evaluation(observe)
}
