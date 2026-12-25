import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Selection, load_fallback_request}
import dream_agent/provider.{type ModelRequest}
import dream_errors.{type Error}

pub fn fallback_request(
  journal: journal,
  read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
  audience: AudienceAccess,
  destination: ModelRequest,
) -> Result(ModelRequest, Error(AgentError)) {
  load_fallback_request(journal, read, for: audience, destination: destination)
}
