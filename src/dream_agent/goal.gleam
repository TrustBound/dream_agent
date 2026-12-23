//// References to observations used by the harness's chosen evaluator.

import dream_uuid.{type Uuid}

/// A durable pointer to evidence. An observation alone does not assess a goal.
pub type EvidenceRef {
  /// The caller checks scope and availability when resolving the reference.
  EvidenceRef(Uuid)
}
