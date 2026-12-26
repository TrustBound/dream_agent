import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type DecisionId}
import dream_agent/procedure.{
  type Publisher, type Version, save_publication_decision,
}
import dream_errors.{type Error}

pub fn publish_version(
  version: Version,
  decision: DecisionId,
  publisher: Publisher,
) -> Result(ManagedResult(DecisionId), Error(AgentError)) {
  save_publication_decision(version, decision:, using: publisher)
}
