import dream_agent/workflow.{
  type Invocation, type Plan, invocation_to_key, plan_to_key,
}

pub fn journal_keys(plan: Plan, call: Invocation) -> #(String, String) {
  #(plan_to_key(plan), invocation_to_key(call))
}
