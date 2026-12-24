import dream_agent/workflow.{type StepPlan, operation_to_key}

pub fn journal_position(plan: StepPlan) -> String {
  operation_to_key(plan)
}
