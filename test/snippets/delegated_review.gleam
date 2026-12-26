import dream_access.{
  type AgentRef, type Rules, add_approval, allow, ask, directly, permission,
  role, rules, through,
}
import dream_agent/access.{type Operation, ApproveAction, Dispatch}
import dream_agent/action.{type ActionRef, type ActionRevision}

pub fn build_review_rules(
  agent: AgentRef,
  action: ActionRef,
  version: ActionRevision,
) -> Rules(Operation) {
  let send = permission(Dispatch(action, version))
  let operator = role("operator")
  let reviewer = directly(role("reviewer"))
  rules()
  |> allow(operator, to: send)
  |> allow(
    through(operator, agent),
    to: send |> add_approval(ask(answered_by: reviewer)),
  )
  |> allow(reviewer, to: permission(ApproveAction(action, version)))
}
