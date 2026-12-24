//// Goal and requirement findings supplied by the harness's chosen evaluator.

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

/// One identified requirement of the selected goal definition.
pub type RequirementRef {
  /// Resolve under the same authorized goal version as the assessment.
  RequirementRef(Uuid)
}

/// An evaluator's conclusion about a goal or one of its requirements.
/// An execution disposition cannot establish this result.
pub type GoalResult {
  /// The evaluator confirmed the intended result.
  Achieved
  /// The evaluator confirmed only part of the intended result.
  PartiallyAchieved
  /// The evaluator found the intended result was not achieved.
  Unmet
  /// Someone checked, but the available evidence was inconclusive.
  Unknown
  /// Nobody has made an assessment at this point in the history.
  NotAssessed
}

/// A finding and its own supporting observations.
pub type RequirementResult {
  /// Identify the requirement even when the evaluator has yet to check it.
  RequirementResult(
    id: RequirementRef,
    result: GoalResult,
    evidence: List(EvidenceRef),
  )
}

/// The assessment as of a particular snapshot. The evaluator supplies the
/// overall finding independently of the list of individual findings.
pub type Assessment {
  /// Keep evidence about the whole goal separate from each requirement's.
  /// Before any evaluation, use NotAssessed for the overall result.
  Assessment(
    overall: GoalResult,
    requirements: List(RequirementResult),
    evidence: List(EvidenceRef),
  )
}
