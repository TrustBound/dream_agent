//// Typed identifiers shared across the public agent API.

import dream_uuid.{type Uuid}

/// The identity of a run when a failure belongs to a particular execution.
pub type RunId {
  /// The UUID allocated by the owner of the run.
  RunId(Uuid)
}

/// A saved set of named entries within the caller's organization.
pub type RuleId {
  /// Keep the ID stable when replacing the entries.
  RuleId(Uuid)
}

/// The conversation to which a run belongs.
pub type SessionId {
  /// Stable across handoffs in the same session.
  SessionId(Uuid)
}

/// An individual pending or resolved decision.
pub type DecisionId {
  /// Distinct from its run and from a reviewer.
  DecisionId(Uuid)
}

/// A committed execution state.
pub type RunVersion {
  /// Compare this version when advancing a snapshot.
  RunVersion(Uuid)
}

/// A registered version of an agent definition.
pub type DefinitionVersion {
  /// A harness-supplied version identifying the definition and codecs.
  DefinitionVersion(String)
}

/// A JSON-RPC correlation identifier, scoped to one direction of one
/// connection. The two representations have distinct identities.
pub type RpcId {
  /// A JSON string, preserved exactly after JSON decoding.
  TextId(String)
  /// A JSON integer, including zero.
  IntegerId(Int)
}

/// Stable identity reserved by the integration for one remote workspace.
pub type RemoteJobId {
  /// Provider-specific job identifier in the configured service.
  RemoteJobId(value: String)
}

/// A task ID is meaningful only at the original agent interface.
pub type RemoteTaskId {
  /// Persist with the issuing endpoint and action revision.
  RemoteTaskId(value: String)
}
