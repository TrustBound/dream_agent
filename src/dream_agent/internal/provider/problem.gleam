//// Convert a request or registration failure without inventing a run context.

import dream_agent/error.{
  type AgentError, type Reason, AgentError, agent_error_to_dream_error,
}
import dream_errors.{type Error}
import gleam/option.{None}

pub fn create_error(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, reason))
}
