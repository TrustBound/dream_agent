import dream_agent/action.{type ActionRef}
import dream_agent/execution.{
  type RunRequest, type SessionOrder, add_action, add_parts, set_goal,
  set_metadata, set_session, set_session_order,
}
import dream_agent/goal.{type GoalRef}
import dream_agent/identity.{type SessionId}
import dream_agent/message.{type UserPart}
import dream_agent/tool.{type Tool}
import gleam/json.{type Json}

pub fn bound_request(
  request: RunRequest(services, input, output),
  session: SessionId,
  order: SessionOrder,
  goal: GoalRef,
  action: ActionRef,
  tool: Tool(services),
  parts: List(UserPart),
  metadata: Json,
) -> RunRequest(services, input, output) {
  request
  |> set_session(session)
  |> set_session_order(order)
  |> set_goal(goal)
  |> add_action(action, tool:)
  |> add_parts(parts)
  |> set_metadata(metadata)
}
