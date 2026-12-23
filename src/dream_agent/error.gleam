//// Public failure context. Validation can fail before a run exists.

import dream_agent/failure.{type ConfigFault, type SchemaFault}
import dream_agent/identity.{type RunId}
import gleam/json.{type DecodeError}
import gleam/option.{type Option}

/// The original cause carried inside a shared Dream error.
pub type AgentError {
  /// Standalone definition checks have no run or agent identity.
  AgentError(run_id: Option(RunId), agent: Option(String), reason: Reason)
}

/// The typed reason an operation could not complete.
pub type Reason {
  /// A caller-supplied definition is not usable.
  ConfigInvalid(ConfigFault)
  /// An answer failed validation against its typed schema.
  AnswerInvalid(SchemaFault)
  /// A stored message is malformed or contains an unsupported part.
  MessageInvalid(DecodeError)
}
