import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type ForkStore, ToolResultEdit, create_fork, fork_request, set_step_edit,
}
import dream_agent/identity.{type SessionId}
import dream_agent/message.{ResultText}
import dream_errors.{type Error}

pub fn correct_observation(
  session: SessionId,
  position: Int,
  correction: String,
  store: ForkStore(store),
  editor: Principal,
) -> Result(SessionId, Error(AgentError)) {
  fork_request(session: session, at: position)
  |> set_step_edit(ToolResultEdit([ResultText(correction)]))
  |> create_fork(store, by: editor)
}
