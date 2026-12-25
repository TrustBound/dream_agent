import dream_agent/execution.{type RunRequest, create_session_request, set_input}
import dream_agent/identity.{type SessionId}

pub fn session_input(
  session: SessionId,
  text: String,
) -> RunRequest(services, String, String) {
  create_session_request(session:) |> set_input(text)
}
