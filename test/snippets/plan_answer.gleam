import dream_agent/permission.{
  type Mode, type PlanAnswer, PlanApproved, PlanDenied, PlanOnly,
}
import gleam/option.{type Option, None, Some}

pub fn apply_plan_answer(answer: PlanAnswer) -> #(Mode, Option(String)) {
  case answer {
    PlanApproved(mode) -> #(mode, None)
    PlanDenied(message) -> #(PlanOnly, Some(message))
  }
}
