//// The identity of an intended effect, its revisions and attempts.
//// The harness issues these values and verifies their scope before use.

import dream_access.{type Actor}
import dream_agent/goal.{type EvidenceRef}
import dream_uuid.{type Uuid}
import gleam/json.{type Json}

/// The same intent can span runs, attempts, provider calls and owners.
pub type ActionRef {
  /// Allocate a distinct reference for another intentional operation.
  ActionRef(Uuid)
}

/// The particular target, arguments and preconditions submitted for review.
pub type ActionRevision {
  /// A change to the effective action needs a new revision.
  ActionRevision(Uuid)
}

/// A single attempt to execute a revision.
pub type AttemptId {
  /// Keep this distinct from the destination's duplicate protection key.
  AttemptId(Uuid)
}

/// A condition for the destination to check atomically with a write.
pub type BusinessPrecondition {
  /// The integration defines the expected state and its representation.
  BusinessPrecondition(expected: Json)
}

/// Independent guarantees reported by the integration for the destination.
pub type DestinationCapabilities {
  /// A destination may enforce either guarantee, both, or neither.
  DestinationCapabilities(
    duplicate_protection: Bool,
    rejects_stale_writes: Bool,
  )
}

/// Trusted facts supplied after independently authorizing a status read.
pub type LookupContext {
  /// Correlation is for tracing the read and does not identify the action.
  LookupContext(actor: Actor, revision: ActionRevision, correlation: String)
}

/// A read-only observation. The evaluator interprets any evidence.
pub type Lookup {
  /// The tool or destination cannot check this action.
  Unsupported
  /// A read could not establish what happened.
  Inconclusive(evidence: List(EvidenceRef))
  /// Evidence about the operation, including pending and failed outcomes.
  Observed(evidence: List(EvidenceRef))
}
