//// Assemble and validate a harness-scoped registry without opening connections.
//// Register trusted definitions and adapters only. Lookups convey no authority.

import dream_access.{type AgentRef, type ReviewPolicyRef}
import dream_agent/agent.{
  type Agent, type AgentBinding, add_link, get_agent, get_agent_ref,
  get_compactions, get_name as get_agent_name, get_path, get_sponsor_loader,
  get_structure, get_subscriptions, get_tools, require_choices, validate_agent,
}
import dream_agent/compaction.{validate_compactions}
import dream_agent/error.{type AgentError}
import dream_agent/failure.{
  DuplicateAgentName, DuplicateProvider, DuplicateReviewPolicy,
  InvalidAgentCapacity, InvalidMessageCount, InvalidTreeDepth,
}
import dream_agent/identity.{type DefinitionVersion}
import dream_agent/internal/agent/authority.{type SponsorLoader}
import dream_agent/internal/agent/contract.{type LocalContract, create_contract}
import dream_agent/internal/agent/stages.{
  type DispatchInput, type Receipt, type Selected, type Target, Child,
  Classifier, Direct, Fixed, Initial, Linked, Script, Selected, Send, Target,
  get_targets,
}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/limit.{
  type AgentCapacity, type Budget, type InheritedBudget, type Limits,
  type MessageCount, type PositiveDepth, type ResolvedControls, ResolvedControls,
  apply_limits, create_limits, validate_capacity, validate_depth,
  validate_message_count,
}
import dream_agent/outcome.{
  AmbiguousAgent, BudgetNotSet, ConfigInvalid, DefinitionUnavailable,
  StoredInputInvalid, StoredOutputInvalid, UnknownAgent, UnknownProvider,
}
import dream_agent/protection.{type Secrets, add_text, create_secrets}
import dream_agent/provider.{
  type Model, type Provider, add_header_secrets, get_name,
}
import dream_agent/review.{
  type AuthorityVersion, type ReviewCheck, type ReviewContext, type ReviewPolicy,
  apply_policy, get_reference,
}
import dream_agent/schedule.{type Schedule, type SchedulePlan, validate_schedule}

import dream_agent/tool.{type Tool}
import dream_agent/topic.{
  type MessageSource, type PayloadCodec, type Publication, type Source,
  Completion, Named, ProducerSource, deserialize_publication, get_message_source,
  get_source,
}
import dream_agent/turn.{type State, create_registered_state}
import dream_errors.{type Error}
import gleam/dict.{type Dict, get, has_key, insert, new, upsert}
import gleam/dynamic/decode.{type Decoder}
import gleam/json.{type DecodeError, type Json, parse, to_string}
import gleam/list.{
  contains as includes, filter_map, find, flatten, fold, map, prepend, reverse,
  try_fold, try_map, unique,
}
import gleam/option.{type Option, None, Some, or}
import gleam/result.{all, map_error, try}
import gleam/set.{type Set, contains}

/// A target bound by the exhaustive function for a declared classifier choice.
pub type Branch(services, input, output) {
  /// Both codecs belong to this exact version of the destination.
  Branch(
    agent: AgentBinding(services, input, output),
    definition: Definition(input, output),
  )
}

