//// Resolve the shape of a run and describe its applicable budgets.
//// Limit reports a boundary already reached. Cap describes a proposed
//// budget constraint. Resolution alone does not authorize a charge.

import dream_agent/identity.{type RunId}
import dream_agent/money.{type Conversion, type Microdollars}
import dream_uuid.{type Uuid}
import gleam/json.{type Json, array, int, object, string}
import gleam/list.{filter_map, reverse}
import gleam/option.{type Option, None, Some, or, unwrap}

/// The accounting method explicitly chosen with each cost or token cap.
pub type SpendMode {
  /// Measure reported usage, including work that finishes after the cap.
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
  /// The sum of ordinary input, output, cache reads and cache writes.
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
  TokenLimit(kind: TokenKind, cap: Int, mode: SpendMode)
  /// Provider requests.
  RequestLimit(cap: Int)
  /// Tool uses.
  ToolUseLimit(cap: Int)
  /// The provider ended generation at its output boundary.
  OutputTokenLimit
  /// Messages.
  MessageLimit(policy: MessagePolicy)
  /// Rounds.
  RoundLimit(rounds: Int)
  /// Effective memory allowance in VM heap words on the execution node.
  MemoryLimit(words: Int)
}

/// Which members occupy a slot in a shared run tree, including the lead.
pub type AgentCounting {
  /// Keep a slot for each unfinished run, even while parked.
  CountUnfinished
  /// Release a slot when parked. Acquire one again before running.
  CountExecuting
}

/// A positive number of agent slots shared by the run tree.
pub opaque type AgentCapacity {
  /// Only the checked constructor can supply a caller-selected capacity.
  AgentCapacity(slots: Int)
}

/// A validated positive number of delegation levels.
pub opaque type PositiveDepth {
  /// Construct this value through config.create_positive_depth.
  PositiveDepth(levels: Int)
}

/// Choose whether the lead may create descendants.
pub type TreeDepth {
  /// Permit the lead only.
  RootOnly
  /// Permit descendants through the given positive depth.
  MaxDepth(levels: PositiveDepth)
}

/// Partial overrides for independent run settings.
pub opaque type Limits {
  /// An omitted field inherits the next applicable setting.
  Limits(
    depth: Option(TreeDepth),
    concurrent_agents: Option(AgentCapacity),
    turns: Option(Int),
    agent_counting: Option(AgentCounting),
  )
}

/// Concrete shape after resolving each override separately.
pub type Shape {
  /// Depth and agent concurrency cover a tree. Turns belong to each agent.
  Shape(
    depth: TreeDepth,
    concurrent_agents: AgentCapacity,
    turns: Int,
    agent_counting: AgentCounting,
  )
}

/// A checked positive message allowance.
pub opaque type MessageCount {
  /// Validated at the configuration boundary.
  MessageCount(value: Int)
}

/// Choose the accounting unit on each message cap.
pub type MessagePolicy {
  /// Block every new publication, including one with no recipients.
  NoPublications
  /// Block publications that would create deliveries.
  NoDeliveries
  /// Charge once per accepted publication.
  CountPublications(count: MessageCount)
  /// Charge once per subscriber delivery created at publication.
  CountDeliveries(count: MessageCount)
}

/// One budget constraint. Every token and cost cap has its own accounting mode.
pub type Cap {
  /// An exact amount in microdollars.
  CostCap(mode: SpendMode, amount: Microdollars)
  /// Preserve the unit, rate version and conversion function together.
  ConvertedCostCap(mode: SpendMode, amount: Int, conversion: Conversion)
  /// A count in the specified category with an explicit accounting mode.
  TokenCap(mode: SpendMode, kind: TokenKind, tokens: Int)
  /// Count committed provider dispatches, even without a reply.
  RequestCap(requests: Int)
  /// Count committed tool dispatches, independent of model proposals.
  ToolUseCap(uses: Int)
  /// Apply during publication, separately from model and tool charges.
  MessageCap(policy: MessagePolicy)
}

/// A budget has an actual constraint. An absent budget is a different state.
pub opaque type Budget {
  /// Keep every supplied cap, including overlapping categories.
  Budget(reversed: List(Cap))
}

/// The durable owner of a constraint in a run tree.
pub type BudgetScope {
  /// All work in this tree.
  TreeScope(root: RunId)
  /// Work under the designated helper budget.
  HelperScope(id: Uuid)
  /// The tree's contribution to a shared organization budget.
  OrganizationScope(id: Uuid)
}

