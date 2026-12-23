//// Report which caller-supplied constraint stopped execution. These values
//// describe observed outcomes. They set no budget or execution policy.

import dream_agent/money.{type Microdollars}

/// The accounting method explicitly chosen with the cost cap.
pub type SpendMode {
  /// Measure reported charges, including work that finishes after the cap.
  ReportedSpend
  /// Reserve a trustworthy upper bound before covered work starts.
  Reservation
}

/// The token category named in a recorded constraint.
pub type TokenKind {
  /// Ordinary input.
  InputTokens
  /// Generated output.
  OutputTokens
  /// The combined total.
  TotalTokens
  /// Cached input read by the provider.
  CacheReadTokens
  /// Input written to the cache.
  CacheWriteTokens
}

/// The specific constraint reported by a stopped execution.
pub type Limit {
  /// Model turns.
  TurnLimit(turns: Int)
  /// Delegation depth.
  DepthLimit(depth: Int)
  /// Agents in the run tree.
  AgentLimit(agents: Int)
  /// Cost in microdollars with the original accounting basis.
  CostLimit(cap: Microdollars, mode: SpendMode)
  /// Cost in the caller’s unit.
  ConvertedCostLimit(cap: Int, unit: String, mode: SpendMode)
  /// Tokens in one category.
  TokenLimit(kind: TokenKind, cap: Int)
  /// Provider requests.
  RequestLimit(cap: Int)
  /// Tool uses.
  ToolUseLimit(cap: Int)
  /// The provider ended generation at its output boundary.
  OutputTokenLimit
  /// Messages.
  MessageLimit(cap: Int)
  /// Rounds.
  RoundLimit(rounds: Int)
  /// Run memory in megabytes.
  MemoryLimit(megabytes: Int)
}