type Alternative(choice, input, output) {
  Alternative(
    label: String,
    choice: choice,
    target: Target,
    definition: Definition(input, output),
    choices: fn() -> Result(List(#(String, output)), Error(AgentError)),
  )
}

/// A reversible JSON representation supplied by the harness.
pub type Codec(value) {
  /// Keep the encoder and decoder on the same Gleam type.
  Codec(encode: fn(value) -> Json, decode: Decoder(value))
}

/// The version covers the definition and both storage codecs.
pub type Definition(input, output) {
  /// Change the version when persisted values change meaning.
  Definition(
    version: DefinitionVersion,
    input: Codec(input),
    output: Codec(output),
  )
}

/// The exact managed identity to recover. A display name cannot select it.
pub type Pin {
  /// Use the stable reference within the authorized scope of the registry.
  Pin(agent: AgentRef, version: DefinitionVersion)
}

/// Private journal input. Persist these fields under the applicable content policy.
pub type StoredInput {
  /// Load the pin from trusted run metadata.
  StoredInput(pin: Pin, body: String)
}

/// Private journal output. This is distinct from a request or an approval.
pub type StoredOutput {
  /// Keep the producing version with the encoded value.
  StoredOutput(pin: Pin, body: String)
}

/// Shape and tree budget overrides for the application or a run.
pub opaque type Controls {
  /// Absence preserves inheritance independently for each setting.
  Controls(limits: Limits, budget: Option(Budget))
}

/// A local group of agents sharing one service type.
/// Use the builders in dream_agent/team before registering this value.
pub opaque type Team(services) {
  Team(name: String, lead: LocalContract, members: List(LocalContract))
}

/// Registered definitions for a lead and its members in declaration order.
pub type TeamPlan {
  /// Resolve the references in this registry before admitting any member.
  TeamPlan(name: String, lead: Pin, members: List(Pin))
}

type TeamIndex(services) {
  TeamIndex(values: Dict(LocalContract, Pin), registry: Registry(services))
}

/// A builder can compose agents with different input and output types.
pub opaque type Config(services) {
  /// Service types must agree across all registered tools.
  Config(
    providers: List(Provider),
    offline: Bool,
    candidates: List(Candidate(services)),
    reviews: List(ReviewPolicy(services)),
    teams: List(Team(services)),
    schedules: List(Result(SchedulePlan(services), Error(AgentError))),
    secrets: Secrets,
    defaults: Controls,
  )
}

/// A managed agent and its nested registrations in the same service scope.
pub opaque type Registration(services) {
  /// Each node captures its own typed binding and codecs.
  Registration(
    candidate: Candidate(services),
    children: List(Registration(services)),
  )
}

/// Immutable lookup tables for a single trusted scope.
pub opaque type Registry(services) {
  /// Only an active entry can receive new work.
  Registry(
    providers: Dict(String, Provider),
    active: Dict(AgentRef, Pin),
    reviews: Dict(ReviewPolicyRef, ReviewPolicy(services)),
    subscribers: Dict(MessageSource, List(Pin)),
    teams: Dict(Pin, List(TeamPlan)),
    schedules: List(SchedulePlan(services)),
    definitions: Dict(Pin, Entry(services)),
    secrets: Secrets,
    defaults: Controls,
  )
}

type Selection {
  Active
  Historical
}

type Candidate(services) {
  Candidate(
    selection: Selection,
    value: LocalContract,
    pin: Pin,
    name: String,
    model: Result(Option(Model), Error(AgentError)),
    targets: List(Target),
    entry: Entry(services),
  )
}

type Entry(services) {
  Entry(
    subscriptions: List(MessageSource),
    sponsors: Option(SponsorLoader(services)),
    deliver: fn(Publication) -> Result(StoredInput, Error(AgentError)),
    contract: LocalContract,
    tools: List(Tool(services)),
    prepare: fn(String, String) ->
      Result(State(services, StoredOutput), Error(AgentError)),
  )
}

type Index(services) {
  Index(names: Set(String), registry: Registry(services))
}

/// Resolve the classifier's declared choices once at definition construction.
/// Each target receives the original typed input under its own storage codec.
/// Register the classifier and all alternatives alongside the parent.
///
/// ### Bind a typed route to its classifier <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/routed_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, type AgentBinding, agent}
/// import dream_agent/config.{type Branch, type Definition, add_route}
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
///
/// pub fn routed_stage(
///   classifier: AgentBinding(services, input, choice),
///   definition: Definition(input, choice),
///   select: fn(choice) -> Branch(services, input, output),
/// ) -> Result(Agent(services, input, output), Error(AgentError)) {
///   agent(name: "front_desk")
///   |> add_route(using: classifier, definition:, to: select)
/// }
/// ```
pub fn add_route(
  agent: Agent(services, input, middle),
  using classifier: AgentBinding(services, middle, choice),
  definition definition: Definition(middle, choice),
  to select: fn(choice) -> Branch(services, middle, output),
) -> Result(Agent(services, input, output), Error(AgentError)) {
  use choices <- try(require_choices(get_agent(classifier)))
  let routes = map(choices, create_alternative(_, select))
  let target = create_stage_target(classifier, definition)
  // The classifier retains its typed choice table and input decoder for replay.
  let routing =
    Classifier(map(routes, get_destination), fn(body, original) {
      route_choice(body, original, definition, routes)
    })
  let destination = Target(..target, routing:)
  // Save the matching decoder for each result type without converting through text.
  let child =
    Child(
      [destination],
      fn() { require_route_choices(routes) },
      fn(value) { build_argument(destination, definition.input, value) },
      fn(receipt) { parse_branch(receipt, routes) },
    )
  Ok(add_link(agent, child))
}

/// Append a child by value. Its input must accept the preceding typed result.
/// Set any parent model and its input and output adapters before adding stages.
/// Register each exact child binding and version with the managed registry.
///
/// ### Compose typed stages on an agent <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/typed_stages.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, type AgentBinding, agent}
/// import dream_agent/config.{type Definition, add_stage}
///
/// pub fn typed_stages(
///   count: AgentBinding(services, String, Int),
///   measure: Definition(String, Int),
///   describe: AgentBinding(services, Int, String),
///   report: Definition(Int, String),
/// ) -> Agent(services, String, String) {
///   agent(name: "summary")
///   |> add_stage(count, definition: measure)
///   |> add_stage(describe, definition: report)
/// }
/// ```
pub fn add_stage(
  agent: Agent(services, input, middle),
  child: AgentBinding(services, middle, output),
  definition definition: Definition(middle, output),
) -> Agent(services, input, output) {
  let target = create_stage_target(child, definition)
  // Retain this exact result codec with the local stage.
  add_link(
    agent,
    Child(
      [target],
      fn() { require_binding_choices(child) },
      fn(value) { build_argument(target, definition.input, value) },
      fn(body) { parse_output(body.body, definition.output) },
    ),
  )
}

/// Begin a pure registration builder. Starting a server is a separate step.
///
/// ### Register current and historical definitions <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{
///   type Definition, type Registry, Codec, Definition, add_agent,
///   add_historical_agent, add_provider, create_config, validate_config,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type DefinitionVersion}
/// import dream_agent/provider.{type Provider}
/// import dream_errors.{type Error}
/// import gleam/dynamic/decode
/// import gleam/json
///
/// pub fn text_definition(
///   version: DefinitionVersion,
/// ) -> Definition(String, String) {
///   let text = Codec(json.string, decode.string)
///   Definition(version, text, text)
/// }
///
/// pub fn registered(
///   active: AgentBinding(services, String, String),
///   previous: AgentBinding(services, String, String),
///   provider: Provider,
///   current version: DefinitionVersion,
///   prior historical: DefinitionVersion,
/// ) -> Result(Registry(services), Error(AgentError)) {
///   create_config()
///   |> add_provider(provider)
///   |> add_agent(active, definition: text_definition(version))
///   |> add_historical_agent(previous, definition: text_definition(historical))
///   |> validate_config
/// }
/// ```
pub fn create_config() -> Config(services) {
  Config([], False, [], [], [], [], create_secrets(), create_controls())
}

/// Start with the offline guard enabled. Add local fixtures with add_provider.
///
/// ### Start a test with live calls disabled <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/offline_test.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{type Config, add_provider, create_test_config}
/// import dream_agent/provider.{type Provider}
///
/// pub fn offline_test(fixture: Provider) -> Config(Nil) {
///   create_test_config() |> add_provider(fixture)
/// }
/// ```
pub fn create_test_config() -> Config(services) {
  create_config() |> set_offline()
}

/// Refuse live model dispatch for every provider resolved from this config.
/// This applies to registrations before and after this step. Keep the original
/// provider private. An independent provider or callback has its own effects.
///
/// ### Guard an existing configuration <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/offline_registry.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{
///   type Config, type Registry, set_offline, validate_config,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
///
/// pub fn offline_registry(
///   config: Config(services),
/// ) -> Result(Registry(services), Error(AgentError)) {
///   config |> set_offline() |> validate_config()
/// }
/// ```
pub fn set_offline(config: Config(services)) -> Config(services) {
  Config(..config, offline: True)
}

/// Supply an adapter under its own name. The builder never sends requests.
///
/// ### Register current and historical definitions <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{
///   type Definition, type Registry, Codec, Definition, add_agent,
///   add_historical_agent, add_provider, create_config, validate_config,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type DefinitionVersion}
/// import dream_agent/provider.{type Provider}
/// import dream_errors.{type Error}
/// import gleam/dynamic/decode
/// import gleam/json
///
/// pub fn text_definition(
///   version: DefinitionVersion,
/// ) -> Definition(String, String) {
///   let text = Codec(json.string, decode.string)
///   Definition(version, text, text)
/// }
///
/// pub fn registered(
///   active: AgentBinding(services, String, String),
///   previous: AgentBinding(services, String, String),
///   provider: Provider,
///   current version: DefinitionVersion,
///   prior historical: DefinitionVersion,
/// ) -> Result(Registry(services), Error(AgentError)) {
///   create_config()
///   |> add_provider(provider)
///   |> add_agent(active, definition: text_definition(version))
///   |> add_historical_agent(previous, definition: text_definition(historical))
///   |> validate_config
/// }
/// ```
pub fn add_provider(
  config: Config(services),
  provider: Provider,
) -> Config(services) {
  Config(
    ..config,
    providers: [provider, ..config.providers],
    secrets: add_header_secrets(config.secrets, provider),
  )
}

/// Select an active agent. The binding fixes service, input and output types.
///
/// ### Register current and historical definitions <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{
///   type Definition, type Registry, Codec, Definition, add_agent,
///   add_historical_agent, add_provider, create_config, validate_config,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type DefinitionVersion}
/// import dream_agent/provider.{type Provider}
/// import dream_errors.{type Error}
/// import gleam/dynamic/decode
/// import gleam/json
///
/// pub fn text_definition(
///   version: DefinitionVersion,
/// ) -> Definition(String, String) {
///   let text = Codec(json.string, decode.string)
///   Definition(version, text, text)
/// }
///
/// pub fn registered(
///   active: AgentBinding(services, String, String),
///   previous: AgentBinding(services, String, String),
///   provider: Provider,
///   current version: DefinitionVersion,
///   prior historical: DefinitionVersion,
/// ) -> Result(Registry(services), Error(AgentError)) {
///   create_config()
///   |> add_provider(provider)
///   |> add_agent(active, definition: text_definition(version))
///   |> add_historical_agent(previous, definition: text_definition(historical))
///   |> validate_config
/// }
/// ```
pub fn add_agent(
  config: Config(services),
  binding: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
) -> Config(services) {
  add_registration(config, create_registration(binding, definition:))
}

/// Retain the exact version for recovery without adding a new subscription.
///
/// ### Register current and historical definitions <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{
///   type Definition, type Registry, Codec, Definition, add_agent,
///   add_historical_agent, add_provider, create_config, validate_config,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type DefinitionVersion}
/// import dream_agent/provider.{type Provider}
/// import dream_errors.{type Error}
/// import gleam/dynamic/decode
/// import gleam/json
///
/// pub fn text_definition(
///   version: DefinitionVersion,
/// ) -> Definition(String, String) {
///   let text = Codec(json.string, decode.string)
///   Definition(version, text, text)
/// }
///
/// pub fn registered(
///   active: AgentBinding(services, String, String),
///   previous: AgentBinding(services, String, String),
///   provider: Provider,
///   current version: DefinitionVersion,
///   prior historical: DefinitionVersion,
/// ) -> Result(Registry(services), Error(AgentError)) {
///   create_config()
///   |> add_provider(provider)
///   |> add_agent(active, definition: text_definition(version))
///   |> add_historical_agent(previous, definition: text_definition(historical))
///   |> validate_config
/// }
/// ```
pub fn add_historical_agent(
  config: Config(services),
  binding: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
) -> Config(services) {
  let candidate = create_candidate(binding, definition, Historical)
  Config(..config, candidates: [candidate, ..config.candidates])
}

/// Bind an active agent to its typed storage definition before composing a tree.
///
/// ### Register a lead and its children <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/register_tree.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{
///   type Config, type Definition, add_child, add_registration, create_registration,
/// }
///
/// pub fn register_tree(
///   config: Config(services),
///   lead: AgentBinding(services, String, String),
///   text: Definition(String, String),
///   helper: AgentBinding(services, Int, Int),
///   numbers: Definition(Int, Int),
/// ) -> Config(services) {
///   let child = create_registration(helper, definition: numbers)
///   let tree = create_registration(lead, definition: text) |> add_child(child)
///   add_registration(config, tree)
/// }
/// ```
pub fn create_registration(
  binding: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
) -> Registration(services) {
  Registration(create_candidate(binding, definition, Active), [])
}

/// Include a child and all its descendants. No work is dispatched here.
///
/// ### Register a lead and its children <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/register_tree.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{
///   type Config, type Definition, add_child, add_registration, create_registration,
/// }
///
/// pub fn register_tree(
///   config: Config(services),
///   lead: AgentBinding(services, String, String),
///   text: Definition(String, String),
///   helper: AgentBinding(services, Int, Int),
///   numbers: Definition(Int, Int),
/// ) -> Config(services) {
///   let child = create_registration(helper, definition: numbers)
///   let tree = create_registration(lead, definition: text) |> add_child(child)
///   add_registration(config, tree)
/// }
/// ```
pub fn add_child(
  parent: Registration(services),
  child: Registration(services),
) -> Registration(services) {
  Registration(..parent, children: [child, ..parent.children])
}

/// Add the whole tree for validation alongside every other registration.
///
/// ### Register a lead and its children <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/register_tree.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{
///   type Config, type Definition, add_child, add_registration, create_registration,
/// }
///
/// pub fn register_tree(
///   config: Config(services),
///   lead: AgentBinding(services, String, String),
///   text: Definition(String, String),
///   helper: AgentBinding(services, Int, Int),
///   numbers: Definition(Int, Int),
/// ) -> Config(services) {
///   let child = create_registration(helper, definition: numbers)
///   let tree = create_registration(lead, definition: text) |> add_child(child)
///   add_registration(config, tree)
/// }
/// ```
pub fn add_registration(
  config: Config(services),
  tree: Registration(services),
) -> Config(services) {
  Config(..config, candidates: walk_registrations([tree], config.candidates))
}

/// Keep a local definition for exact comparison with the active registry.
@internal
pub fn create_team(
  name: String,
  lead: Agent(services, input, output),
) -> Team(services) {
  Team(name, create_contract(lead, Nil), [])
}

/// Add one heterogeneous member under the same service type as its lead.
@internal
pub fn add_team_member(
  team: Team(services),
  member: Agent(services, input, output),
) -> Team(services) {
  Team(..team, members: [create_contract(member, Nil), ..team.members])
}

/// Register a team assembled from concrete agent definitions.
/// Register the same values with their managed bindings and codecs.
///
/// ### Activate registered teams <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/activate_team.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{
///   type Config, type Pin, type Registry, type TeamPlan, add_team, get_teams,
///   validate_config,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/team.{type Team}
/// import dream_errors.{type Error}
///
/// pub fn activate_team(
///   config: Config(services),
///   team: Team(services),
/// ) -> Result(Registry(services), Error(AgentError)) {
///   config |> add_team(team) |> validate_config
/// }
///
/// pub fn for_lead(lead: Pin, registry: Registry(services)) -> List(TeamPlan) {
///   get_teams(lead, registry)
/// }
/// ```
pub fn add_team(
  config: Config(services),
  team: Team(services),
) -> Config(services) {
  Config(..config, teams: [team, ..config.teams])
}

/// Look up optional teams at the exact lead version for new work.
/// No match leaves a standalone agent independent of team machinery.
///
/// ### Activate registered teams <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/activate_team.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{
///   type Config, type Pin, type Registry, type TeamPlan, add_team, get_teams,
///   validate_config,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/team.{type Team}
/// import dream_errors.{type Error}
///
/// pub fn activate_team(
///   config: Config(services),
///   team: Team(services),
/// ) -> Result(Registry(services), Error(AgentError)) {
///   config |> add_team(team) |> validate_config
/// }
///
/// pub fn for_lead(lead: Pin, registry: Registry(services)) -> List(TeamPlan) {
///   get_teams(lead, registry)
/// }
/// ```
pub fn get_teams(lead: Pin, registry: Registry(services)) -> List(TeamPlan) {
  case get(registry.teams, lead) {
    Ok(teams) -> teams
    Error(Nil) -> []
  }
}

/// Validate all registrations before handing a registry to a dispatcher.
/// Registration order never resolves ambiguous names or versions.
///
/// ### Register current and historical definitions <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{
///   type Definition, type Registry, Codec, Definition, add_agent,
///   add_historical_agent, add_provider, create_config, validate_config,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type DefinitionVersion}
/// import dream_agent/provider.{type Provider}
/// import dream_errors.{type Error}
/// import gleam/dynamic/decode
/// import gleam/json
///
/// pub fn text_definition(
///   version: DefinitionVersion,
/// ) -> Definition(String, String) {
///   let text = Codec(json.string, decode.string)
///   Definition(version, text, text)
/// }
///
/// pub fn registered(
///   active: AgentBinding(services, String, String),
///   previous: AgentBinding(services, String, String),
///   provider: Provider,
///   current version: DefinitionVersion,
///   prior historical: DefinitionVersion,
/// ) -> Result(Registry(services), Error(AgentError)) {
///   create_config()
///   |> add_provider(provider)
///   |> add_agent(active, definition: text_definition(version))
///   |> add_historical_agent(previous, definition: text_definition(historical))
///   |> validate_config
/// }
/// ```
pub fn validate_config(
  config: Config(services),
) -> Result(Registry(services), Error(AgentError)) {
  use schedules <- try(all(reverse(config.schedules)))
  use reviews <- try(try_fold(config.reviews, new(), add_check))
  use providers <- try(try_fold(get_providers(config), new(), add_adapter))
  let index =
    Index(
      set.new(),
      Registry(
        providers,
        new(),
        reviews,
        new(),
        new(),
        schedules,
        new(),
        config.secrets,
        config.defaults,
      ),
    )
  use complete <- try(try_fold(reverse(config.candidates), index, add_entry))
  use registry <- try(try_fold(
    config.candidates,
    complete.registry,
    require_targets,
  ))
  build_teams(config, registry)
}

/// Register a timed message without invoking application code.
///
/// ### Register daily messages <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/daily_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{type Config, add_schedule, create_config}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/schedule.{
///   daily_at, every_organization, one_organization, schedule,
/// }
/// import dream_agent/topic.{type Topic}
/// import dream_errors.{type Error}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn build_digest(
///   channel: Topic(message),
///   digest: fn(Timestamp) -> message,
///   load: fn(services) -> Result(List(String), Error(AgentError)),
///   tenant: String,
/// ) -> Config(services) {
///   let daily =
///     schedule(
///       name: "digest",
///       to: channel,
///       message: digest,
///       for: every_organization(load),
///     )
///     |> daily_at(hour: 8, minute: 0)
///   let local =
///     schedule(
///       name: "evening",
///       to: channel,
///       message: digest,
///       for: one_organization(tenant),
///     )
///     |> daily_at(hour: 21, minute: 0)
///   create_config() |> add_schedule(daily) |> add_schedule(local)
/// }
/// ```
pub fn add_schedule(
  config: Config(services),
  schedule: Schedule(services, message),
) -> Config(services) {
  Config(..config, schedules: [validate_schedule(schedule), ..config.schedules])
}

/// Read scheduled jobs in declaration order for the trusted dispatcher.
///
/// ### Inspect registered schedules <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_schedules.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{type Config, get_schedules, validate_config}
/// import gleam/list.{map}
/// import gleam/result
///
/// pub fn get_names(config: Config(services)) {
///   use registry <- result.map(validate_config(config))
///   map(get_schedules(registry), fn(plan) { plan.name })
/// }
/// ```
pub fn get_schedules(
  registry: Registry(services),
) -> List(SchedulePlan(services)) {
  registry.schedules
}

/// Select the version for new work by the current stable reference.
///
/// ### Look up an active version <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/current_pin.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef}
/// import dream_agent/config.{type Registry, find_active_pin}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type DefinitionVersion}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn current_pin(
///   reference: AgentRef,
///   registry: Registry(services),
/// ) -> Result(DefinitionVersion, Error(AgentError)) {
///   use pin <- try(find_active_pin(reference, registry))
///   Ok(pin.version)
/// }
/// ```
pub fn find_active_pin(
  agent: AgentRef,
  registry: Registry(services),
) -> Result(Pin, Error(AgentError)) {
  case get(registry.active, agent) {
    Ok(pin) -> Ok(pin)
    Error(Nil) -> Error(create_error(UnknownAgent(agent)))
  }
}

/// Find each active registration once. These pins identify candidates only.
/// Authorize delivery in the current scope and persist the decision atomically.
///
/// ### Prepare input for a registered subscriber <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_delivery.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding, add_subscription}
/// import dream_agent/config.{
///   type Pin, type Registry, type StoredInput, find_subscribers,
///   serialize_delivery,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/topic.{type Publication, type Topic, NamedSource}
/// import dream_errors.{type Error}
///
/// pub fn listen(
///   binding: AgentBinding(services, input, output),
///   channel: Topic(input),
/// ) -> AgentBinding(services, input, output) {
///   add_subscription(binding, to: channel)
/// }
///
/// pub fn recipients(
///   message: Publication,
///   registry: Registry(services),
/// ) -> List(Pin) {
///   find_subscribers(NamedSource(message.name, message.version), registry)
/// }
///
/// pub fn prepare_delivery(
///   message: Publication,
///   pin: Pin,
///   registry: Registry(services),
/// ) -> Result(StoredInput, Error(AgentError)) {
///   serialize_delivery(message, to: pin, using: registry)
/// }
/// ```
pub fn find_subscribers(
  source: MessageSource,
  registry: Registry(services),
) -> List(Pin) {
  case get(registry.subscribers, source) {
    Ok(pins) -> reverse(pins)
    Error(Nil) -> []
  }
}

/// Recheck the live pin before invoking the registered subscription codec.
/// This prepares private input without starting or authorizing a run.
///
/// ### Prepare input for a registered subscriber <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_delivery.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding, add_subscription}
/// import dream_agent/config.{
///   type Pin, type Registry, type StoredInput, find_subscribers,
///   serialize_delivery,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/topic.{type Publication, type Topic, NamedSource}
/// import dream_errors.{type Error}
///
/// pub fn listen(
///   binding: AgentBinding(services, input, output),
///   channel: Topic(input),
/// ) -> AgentBinding(services, input, output) {
///   add_subscription(binding, to: channel)
/// }
///
/// pub fn recipients(
///   message: Publication,
///   registry: Registry(services),
/// ) -> List(Pin) {
///   find_subscribers(NamedSource(message.name, message.version), registry)
/// }
///
/// pub fn prepare_delivery(
///   message: Publication,
///   pin: Pin,
///   registry: Registry(services),
/// ) -> Result(StoredInput, Error(AgentError)) {
///   serialize_delivery(message, to: pin, using: registry)
/// }
/// ```
pub fn serialize_delivery(
  publication: Publication,
  to pin: Pin,
  using registry: Registry(services),
) -> Result(StoredInput, Error(AgentError)) {
  use current <- try(find_active_pin(pin.agent, registry))
  case current == pin {
    False -> Error(create_error(DefinitionUnavailable))
    True -> {
      use entry <- try(find_entry(pin, registry))
      entry.deliver(publication)
    }
  }
}

/// Prepare an authorized completion under the original producer definition.
/// Check the exact active subscriber before invoking either codec.
///
/// ### Deliver a pinned completion to a typed listener <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/completion_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{
///   type Branch, type Registry, type StoredInput, type StoredOutput,
///   serialize_completion,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
///
/// pub fn prepare_completion(
///   output: StoredOutput,
///   source: Branch(services, input, result),
///   target: Branch(services, result, final),
///   registry: Registry(services),
/// ) -> Result(StoredInput, Error(AgentError)) {
///   serialize_completion(output, from: source, to: target, using: registry)
/// }
/// ```
pub fn serialize_completion(
  output: StoredOutput,
  from source: Branch(services, input, result),
  to target: Branch(services, result, final),
  using registry: Registry(services),
) -> Result(StoredInput, Error(AgentError)) {
  let pin = Pin(get_agent_ref(target.agent), target.definition.version)
  use Nil <- try(require_subscription(output.pin, pin, registry))
  use Nil <- try(require_definition(
    pin,
    registry,
    of: target.agent,
    definition: target.definition,
  ))
  use Nil <- try(require_definition(
    output.pin,
    registry,
    of: source.agent,
    definition: source.definition,
  ))
  use value <- try(deserialize_output(
    output,
    source.agent,
    definition: source.definition,
  ))
  Ok(serialize_input(value, target.agent, definition: target.definition))
}

/// Resolve a provider from the model selected by the trusted definition.
///
/// ### Resolve an adapter for a selected model <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_provider.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{type Registry, find_provider}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/provider.{type Model, get_name}
/// import dream_errors.{type Error}
/// import gleam/result.{map}
///
/// pub fn registered_provider(
///   model: Model,
///   registry: Registry(services),
/// ) -> Result(String, Error(AgentError)) {
///   find_provider(model, registry) |> map(get_name)
/// }
/// ```
pub fn find_provider(
  model: Model,
  registry: Registry(services),
) -> Result(Provider, Error(AgentError)) {
  case get(registry.providers, model.provider) {
    Ok(adapter) -> Ok(adapter)
    Error(Nil) -> Error(create_error(UnknownProvider(model.provider)))
  }
}

/// Resolve the tools belonging to this exact version. Check permissions separately.
///
/// ### Look up the original tools <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/pinned_tools.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{type Pin, type Registry, find_tools}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/tool.{type Tool}
/// import dream_errors.{type Error}
///
/// pub fn pinned_tools(
///   pin: Pin,
///   registry: Registry(services),
/// ) -> Result(List(Tool(services)), Error(AgentError)) {
///   find_tools(pin, registry)
/// }
/// ```
pub fn find_tools(
  pin: Pin,
  registry: Registry(services),
) -> Result(List(Tool(services)), Error(AgentError)) {
  use entry <- try(find_entry(pin, registry))
  Ok(entry.tools)
}

/// Select authority from the pinned registration, never from request data.
@internal
pub fn find_sponsor_loader(
  pin: Pin,
  registry: Registry(services),
) -> Result(Option(SponsorLoader(services)), Error(AgentError)) {
  use entry <- try(find_entry(pin, registry))
  Ok(entry.sponsors)
}

/// Store the typed input separately from the agent's model-facing description.
/// Use the trusted registration selected for the run.
///
/// ### Encode a typed private input <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/persist_text.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition, type StoredInput, serialize_input}
///
/// pub fn persist_text(
///   value: String,
///   binding: AgentBinding(services, String, String),
///   definition: Definition(String, String),
/// ) -> StoredInput {
///   serialize_input(value, binding, definition:)
/// }
/// ```
pub fn serialize_input(
  value: input,
  binding: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
) -> StoredInput {
  StoredInput(
    Pin(get_agent_ref(binding), definition.version),
    to_string(definition.input.encode(value)),
  )
}

/// Decode with the exact registered version before constructing the initial
/// local turn. No user-supplied agent, adapter or formatter runs on lookup.
/// Replay committed steps separately before considering any new effect.
/// Retain historical route dependencies and their codecs in this registry.
/// Only active registrations participate in delivery of new messages.
///
/// ### Restore a turn under its original registration <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recover_turn.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{
///   type Registry, type StoredInput, type StoredOutput, restore_state,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/turn.{type State}
/// import dream_errors.{type Error}
///
/// pub fn recover_turn(
///   input: StoredInput,
///   registry: Registry(services),
///   reference reference: String,
/// ) -> Result(State(services, StoredOutput), Error(AgentError)) {
///   restore_state(input, registry, reference:)
/// }
/// ```
pub fn restore_state(
  input: StoredInput,
  registry: Registry(services),
  reference reference: String,
) -> Result(State(services, StoredOutput), Error(AgentError)) {
  use entry <- try(find_entry(input.pin, registry))
  entry.prepare(input.body, reference)
}

/// Decode a stored result only with its matching trusted binding and version.
///
/// ### Read a typed private output <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/read_text.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{
///   type Definition, type StoredOutput, deserialize_output,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
///
/// pub fn read_text(
///   value: StoredOutput,
///   binding: AgentBinding(services, String, String),
///   definition: Definition(String, String),
/// ) -> Result(String, Error(AgentError)) {
///   deserialize_output(value, binding, definition:)
/// }
/// ```
pub fn deserialize_output(
  value: StoredOutput,
  binding: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
) -> Result(output, Error(AgentError)) {
  case value.pin == Pin(get_agent_ref(binding), definition.version) {
    False -> Error(create_error(DefinitionUnavailable))
    True -> parse_output(value.body, definition.output)
  }
}

/// Name sensitive text in this scope. Register rotated credentials before
/// processing their outputs. Provider secret headers are registered on add.
///
/// ### Register private text in one scope <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/protected_registry.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{
///   type Registry, add_provider, add_secret_text, create_config, get_secrets,
///   validate_config,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/protection.{remove_secrets}
/// import dream_agent/provider.{type Provider}
/// import dream_errors.{type Error}
///
/// pub fn protected_registry(
///   provider: Provider,
///   token: String,
/// ) -> Result(Registry(services), Error(AgentError)) {
///   create_config()
///   |> add_secret_text(token)
///   |> add_provider(provider)
///   |> validate_config
/// }
///
/// pub fn protected_text(text: String, registry: Registry(services)) -> String {
///   remove_secrets(text, get_secrets(registry))
/// }
/// ```
pub fn add_secret_text(
  config: Config(services),
  value: String,
) -> Config(services) {
  Config(..config, secrets: add_text(config.secrets, value))
}

/// Obtain the opaque filter for this scope. Use it before writing any
/// journal, event, error or recording text, including failed operations.
///
/// ### Register private text in one scope <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/protected_registry.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{
///   type Registry, add_provider, add_secret_text, create_config, get_secrets,
///   validate_config,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/protection.{remove_secrets}
/// import dream_agent/provider.{type Provider}
/// import dream_errors.{type Error}
///
/// pub fn protected_registry(
///   provider: Provider,
///   token: String,
/// ) -> Result(Registry(services), Error(AgentError)) {
///   create_config()
///   |> add_secret_text(token)
///   |> add_provider(provider)
///   |> validate_config
/// }
///
/// pub fn protected_text(text: String, registry: Registry(services)) -> String {
///   remove_secrets(text, get_secrets(registry))
/// }
/// ```
pub fn get_secrets(registry: Registry(services)) -> Secrets {
  registry.secrets
}

/// Check a numeric message allowance. Use NoPublications or NoDeliveries to block.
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
pub fn create_message_count(
  count: Int,
) -> Result(MessageCount, Error(AgentError)) {
  case validate_message_count(count) {
    Some(value) -> Ok(value)
    None -> Error(create_error(ConfigInvalid(InvalidMessageCount(count))))
  }
}

/// Check the positive depth of a tree that allows descendants. Use RootOnly
/// to prohibit descendants.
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
pub fn create_positive_depth(
  levels: Int,
) -> Result(PositiveDepth, Error(AgentError)) {
  case validate_depth(levels) {
    Some(depth) -> Ok(depth)
    None -> Error(create_error(ConfigInvalid(InvalidTreeDepth(levels))))
  }
}

/// Validate tree capacity before registration or storage. Zero cannot admit
/// even the lead on resume. Omit the override to inherit a capacity.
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
pub fn create_agent_capacity(
  slots: Int,
) -> Result(AgentCapacity, Error(AgentError)) {
  case validate_capacity(slots) {
    Some(capacity) -> Ok(capacity)
    None -> Error(create_error(ConfigInvalid(InvalidAgentCapacity(slots))))
  }
}

/// Begin an application or run selection without overriding any field.
///
/// ### Resolve a managed run before admission <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/managed_controls.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{
///   create_config, create_controls, require_controls, set_budget, set_defaults,
///   set_limits, validate_config,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/limit.{
///   type Budget, type InheritedBudget, type Limits, type ResolvedControls,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn managed_controls(
///   tree: Budget,
///   defaults defaults: Limits,
///   overrides run: Limits,
///   inherited inherited: List(InheritedBudget(identity)),
/// ) -> Result(ResolvedControls(identity), Error(AgentError)) {
///   let settings = create_controls() |> set_limits(defaults) |> set_budget(tree)
///   use registry <- try(
///     create_config() |> set_defaults(settings) |> validate_config,
///   )
///   create_controls() |> set_limits(run) |> require_controls(registry, inherited:)
/// }
/// ```
pub fn create_controls() -> Controls {
  Controls(create_limits(), None)
}

/// Supply the partial shape for this selection.
///
/// ### Resolve a managed run before admission <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/managed_controls.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{
///   create_config, create_controls, require_controls, set_budget, set_defaults,
///   set_limits, validate_config,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/limit.{
///   type Budget, type InheritedBudget, type Limits, type ResolvedControls,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn managed_controls(
///   tree: Budget,
///   defaults defaults: Limits,
///   overrides run: Limits,
///   inherited inherited: List(InheritedBudget(identity)),
/// ) -> Result(ResolvedControls(identity), Error(AgentError)) {
///   let settings = create_controls() |> set_limits(defaults) |> set_budget(tree)
///   use registry <- try(
///     create_config() |> set_defaults(settings) |> validate_config,
///   )
///   create_controls() |> set_limits(run) |> require_controls(registry, inherited:)
/// }
/// ```
pub fn set_limits(controls: Controls, limits: Limits) -> Controls {
  Controls(..controls, limits: limits)
}

/// Supply a complete tree budget. Organization and helper scopes are separate.
///
/// ### Resolve a managed run before admission <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/managed_controls.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{
///   create_config, create_controls, require_controls, set_budget, set_defaults,
///   set_limits, validate_config,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/limit.{
///   type Budget, type InheritedBudget, type Limits, type ResolvedControls,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn managed_controls(
///   tree: Budget,
///   defaults defaults: Limits,
///   overrides run: Limits,
///   inherited inherited: List(InheritedBudget(identity)),
/// ) -> Result(ResolvedControls(identity), Error(AgentError)) {
///   let settings = create_controls() |> set_limits(defaults) |> set_budget(tree)
///   use registry <- try(
///     create_config() |> set_defaults(settings) |> validate_config,
///   )
///   create_controls() |> set_limits(run) |> require_controls(registry, inherited:)
/// }
/// ```
pub fn set_budget(controls: Controls, budget: Budget) -> Controls {
  Controls(..controls, budget: Some(budget))
}

/// Select application defaults for this registry only.
///
/// ### Resolve a managed run before admission <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/managed_controls.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{
///   create_config, create_controls, require_controls, set_budget, set_defaults,
///   set_limits, validate_config,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/limit.{
///   type Budget, type InheritedBudget, type Limits, type ResolvedControls,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn managed_controls(
///   tree: Budget,
///   defaults defaults: Limits,
///   overrides run: Limits,
///   inherited inherited: List(InheritedBudget(identity)),
/// ) -> Result(ResolvedControls(identity), Error(AgentError)) {
///   let settings = create_controls() |> set_limits(defaults) |> set_budget(tree)
///   use registry <- try(
///     create_config() |> set_defaults(settings) |> validate_config,
///   )
///   create_controls() |> set_limits(run) |> require_controls(registry, inherited:)
/// }
/// ```
pub fn set_defaults(
  config: Config(services),
  defaults: Controls,
) -> Config(services) {
  Config(..config, defaults: defaults)
}

/// Resolve settings before making a model call. A run budget takes the
/// place of the application tree budget. Include every applicable external
/// and helper budget for this operation, preserving its identity and mode.
///
/// ### Resolve a managed run before admission <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/managed_controls.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{
///   create_config, create_controls, require_controls, set_budget, set_defaults,
///   set_limits, validate_config,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/limit.{
///   type Budget, type InheritedBudget, type Limits, type ResolvedControls,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn managed_controls(
///   tree: Budget,
///   defaults defaults: Limits,
///   overrides run: Limits,
///   inherited inherited: List(InheritedBudget(identity)),
/// ) -> Result(ResolvedControls(identity), Error(AgentError)) {
///   let settings = create_controls() |> set_limits(defaults) |> set_budget(tree)
///   use registry <- try(
///     create_config() |> set_defaults(settings) |> validate_config,
///   )
///   create_controls() |> set_limits(run) |> require_controls(registry, inherited:)
/// }
/// ```
pub fn require_controls(
  run: Controls,
  registry: Registry(services),
  inherited inherited: List(InheritedBudget(identity)),
) -> Result(ResolvedControls(identity), Error(AgentError)) {
  let defaults = registry.defaults
  case or(run.budget, defaults.budget) {
    None -> Error(create_error(BudgetNotSet))
    Some(tree) ->
      Ok(ResolvedControls(
        apply_limits(run.limits, defaults.limits),
        tree,
        inherited,
      ))
  }
}

// Children and candidates are both accumulated in reverse insertion order.
// Put children ahead of pending siblings in the order the harness added them.
/// Add the exact version of a trusted review policy. Duplicate registrations
/// fail configuration validation.
///
/// ### Register a policy and check its current version <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_policy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type ReviewPolicyRef}
/// import dream_agent/config.{
///   type Config, type Registry, add_review_policy, run_review_policy,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/review.{
///   type AuthorityVersion, type ReviewCheck, type ReviewContext,
///   create_review_policy,
/// }
/// import dream_errors.{type Error}
///
/// pub fn register(
///   config: Config(services),
///   reference: ReviewPolicyRef,
///   check: fn(ReviewContext, services) -> Result(ReviewCheck, Error(AgentError)),
/// ) -> Config(services) {
///   config |> add_review_policy(create_review_policy(reference, check:))
/// }
///
/// pub fn evaluate(
///   registry: Registry(services),
///   requirement: ReviewPolicyRef,
///   context: ReviewContext,
///   current: AuthorityVersion,
///   services: services,
/// ) -> Result(ReviewCheck, Error(AgentError)) {
///   run_review_policy(
///     requirement,
///     context,
///     current:,
///     using: registry,
///     with: services,
///   )
/// }
/// ```
pub fn add_review_policy(
  config: Config(services),
  policy: ReviewPolicy(services),
) -> Config(services) {
  Config(..config, reviews: [policy, ..config.reviews])
}

/// Resolve the requirement from the rule and check the authority version
/// while holding the same scope through commit. Never accept a policy or
/// authority version supplied by an incoming answer.
///
/// ### Register a policy and check its current version <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_policy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type ReviewPolicyRef}
/// import dream_agent/config.{
///   type Config, type Registry, add_review_policy, run_review_policy,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/review.{
///   type AuthorityVersion, type ReviewCheck, type ReviewContext,
///   create_review_policy,
/// }
/// import dream_errors.{type Error}
///
/// pub fn register(
///   config: Config(services),
///   reference: ReviewPolicyRef,
///   check: fn(ReviewContext, services) -> Result(ReviewCheck, Error(AgentError)),
/// ) -> Config(services) {
///   config |> add_review_policy(create_review_policy(reference, check:))
/// }
///
/// pub fn evaluate(
///   registry: Registry(services),
///   requirement: ReviewPolicyRef,
///   context: ReviewContext,
///   current: AuthorityVersion,
///   services: services,
/// ) -> Result(ReviewCheck, Error(AgentError)) {
///   run_review_policy(
///     requirement,
///     context,
///     current:,
///     using: registry,
///     with: services,
///   )
/// }
/// ```
pub fn run_review_policy(
  reference: ReviewPolicyRef,
  context: ReviewContext,
  current current: AuthorityVersion,
  using registry: Registry(services),
  with services: services,
) -> Result(ReviewCheck, Error(AgentError)) {
  case get(registry.reviews, reference) {
    Error(Nil) -> Error(create_error(DefinitionUnavailable))
    Ok(policy) -> apply_policy(policy, context, current, services)
  }
}

fn walk_registrations(
  pending: List(Registration(services)),
  candidates: List(Candidate(services)),
) -> List(Candidate(services)) {
  case pending {
    [] -> candidates
    [node, ..rest] ->
      walk_registrations(fold(node.children, rest, prepend), [
        node.candidate,
        ..candidates
      ])
  }
}

fn create_candidate(
  binding: AgentBinding(services, input, output),
  definition: Definition(input, output),
  selection: Selection,
) -> Candidate(services) {
  Candidate(
    selection,
    create_contract(get_agent(binding), Nil),
    Pin(get_agent_ref(binding), definition.version),
    get_agent_name(get_agent(binding)),
    validate_execution(get_agent(binding)),
    flatten(get_targets(get_path(get_agent(binding)))),
    create_entry(binding, definition),
  )
}

fn create_entry(
  binding: AgentBinding(services, input, output),
  definition: Definition(input, output),
) -> Entry(services) {
  // The registry stores the heterogeneous binding and its codecs.
  let sources = map(get_subscriptions(binding), get_source)
  let codecs = filter_map(sources, find_named_codec)
  Entry(
    map(sources, get_message_source),
    get_sponsor_loader(get_agent(binding)),
    fn(publication) {
      serialize_message(publication, codecs, binding, definition)
    },
    create_contract(binding, definition),
    get_tools(get_agent(binding)),
    fn(body, reference) { restore_turn(body, reference, binding, definition) },
  )
}

fn restore_turn(
  body: String,
  reference: String,
  binding: AgentBinding(services, input, output),
  definition: Definition(input, output),
) -> Result(State(services, StoredOutput), Error(AgentError)) {
  use value <- try(parse_input(body, definition.input))
  // The turn stores the output conversion until a typed result exists.
  Ok(
    create_registered_state(
      get_agent(binding),
      parent: create_contract(binding, definition),
      input: value,
      reference: reference,
      transform: fn(result) { serialize_output(result, binding, definition) },
    ),
  )
}

fn serialize_output(
  result: output,
  binding: AgentBinding(services, input, output),
  definition: Definition(input, output),
) -> StoredOutput {
  StoredOutput(
    Pin(get_agent_ref(binding), definition.version),
    to_string(definition.output.encode(result)),
  )
}

fn get_providers(config: Config(services)) -> List(Provider) {
  let registered = reverse(config.providers)
  case config.offline {
    True -> map(registered, provider.set_offline)
    False -> registered
  }
}

fn add_check(
  checks: Dict(ReviewPolicyRef, ReviewPolicy(services)),
  policy: ReviewPolicy(services),
) -> Result(Dict(ReviewPolicyRef, ReviewPolicy(services)), Error(AgentError)) {
  let reference = get_reference(policy)
  case has_key(checks, reference) {
    True -> Error(create_error(ConfigInvalid(DuplicateReviewPolicy(reference))))
    False -> Ok(insert(checks, reference, policy))
  }
}

fn add_adapter(
  providers: Dict(String, Provider),
  provider: Provider,
) -> Result(Dict(String, Provider), Error(AgentError)) {
  let name = get_name(provider)
  case has_key(providers, name) {
    True -> Error(create_error(ConfigInvalid(DuplicateProvider(name))))
    False -> Ok(insert(providers, name, provider))
  }
}

fn build_teams(
  config: Config(services),
  registry: Registry(services),
) -> Result(Registry(services), Error(AgentError)) {
  case config.teams {
    [] -> Ok(registry)
    teams -> build_team_index(teams, config.candidates, registry)
  }
}

fn build_team_index(
  teams: List(Team(services)),
  candidates: List(Candidate(services)),
  registry: Registry(services),
) -> Result(Registry(services), Error(AgentError)) {
  let values = fold(candidates, new(), add_value)
  use complete <- try(try_fold(teams, TeamIndex(values, registry), add_plan))
  Ok(complete.registry)
}

fn add_value(
  values: Dict(LocalContract, Pin),
  candidate: Candidate(services),
) -> Dict(LocalContract, Pin) {
  case candidate.selection {
    Active -> insert(values, candidate.value, candidate.pin)
    Historical -> values
  }
}

fn add_plan(
  index: TeamIndex(services),
  team: Team(services),
) -> Result(TeamIndex(services), Error(AgentError)) {
  let TeamIndex(values, registry) = index
  use lead <- try(find_participant(team.lead, values))
  use members <- try(
    try_map(reverse(team.members), find_participant(_, values)),
  )
  let plans = [TeamPlan(team.name, lead, members), ..get_teams(lead, registry)]
  Ok(TeamIndex(
    values,
    Registry(..registry, teams: insert(registry.teams, lead, plans)),
  ))
}

fn find_participant(
  value: LocalContract,
  values: Dict(LocalContract, Pin),
) -> Result(Pin, Error(AgentError)) {
  get(values, value) |> map_error(missing_definition)
}

fn add_entry(
  index: Index(services),
  candidate: Candidate(services),
) -> Result(Index(services), Error(AgentError)) {
  use model <- try(candidate.model)
  use Nil <- try(require_provider(model, index.registry))
  use checked <- try(add_selection(index, candidate, candidate.name))
  let registry = checked.registry
  case has_key(registry.definitions, candidate.pin) {
    True -> Error(create_error(AmbiguousAgent(candidate.pin.agent)))
    False ->
      Ok(
        Index(
          ..checked,
          registry: Registry(
            ..registry,
            definitions: insert(
              registry.definitions,
              candidate.pin,
              candidate.entry,
            ),
          ),
        ),
      )
  }
}

fn add_selection(
  index: Index(services),
  candidate: Candidate(services),
  name: String,
) -> Result(Index(services), Error(AgentError)) {
  case candidate.selection {
    Historical -> Ok(index)
    Active ->
      add_active(index, candidate.pin, name, candidate.entry.subscriptions)
  }
}

fn add_active(
  index: Index(services),
  pin: Pin,
  name: String,
  subscriptions: List(MessageSource),
) -> Result(Index(services), Error(AgentError)) {
  case has_key(index.registry.active, pin.agent), contains(index.names, name) {
    True, _ -> Error(create_error(AmbiguousAgent(pin.agent)))
    _, True -> Error(create_error(ConfigInvalid(DuplicateAgentName(name))))
    False, False ->
      Ok(Index(
        set.insert(index.names, name),
        Registry(
          ..index.registry,
          active: insert(index.registry.active, pin.agent, pin),
          subscribers: fold(
            unique(subscriptions),
            index.registry.subscribers,
            fn(routes, source) { add_subscriber(routes, source, pin) },
          ),
        ),
      ))
  }
}

// Only the opaque registry knows whether the exact pin is still installed.
// Execution checks it before invoking the trusted typed result decoder.
@internal
pub fn require_definition(
  pin: Pin,
  registry: Registry(services),
  of binding: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
) -> Result(Nil, Error(AgentError)) {
  require_contract(pin, registry, create_contract(binding, definition))
}

/// Compare the local binding and both codecs under the registered pin.
@internal
pub fn require_contract(
  pin: Pin,
  registry: Registry(services),
  contract: LocalContract,
) -> Result(Nil, Error(AgentError)) {
  use registered <- try(find_entry(pin, registry))
  case registered.contract == contract {
    True -> Ok(Nil)
    False -> Error(create_error(DefinitionUnavailable))
  }
}

/// Keep the exact typed codecs on each registered stage.
@internal
pub fn create_stage_target(
  child: AgentBinding(services, input, output),
  definition: Definition(input, output),
) -> Target {
  Target(
    get_structure(get_agent(child)),
    get_agent_ref(child),
    definition.version,
    create_contract(child, definition),
    Fixed,
  )
}

/// Decode a body under the exact codec already retained at registration.
@internal
pub fn parse_output(
  body: String,
  codec: Codec(output),
) -> Result(output, Error(AgentError)) {
  parse(body, codec.decode) |> map_error(output_failure_to_error)
}

fn build_argument(
  target: Target,
  codec: Codec(input),
  value: input,
) -> DispatchInput {
  Send(Selected(target, codec.encode(value)))
}

fn validate_execution(
  agent: Agent(services, input, output),
) -> Result(Option(Model), Error(AgentError)) {
  case get_path(agent) {
    Initial(_, [_, ..]) | Linked(Direct(_), _) | Script(_) -> {
      use Nil <- try(validate_compactions(get_compactions(agent)))
      Ok(None)
    }
    _ -> {
      use model <- try(validate_agent(agent))
      Ok(Some(model.model))
    }
  }
}

fn require_provider(
  model: Option(Model),
  registry: Registry(services),
) -> Result(Nil, Error(AgentError)) {
  case model {
    None -> Ok(Nil)
    Some(selected) -> {
      use _ <- try(find_provider(selected, registry))
      Ok(Nil)
    }
  }
}

fn create_alternative(
  item: #(String, choice),
  select: fn(choice) -> Branch(services, input, output),
) -> Alternative(choice, input, output) {
  let branch = select(item.1)
  // Defer reading the destination schema until another route uses this agent as its classifier.
  Alternative(
    item.0,
    item.1,
    create_stage_target(branch.agent, branch.definition),
    branch.definition,
    fn() { require_binding_choices(branch.agent) },
  )
}

fn require_binding_choices(
  child: AgentBinding(services, input, choice),
) -> Result(List(#(String, choice)), Error(AgentError)) {
  require_choices(get_agent(child))
}

fn require_route_choices(
  routes: List(Alternative(choice, input, output)),
) -> Result(List(#(String, output)), Error(AgentError)) {
  use variants <- try(try_map(routes, require_alternative_choices))
  Ok(unique(flatten(variants)))
}

fn require_alternative_choices(
  route: Alternative(choice, input, output),
) -> Result(List(#(String, output)), Error(AgentError)) {
  route.choices()
}

fn get_destination(
  route: Alternative(choice, input, output),
) -> #(String, Target) {
  #(route.label, route.target)
}

fn route_choice(
  body: String,
  original: String,
  definition: Definition(input, choice),
  routes: List(Alternative(choice, input, output)),
) -> Result(Selected, Error(AgentError)) {
  use choice <- try(parse_output(body, definition.output))
  use route <- try(
    find(routes, match_choice(_, choice)) |> map_error(missing_definition),
  )
  use input <- try(parse_input(original, definition.input))
  Ok(Selected(route.target, route.definition.input.encode(input)))
}

fn match_choice(
  route: Alternative(choice, input, output),
  choice: choice,
) -> Bool {
  route.choice == choice
}

fn parse_branch(
  receipt: Receipt,
  routes: List(Alternative(choice, input, output)),
) -> Result(output, Error(AgentError)) {
  use route <- try(
    find(routes, match_target(_, receipt.contract))
    |> map_error(missing_definition),
  )
  parse_output(receipt.body, route.definition.output)
}

fn match_target(
  route: Alternative(choice, input, output),
  contract: LocalContract,
) -> Bool {
  route.target.contract == contract
}

fn missing_definition(_missing: Nil) -> Error(AgentError) {
  create_error(DefinitionUnavailable)
}

fn require_targets(
  registry: Registry(services),
  candidate: Candidate(services),
) -> Result(Registry(services), Error(AgentError)) {
  try_fold(candidate.targets, registry, require_target)
}

fn require_target(
  registry: Registry(services),
  target: Target,
) -> Result(Registry(services), Error(AgentError)) {
  use Nil <- try(require_contract(
    Pin(target.agent, target.version),
    registry,
    target.contract,
  ))
  case target.routing {
    Classifier(routes, _) -> try_fold(routes, registry, require_destination)
    _ -> Ok(registry)
  }
}

fn require_destination(
  registry: Registry(services),
  route: #(String, Target),
) -> Result(Registry(services), Error(AgentError)) {
  require_target(registry, route.1)
}

fn find_entry(
  pin: Pin,
  registry: Registry(services),
) -> Result(Entry(services), Error(AgentError)) {
  case get(registry.definitions, pin) {
    Ok(entry) -> Ok(entry)
    Error(Nil) -> Error(create_error(DefinitionUnavailable))
  }
}

// Check the exact registered binding and both codecs before parsing any
// authorized historical input. A matching agent reference alone is insufficient.
@internal
pub fn deserialize_input(
  value: StoredInput,
  registry: Registry(services),
  of binding: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
) -> Result(input, Error(AgentError)) {
  use Nil <- try(require_definition(
    value.pin,
    registry,
    of: binding,
    definition:,
  ))
  parse_input(value.body, definition.input)
}

fn parse_input(
  body: String,
  codec: Codec(input),
) -> Result(input, Error(AgentError)) {
  parse(body, codec.decode) |> map_error(input_failure_to_error)
}

fn input_failure_to_error(failure: DecodeError) -> Error(AgentError) {
  create_error(StoredInputInvalid(failure))
}

fn output_failure_to_error(failure: DecodeError) -> Error(AgentError) {
  create_error(StoredOutputInvalid(failure))
}

fn serialize_message(
  publication: Publication,
  codecs: List(PayloadCodec(input)),
  binding: AgentBinding(services, input, output),
  definition: Definition(input, output),
) -> Result(StoredInput, Error(AgentError)) {
  use codec <- try(find_message_codec(publication, codecs))
  use message <- try(deserialize_publication(publication, using: codec))
  Ok(serialize_input(message.body, binding, definition:))
}

fn find_named_codec(source: Source(input)) -> Result(PayloadCodec(input), Nil) {
  case source {
    Completion(_) -> Error(Nil)
    Named(codec) -> Ok(codec)
  }
}

fn add_subscriber(
  routes: Dict(MessageSource, List(Pin)),
  source: MessageSource,
  pin: Pin,
) -> Dict(MessageSource, List(Pin)) {
  upsert(routes, source, fn(existing) { add_recipient(existing, pin) })
}

fn add_recipient(existing: Option(List(Pin)), pin: Pin) -> List(Pin) {
  case existing {
    None -> [pin]
    Some(pins) -> [pin, ..pins]
  }
}

fn find_message_codec(
  publication: Publication,
  codecs: List(PayloadCodec(input)),
) -> Result(PayloadCodec(input), Error(AgentError)) {
  case find(codecs, fn(codec) { match_publication(codec, publication) }) {
    Error(Nil) -> Error(create_error(DefinitionUnavailable))
    Ok(codec) -> Ok(codec)
  }
}

fn match_publication(
  codec: PayloadCodec(input),
  publication: Publication,
) -> Bool {
  codec.name == publication.name && codec.version == publication.version
}

fn require_subscription(
  producer: Pin,
  recipient: Pin,
  registry: Registry(services),
) -> Result(Nil, Error(AgentError)) {
  let listeners = find_subscribers(ProducerSource(producer.agent), registry)
  case includes(listeners, recipient) {
    True -> Ok(Nil)
    False -> Error(create_error(DefinitionUnavailable))
  }
}