/// Additional scopes are independent of the selected tree budget.
pub type InheritedBudget(identity) {
  /// Keep the current organization's budget identity for shared accounting.
  OrganizationBudget(id: identity, budget: Budget)
  /// A helper and its descendants also count against the containing tree.
  HelperBudget(id: identity, budget: Budget)
}

/// The shape and all budget definitions required by an admission driver.
pub type ResolvedControls(identity) {
  /// A driver binds the tree definition to the root's durable budget.
  ResolvedControls(
    shape: Shape,
    tree: Budget,
    inherited: List(InheritedBudget(identity)),
  )
}

/// Protect the public count invariant.
@internal
pub fn validate_message_count(count: Int) -> Option(MessageCount) {
  case count > 0 {
    True -> Some(MessageCount(count))
    False -> None
  }
}

/// Read the checked count for the durable publisher.
///
/// ### Budget publications and deliveries independently <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/message_budget.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{create_message_count}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/limit.{
///   type Budget, CountDeliveries, CountPublications, MessageCap, add_cap,
///   create_budget, get_message_count,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn message_budget(
///   publications: Int,
///   deliveries: Int,
/// ) -> Result(Budget, Error(AgentError)) {
///   use messages <- try(create_message_count(publications))
///   use recipients <- try(create_message_count(deliveries))
///   create_budget(MessageCap(CountPublications(messages)))
///   |> add_cap(MessageCap(CountDeliveries(recipients)))
///   |> Ok
/// }
///
/// pub fn checked_count(count: Int) -> Result(Int, Error(AgentError)) {
///   use slots <- try(create_message_count(count))
///   Ok(get_message_count(slots))
/// }
/// ```
pub fn get_message_count(count: MessageCount) -> Int {
  count.value
}

/// Keep the checked depth invariant next to the opaque type.
@internal
pub fn validate_depth(levels: Int) -> Option(PositiveDepth) {
  case levels > 0 {
    True -> Some(PositiveDepth(levels))
    False -> None
  }
}

/// Encode the resolved depth for the storage adapter. The lead is at zero.
///
/// ### Restrict execution to the lead <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/tree_depth.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/limit.{
///   type Limits, type Shape, RootOnly, get_max_depth, set_max_depth,
/// }
///
/// pub fn lead_only(limits: Limits) -> Limits {
///   set_max_depth(limits, RootOnly)
/// }
///
/// pub fn stored_depth(shape: Shape) -> Int {
///   get_max_depth(shape.depth)
/// }
/// ```
pub fn get_max_depth(depth: TreeDepth) -> Int {
  case depth {
    RootOnly -> 0
    MaxDepth(levels) -> levels.levels
  }
}

/// Keep the opaque constructor and its positive invariant together.
@internal
pub fn validate_capacity(slots: Int) -> Option(AgentCapacity) {
  case slots > 0 {
    True -> Some(AgentCapacity(slots))
    False -> None
  }
}

/// Read the positive slot count for a trusted scheduler or storage adapter.
///
/// ### Read a checked slot count <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/agent_capacity.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/limit.{type Shape, get_agent_capacity}
///
/// pub fn get_slots(shape: Shape) -> Int {
///   get_agent_capacity(shape.concurrent_agents)
/// }
/// ```
pub fn get_agent_capacity(capacity: AgentCapacity) -> Int {
  capacity.slots
}

/// Leave every shape setting open to inheritance.
///
/// ### Resolve independent shape fields <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_shape.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{create_agent_capacity, create_positive_depth}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/limit.{
///   type Shape, MaxDepth, apply_limits, create_limits, set_max_concurrent_agents,
///   set_max_depth, set_max_turns,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn run_shape(
///   depth depth: Int,
///   agents agents: Int,
///   turns turns: Int,
/// ) -> Result(Shape, Error(AgentError)) {
///   use capacity <- try(create_agent_capacity(agents))
///   use levels <- try(create_positive_depth(depth))
///   let defaults =
///     create_limits()
///     |> set_max_depth(MaxDepth(levels))
///     |> set_max_concurrent_agents(capacity)
///   Ok(create_limits() |> set_max_turns(turns) |> apply_limits(defaults))
/// }
/// ```
pub fn create_limits() -> Limits {
  Limits(None, None, None, None)
}

