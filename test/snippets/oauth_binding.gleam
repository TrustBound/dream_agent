import dream_agent/error.{type AgentError}
import dream_agent/oauth.{
  type Binding, type Callback, type Metadata, type Pending, validate_callback,
  validate_metadata,
}
import dream_errors.{type Error}

pub fn check_discovery(
  binding: Binding,
  metadata: Metadata,
) -> Result(Pending, Error(AgentError)) {
  validate_metadata(binding, metadata)
}

pub fn check_return(
  pending: Pending,
  callback: Callback,
) -> Result(Binding, Error(AgentError)) {
  validate_callback(pending, callback)
}
