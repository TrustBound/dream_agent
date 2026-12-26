//// Domain types owned by the workflow consumer.

/// A design to review.
pub type Design {
  /// A proposal before review.
  Design
}

/// The result of a single check.
pub type Findings {
  /// An individual report, independent of the proposal.
  Findings
}

/// A classification shared by the voting and routing examples.
pub type Decision {
  /// The ordinary path may proceed.
  Approve
  /// The proposal needs further review.
  Escalate
}