/// Specify the delegation depth of the tree.
///
/// ### Resolve independent shape fields <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_shape.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{create_agent_capacity, create_positive_depth}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/limit.{
///   type Shape, MaxDepth, apply_limits, create_limits, set_max_concurrent_agents,
///   set_max_depth, set_max_turns,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn run_shape(
///   depth depth: Int,
///   agents agents: Int,
///   turns turns: Int,
/// ) -> Result(Shape, Error(AgentError)) {
///   use capacity <- try(create_agent_capacity(agents))
///   use levels <- try(create_positive_depth(depth))
///   let defaults =
///     create_limits()
///     |> set_max_depth(MaxDepth(levels))
///     |> set_max_concurrent_agents(capacity)
///   Ok(create_limits() |> set_max_turns(turns) |> apply_limits(defaults))
/// }
/// ```
pub fn set_max_depth(limits: Limits, depth: TreeDepth) -> Limits {
  Limits(..limits, depth: Some(depth))
}

/// Specify the number of agents that may be active in the tree together.
///
/// ### Resolve independent shape fields <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_shape.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{create_agent_capacity, create_positive_depth}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/limit.{
///   type Shape, MaxDepth, apply_limits, create_limits, set_max_concurrent_agents,
///   set_max_depth, set_max_turns,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn run_shape(
///   depth depth: Int,
///   agents agents: Int,
///   turns turns: Int,
/// ) -> Result(Shape, Error(AgentError)) {
///   use capacity <- try(create_agent_capacity(agents))
///   use levels <- try(create_positive_depth(depth))
///   let defaults =
///     create_limits()
///     |> set_max_depth(MaxDepth(levels))
///     |> set_max_concurrent_agents(capacity)
///   Ok(create_limits() |> set_max_turns(turns) |> apply_limits(defaults))
/// }
/// ```
pub fn set_max_concurrent_agents(
  limits: Limits,
  agents: AgentCapacity,
) -> Limits {
  Limits(..limits, concurrent_agents: Some(agents))
}

/// Choose how the tree counts agents without changing its capacity.
/// The run overrides the application setting. Both can omit this choice
/// to count every unfinished run.
///
/// ### Select which agents occupy a slot <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/agent_counting.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/limit.{
///   type AgentCounting, type Limits, type Shape, apply_limits, set_agent_counting,
/// }
///
/// pub fn agent_counting(
///   run: Limits,
///   defaults: Limits,
///   counting: AgentCounting,
/// ) -> Shape {
///   run |> set_agent_counting(counting) |> apply_limits(defaults)
/// }
/// ```
pub fn set_agent_counting(limits: Limits, counting: AgentCounting) -> Limits {
  Limits(..limits, agent_counting: Some(counting))
}

/// Specify the turn ceiling of each agent.
///
/// ### Resolve independent shape fields <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_shape.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{create_agent_capacity, create_positive_depth}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/limit.{
///   type Shape, MaxDepth, apply_limits, create_limits, set_max_concurrent_agents,
///   set_max_depth, set_max_turns,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn run_shape(
///   depth depth: Int,
///   agents agents: Int,
///   turns turns: Int,
/// ) -> Result(Shape, Error(AgentError)) {
///   use capacity <- try(create_agent_capacity(agents))
///   use levels <- try(create_positive_depth(depth))
///   let defaults =
///     create_limits()
///     |> set_max_depth(MaxDepth(levels))
///     |> set_max_concurrent_agents(capacity)
///   Ok(create_limits() |> set_max_turns(turns) |> apply_limits(defaults))
/// }
/// ```
pub fn set_max_turns(limits: Limits, turns: Int) -> Limits {
  Limits(..limits, turns: Some(turns))
}

/// Apply each run field over the application's field. The shipped settings
/// are depth 3, 20 concurrent agents per tree and 50 turns per agent.
///
/// ### Resolve independent shape fields <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_shape.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{create_agent_capacity, create_positive_depth}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/limit.{
///   type Shape, MaxDepth, apply_limits, create_limits, set_max_concurrent_agents,
///   set_max_depth, set_max_turns,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn run_shape(
///   depth depth: Int,
///   agents agents: Int,
///   turns turns: Int,
/// ) -> Result(Shape, Error(AgentError)) {
///   use capacity <- try(create_agent_capacity(agents))
///   use levels <- try(create_positive_depth(depth))
///   let defaults =
///     create_limits()
///     |> set_max_depth(MaxDepth(levels))
///     |> set_max_concurrent_agents(capacity)
///   Ok(create_limits() |> set_max_turns(turns) |> apply_limits(defaults))
/// }
/// ```
pub fn apply_limits(run: Limits, defaults: Limits) -> Shape {
  Shape(
    depth: unwrap(or(run.depth, defaults.depth), MaxDepth(PositiveDepth(3))),
    concurrent_agents: unwrap(
      or(run.concurrent_agents, defaults.concurrent_agents),
      AgentCapacity(20),
    ),
    turns: unwrap(or(run.turns, defaults.turns), 50),
    agent_counting: unwrap(
      or(run.agent_counting, defaults.agent_counting),
      CountUnfinished,
    ),
  )
}

