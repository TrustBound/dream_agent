//// Typed identifiers shared across the public agent API.

import dream_uuid.{type Uuid}

/// The identity of a run when a failure belongs to a particular execution.
pub type RunId {
  /// The UUID allocated by the owner of the run.
  RunId(Uuid)
}
