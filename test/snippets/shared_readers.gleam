import dream_access.{
  type Actor, type AgentRef, type AudienceAccess, allow, authorize_audience,
  permission, role, rules, through,
}
import dream_agent/access.{ReadRuns}
import gleam/option.{type Option}

pub fn authorize_receipt(
  agent: AgentRef,
  by operator: Actor,
  readers people: List(Option(Actor)),
) -> AudienceAccess {
  let read = ReadRuns(agent)
  let sender = role("operator")
  rules()
  |> allow(sender, to: permission(read))
  |> allow(through(sender, agent), to: permission(read))
  |> allow(role("recipient"), to: permission(read))
  |> authorize_audience(read, by: operator, readers: people)
}