/// Begin a budget with a caller-supplied cap. There is no shipped amount.
///
/// ### Choose a mode for every cost cap <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_budget.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/limit.{
///   type Cap, type SpendMode, ConvertedCostCap, CostCap, add_cap, create_budget,
///   get_caps,
/// }
/// import dream_agent/money.{type Conversion, type Microdollars}
///
/// pub fn run_budget(
///   amount: Microdollars,
///   mode mode: SpendMode,
///   converted converted: Int,
///   conversion conversion: Conversion,
///   converted_mode selected: SpendMode,
/// ) -> List(Cap) {
///   create_budget(CostCap(mode:, amount:))
///   |> add_cap(ConvertedCostCap(mode: selected, amount: converted, conversion:))
///   |> get_caps
/// }
/// ```
pub fn create_budget(first: Cap) -> Budget {
  Budget([first])
}

/// Retain an additional independent constraint in this budget.
///
/// ### Choose a mode for every cost cap <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_budget.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/limit.{
///   type Cap, type SpendMode, ConvertedCostCap, CostCap, add_cap, create_budget,
///   get_caps,
/// }
/// import dream_agent/money.{type Conversion, type Microdollars}
///
/// pub fn run_budget(
///   amount: Microdollars,
///   mode mode: SpendMode,
///   converted converted: Int,
///   conversion conversion: Conversion,
///   converted_mode selected: SpendMode,
/// ) -> List(Cap) {
///   create_budget(CostCap(mode:, amount:))
///   |> add_cap(ConvertedCostCap(mode: selected, amount: converted, conversion:))
///   |> get_caps
/// }
/// ```
pub fn add_cap(budget: Budget, cap: Cap) -> Budget {
  Budget([cap, ..budget.reversed])
}

/// Read the caps in declaration order without evaluating any conversion.
///
/// ### Choose a mode for every cost cap <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_budget.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/limit.{
///   type Cap, type SpendMode, ConvertedCostCap, CostCap, add_cap, create_budget,
///   get_caps,
/// }
/// import dream_agent/money.{type Conversion, type Microdollars}
///
/// pub fn run_budget(
///   amount: Microdollars,
///   mode mode: SpendMode,
///   converted converted: Int,
///   conversion conversion: Conversion,
///   converted_mode selected: SpendMode,
/// ) -> List(Cap) {
///   create_budget(CostCap(mode:, amount:))
///   |> add_cap(ConvertedCostCap(mode: selected, amount: converted, conversion:))
///   |> get_caps
/// }
/// ```
pub fn get_caps(budget: Budget) -> List(Cap) {
  reverse(budget.reversed)
}

/// Encode the message_caps field of a root run's limits for the publisher.
/// Keep overlapping constraints in declaration order.
///
/// ### Encode the tree message caps <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/stored_messages.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/limit.{type Budget, message_caps_to_json}
/// import gleam/json.{to_string}
///
/// pub fn stored_messages(budget: Budget) -> String {
///   to_string(message_caps_to_json(budget))
/// }
/// ```
pub fn message_caps_to_json(budget: Budget) -> Json {
  array(
    filter_map(get_caps(budget), get_message_policy),
    of: message_policy_to_json,
  )
}

fn get_message_policy(cap: Cap) -> Result(MessagePolicy, Nil) {
  case cap {
    MessageCap(policy) -> Ok(policy)
    _ -> Error(Nil)
  }
}

fn message_policy_to_json(policy: MessagePolicy) -> Json {
  case policy {
    NoPublications -> object([#("unit", string("no_publications"))])
    NoDeliveries -> object([#("unit", string("no_deliveries"))])
    CountPublications(count) -> build_message_cap("publications", count)
    CountDeliveries(count) -> build_message_cap("deliveries", count)
  }
}

fn build_message_cap(unit: String, count: MessageCount) -> Json {
  object([#("unit", string(unit)), #("count", int(get_message_count(count)))])
}
