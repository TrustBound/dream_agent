//// References to observations used by the harness's chosen evaluator.

import dream_uuid.{type Uuid}

/// A goal may be shared by independent runs with separate histories.
pub type GoalRef {
  /// Resolve the goal under current authority in its organization.
  GoalRef(Uuid)
}

/// A durable pointer to evidence. An observation alone does not assess a goal.
pub type EvidenceRef {
  /// The caller checks scope and availability when resolving the reference.
  EvidenceRef(Uuid)
}
