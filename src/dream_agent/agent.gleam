//// A pure agent definition can be created without a caller or runtime.

import dream_access.{type AgentRef, type Principal}
import dream_agent/compaction.{type Compaction, validate_compactions}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  ExpectedRouteChoices, InvalidAgentField, InvalidAgentFile,
  MalformedAgentHeader, MissingExecution, MissingFileModel, MissingFileTools,
}
import dream_agent/guardrail.{
  type Content, type Guardrail, type Verdict, InputGuardrail, InputText,
  OutputGuardrail, OutputText, Pass, Trip,
}
import dream_agent/internal/agent/authority.{type SponsorLoader, SponsorLoader}
import dream_agent/internal/agent/contract.{type LocalContract, create_contract}
import dream_agent/internal/agent/diagram.{structure_to_mermaid}
import dream_agent/internal/agent/stages.{
  type Child, type Path, type Structure, FromModel, FromUpdate, Initial, Invalid,
  Linked, ModelOnly, Script, Sequence, Structure, add_child, add_delivery,
  build_launch, get_targets,
}
import dream_agent/internal/skill/frontmatter.{parse_document}
import dream_agent/memory.{type Memory, get_memory_tools}
import dream_agent/outcome.{
  type Reason, AmbiguousAgent, ConfigInvalid, GuardrailCrashed,
  GuardrailRejected, UnknownAgent,
}
import dream_agent/provider.{type Model, type ToolDefinition}
import dream_agent/schema.{type Schema, get_choices, parse_input, schema_to_json}
import dream_agent/tool.{type Tool, get_definition}
import dream_agent/topic.{type Topic, create_completion}
import dream_errors.{type Error}
import gleam/dict.{type Dict, get, has_key}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode.{int, list, one_of, run, string}
import gleam/function.{identity}
import gleam/json.{type Json}
import gleam/list.{any, filter, fold, reverse, try_map}
import gleam/option.{type Option, None, Some, unwrap}
import gleam/result.{map, replace_error, try}
import gleam/string.{split, trim}

/// An agent carries the service, input and output types used by its harness.
pub opaque type Agent(services, input, output) {
  /// Its name is a display label. It conveys no authority.
  Agent(
    name: String,
    model: Option(Model),
    instructions: List(String),
    tools: List(Tool(services)),
    compactions: List(Compaction),
    handoffs: List(Route),
    guardrails: List(Guardrail),
    describe: Option(fn(input) -> String),
    reader: Option(Reader(output)),
    path: Path(input, output),
    sponsors: Option(SponsorLoader(services)),
  )
}

/// A description for a routing menu. Bind the selected target by value
/// and authorize its current managed identity separately.
pub type Destination {
  /// A name is a display label. It cannot grant access.
  Destination(name: String, description: String)
}

type Route {
  Route(description: String, target: LocalContract, structure: Structure)
}

/// Inspect the model-facing data without exposing executable callbacks.
pub type ModelDefinition {
  /// Instructions and tool declarations preserve the order supplied by the author.
  ModelDefinition(
    name: String,
    model: Model,
    instructions: List(String),
    tools: List(ToolDefinition),
    output: Option(Json),
  )
}

type Reader(output) {
  Reader(
    format: Result(Option(Json), Error(AgentError)),
    parse: fn(String) -> Result(output, Error(AgentError)),
    choices: List(#(String, output)),
  )
}

/// A definition associated with the identity supplied by its trusted harness.
/// The same identity can span display names and definition versions.
pub opaque type AgentBinding(services, input, output) {
  /// Keep identity and definition together when building a managed command.
  AgentBinding(
    definition: Agent(services, input, output),
    reference: AgentRef,
    subscriptions: List(Topic(input)),
  )
}

/// An unregistered definition and its declared metadata.
pub type AgentFile(services) {
  /// The declared turn count is an input to the harness's limit policy.
  AgentFile(
    definition: Agent(services, String, String),
    description: String,
    max_turns: Option(Int),
  )
}

/// Load one authorized Markdown document without executing or registering it.
/// The dictionaries bind file aliases to the caller's permitted implementations.
///
/// ### Load a reviewer from an authorized file <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/reviewer_file.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentFile, load_agent_file}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/provider.{type Model}
/// import dream_agent/skill.{parse_frontmatter}
/// import dream_agent/tool.{type Tool}
/// import dream_errors.{type Error}
/// import gleam/dict.{type Dict}
///
/// pub fn reviewer(
///   read: fn(String) -> Result(String, Error(AgentError)),
///   models: Dict(String, Model),
///   offered: Dict(String, Tool(services)),
/// ) -> Result(AgentFile(services), Error(AgentError)) {
///   load_agent_file(
///     "reviewer",
///     read:,
///     decode: parse_frontmatter,
///     models:,
///     tools: offered,
///   )
/// }
/// ```
pub fn load_agent_file(
  reference: String,
  read read: fn(String) -> Result(String, Error(AgentError)),
  decode decode: fn(String) -> Result(Dict(String, Dynamic), Error(AgentError)),
  models models: Dict(String, Model),
  tools tools: Dict(String, Tool(services)),
) -> Result(AgentFile(services), Error(AgentError)) {
  use text <- try(read(reference))
  use document <- try(
    parse_document(text)
    |> replace_error(create_file_error(reference, MalformedAgentHeader)),
  )
  use fields <- try(
    decode(document.0)
    |> replace_error(create_file_error(reference, MalformedAgentHeader)),
  )
  use name <- try(require_field(fields, "name", reference))
  use description <- try(require_field(fields, "description", reference))
  use model_name <- try(require_field(fields, "model", reference))
  use selected <- try(
    get(models, model_name)
    |> replace_error(create_file_error(reference, MissingFileModel(model_name))),
  )
  use requested <- try(get_file_tools(fields, reference))
  use bindings <- try(find_file_tools(requested, tools, reference))
  use turns <- try(get_file_turns(fields, reference))
  let definition =
    agent(name: name) |> model(selected) |> instructions(document.1)
  let configured = fold(bindings, definition, add_tool)
  use _ <- try(validate_agent(configured))
  Ok(AgentFile(configured, description, turns))
}

/// Begin a definition with matching input and output types.
///
/// ### Name a standalone agent <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/standalone.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, agent, get_name}
///
/// pub fn standalone() -> String {
///   let helper: Agent(Nil, String, String) = agent(name: "helper")
///   get_name(helper)
/// }
/// ```
pub fn agent(name name: String) -> Agent(services, input, input) {
  Agent(name, None, [], [], [], [], [], None, None, Initial(identity, []), None)
}

/// Use the agent's registered identity on managed starts. Resolve current
/// sponsors in the target organization on each new start. Their roles never
/// become permissions of the agent. Building the definition performs no IO.
///
/// ### Select an independent identity <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/independent_agent.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/agent.{type Agent, set_self_authority}
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
///
/// pub fn independent_agent(
///   definition: Agent(services, input, output),
///   load_members: fn(String, services) ->
///     Result(List(Principal), Error(AgentError)),
/// ) -> Agent(services, input, output) {
///   definition |> set_self_authority(sponsors: load_members)
/// }
/// ```
pub fn set_self_authority(
  agent: Agent(services, input, output),
  sponsors sponsors: fn(String, services) ->
    Result(List(Principal), Error(AgentError)),
) -> Agent(services, input, output) {
  Agent(..agent, sponsors: Some(SponsorLoader(sponsors)))
}

@internal
pub fn get_sponsor_loader(
  agent: Agent(services, input, output),
) -> Option(SponsorLoader(services)) {
  agent.sponsors
}

/// Add a model-input transformation. The driver applies these rules in order.
///
/// ### Project a shorter context <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/smaller_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, compact, get_compactions}
/// import dream_agent/compaction.{
///   type TokenCounter, add_protected_tool, apply_compactions,
///   create_result_compaction, validate_compactions,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type History}
/// import dream_agent/message.{type Message}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn smaller_input(
///   history: History,
///   agent: Agent(services, input, output),
///   threshold: Int,
///   recent: Int,
///   protected_tool: String,
///   measure: TokenCounter,
/// ) -> Result(List(Message), Error(AgentError)) {
///   let rule =
///     create_result_compaction(when_over_tokens: threshold, keep_recent: recent)
///     |> add_protected_tool(protected_tool)
///   let rules = agent |> compact(rule) |> get_compactions
///   use Nil <- try(validate_compactions(rules))
///   apply_compactions(history, rules, count_tokens: measure)
/// }
/// ```
pub fn compact(
  agent: Agent(services, input, output),
  rule: Compaction,
) -> Agent(services, input, output) {
  Agent(..agent, compactions: [rule, ..agent.compactions])
}

/// Read the transformations in declaration order for the current driver.
///
/// ### Project a shorter context <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/smaller_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, compact, get_compactions}
/// import dream_agent/compaction.{
///   type TokenCounter, add_protected_tool, apply_compactions,
///   create_result_compaction, validate_compactions,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type History}
/// import dream_agent/message.{type Message}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn smaller_input(
///   history: History,
///   agent: Agent(services, input, output),
///   threshold: Int,
///   recent: Int,
///   protected_tool: String,
///   measure: TokenCounter,
/// ) -> Result(List(Message), Error(AgentError)) {
///   let rule =
///     create_result_compaction(when_over_tokens: threshold, keep_recent: recent)
///     |> add_protected_tool(protected_tool)
///   let rules = agent |> compact(rule) |> get_compactions
///   use Nil <- try(validate_compactions(rules))
///   apply_compactions(history, rules, count_tokens: measure)
/// }
/// ```
pub fn get_compactions(
  agent: Agent(services, input, output),
) -> List(Compaction) {
  reverse(agent.compactions)
}

/// Read the agent name without starting execution.
///
/// ### Name a standalone agent <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/standalone.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, agent, get_name}
///
/// pub fn standalone() -> String {
///   let helper: Agent(Nil, String, String) = agent(name: "helper")
///   get_name(helper)
/// }
/// ```
pub fn get_name(agent: Agent(services, input, output)) -> String {
  agent.name
}

/// Bind a definition to a stable reference from trusted registration data.
/// Creating a binding neither registers an agent nor grants permission.
///
/// ### Use the same identity for a delegation rule and its actor <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registration.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{
///   type Actor, type Matcher, type Principal, Actor, ForPerson, anyone,
///   create_agent_ref, through,
/// }
/// import dream_agent/agent.{type Agent, agent, create_binding, get_agent_ref}
/// import dream_uuid.{type Uuid}
///
/// pub fn registration(
///   stored_id: Uuid,
///   by person: Principal,
/// ) -> #(Matcher, Actor) {
///   let definition: Agent(Nil, String, String) = agent(name: "Support")
///   let support =
///     create_binding(definition, reference: create_agent_ref(stored_id))
///   let key = get_agent_ref(support)
///   #(through(anyone(), key), Actor(ForPerson(person), [key]))
/// }
/// ```
pub fn create_binding(
  definition: Agent(services, input, output),
  reference reference: AgentRef,
) -> AgentBinding(services, input, output) {
  AgentBinding(definition, reference, [])
}

/// Declare a typed trigger without starting a listener. Only the active
/// registration participates in live delivery.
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
pub fn add_subscription(
  agent: AgentBinding(services, input, output),
  to channel: Topic(input),
) -> AgentBinding(services, input, output) {
  AgentBinding(..agent, subscriptions: [channel, ..agent.subscriptions])
}

@internal
pub fn get_subscriptions(
  agent: AgentBinding(services, input, output),
) -> List(Topic(input)) {
  reverse(agent.subscriptions)
}

/// Read the identity used in rules, actor paths and audit records.
///
/// ### Use the same identity for a delegation rule and its actor <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registration.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{
///   type Actor, type Matcher, type Principal, Actor, ForPerson, anyone,
///   create_agent_ref, through,
/// }
/// import dream_agent/agent.{type Agent, agent, create_binding, get_agent_ref}
/// import dream_uuid.{type Uuid}
///
/// pub fn registration(
///   stored_id: Uuid,
///   by person: Principal,
/// ) -> #(Matcher, Actor) {
///   let definition: Agent(Nil, String, String) = agent(name: "Support")
///   let support =
///     create_binding(definition, reference: create_agent_ref(stored_id))
///   let key = get_agent_ref(support)
///   #(through(anyone(), key), Actor(ForPerson(person), [key]))
/// }
/// ```
pub fn get_agent_ref(
  binding: AgentBinding(services, input, output),
) -> AgentRef {
  binding.reference
}

/// Subscribe to a producer by its stable identity and typed output.
///
/// ### Follow the producing agent across renames <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/completion_channel.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding, get_completion_topic}
/// import dream_agent/topic.{type Topic}
///
/// pub fn completion_channel(
///   binding: AgentBinding(services, input, output),
/// ) -> Topic(output) {
///   get_completion_topic(binding)
/// }
/// ```
pub fn get_completion_topic(
  binding: AgentBinding(services, input, output),
) -> Topic(output) {
  create_completion(get_agent_ref(binding))
}

/// Read the standalone definition associated with a binding.
///
/// ### Look up a definition in the current registry <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/resolve_agent.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef}
/// import dream_agent/agent.{type AgentBinding, find_binding, get_agent, get_name}
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn resolve_agent(
///   reference: AgentRef,
///   in bindings: List(AgentBinding(services, input, output)),
/// ) -> Result(String, Error(AgentError)) {
///   use binding <- try(find_binding(reference, in: bindings))
///   Ok(get_name(get_agent(binding)))
/// }
/// ```
pub fn get_agent(
  binding: AgentBinding(services, input, output),
) -> Agent(services, input, output) {
  binding.definition
}

/// Resolve the reference in the harness's current scope and selected version.
/// Reject stale or ambiguous identities without choosing by label or list order.
/// The caller still checks current permissions before dispatch.
///
/// ### Look up a definition in the current registry <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/resolve_agent.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef}
/// import dream_agent/agent.{type AgentBinding, find_binding, get_agent, get_name}
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn resolve_agent(
///   reference: AgentRef,
///   in bindings: List(AgentBinding(services, input, output)),
/// ) -> Result(String, Error(AgentError)) {
///   use binding <- try(find_binding(reference, in: bindings))
///   Ok(get_name(get_agent(binding)))
/// }
/// ```
pub fn find_binding(
  reference: AgentRef,
  in bindings: List(AgentBinding(services, input, output)),
) -> Result(AgentBinding(services, input, output), Error(AgentError)) {
  case filter(bindings, match_reference(_, reference)) {
    [binding] -> Ok(binding)
    [] ->
      Error(
        agent_error_to_dream_error(AgentError(
          None,
          None,
          UnknownAgent(reference),
        )),
      )
    _ ->
      Error(
        agent_error_to_dream_error(AgentError(
          None,
          None,
          AmbiguousAgent(reference),
        )),
      )
  }
}

/// Select a model for a text agent. A model describes a provider and options.
/// Building this value opens no connection. Keep any explicit text adapters.
///
/// ### Define a text agent without starting a provider <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/assistant.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, agent, instructions, model}
/// import dream_agent/provider.{Model, ModelOptions}
///
/// pub fn assistant() -> Agent(Nil, String, String) {
///   agent(name: "translator")
///   |> model(Model("example", "small", ModelOptions([])))
///   |> instructions("Translate the given sentence.")
/// }
/// ```
pub fn model(
  agent: Agent(services, String, String),
  model: Model,
) -> Agent(services, String, String) {
  Agent(
    ..agent,
    model: Some(model),
    path: build_model_path(agent.path),
    describe: Some(unwrap(agent.describe, identity)),
    reader: Some(unwrap(agent.reader, Reader(Ok(None), Ok, []))),
  )
}

/// Add stable instructions in declaration order.
///
/// ### Define a text agent without starting a provider <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/assistant.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, agent, instructions, model}
/// import dream_agent/provider.{Model, ModelOptions}
///
/// pub fn assistant() -> Agent(Nil, String, String) {
///   agent(name: "translator")
///   |> model(Model("example", "small", ModelOptions([])))
///   |> instructions("Translate the given sentence.")
/// }
/// ```
pub fn instructions(
  agent: Agent(services, input, output),
  text: String,
) -> Agent(services, input, output) {
  Agent(..agent, instructions: [text, ..agent.instructions])
}

/// Give the model a pure description of a typed input. Use separate codecs
/// for durable inputs because the description may omit data.
///
/// ### Describe a typed input and require an integer response <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/calculator.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, agent, input, model, output}
/// import dream_agent/provider.{type Model}
/// import dream_agent/schema.{integer_schema}
/// import gleam/int.{to_string}
///
/// pub fn calculator(selected: Model) -> Agent(Nil, Int, Int) {
///   agent(name: "double")
///   |> model(selected)
///   |> input(describe_number)
///   |> output(integer_schema())
/// }
///
/// fn describe_number(number: Int) -> String {
///   "Double " <> to_string(number)
/// }
/// ```
pub fn input(
  agent: Agent(services, input, output),
  describe: fn(new_input) -> String,
) -> Agent(services, new_input, output) {
  Agent(..agent, describe: Some(describe), path: build_model_path(agent.path))
}

/// Use the same schema when advertising and reading a structured response.
///
/// ### Describe a typed input and require an integer response <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/calculator.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, agent, input, model, output}
/// import dream_agent/provider.{type Model}
/// import dream_agent/schema.{integer_schema}
/// import gleam/int.{to_string}
///
/// pub fn calculator(selected: Model) -> Agent(Nil, Int, Int) {
///   agent(name: "double")
///   |> model(selected)
///   |> input(describe_number)
///   |> output(integer_schema())
/// }
///
/// fn describe_number(number: Int) -> String {
///   "Double " <> to_string(number)
/// }
/// ```
pub fn output(
  agent: Agent(services, input, output),
  schema: Schema(new_output),
) -> Agent(services, input, new_output) {
  // The stored callback uses the same typed schema as the provider declaration.
  let reader =
    Reader(
      map(schema_to_json(schema), Some),
      fn(raw) { parse_input(raw, using: schema) },
      get_choices(schema),
    )
  Agent(..agent, reader: Some(reader), path: build_model_path(agent.path))
}

/// Offer the store's typed tools in declaration order. Discovery never
/// grants access. Apply the current tool and collection rules at dispatch.
/// Publication requires a separate version-specific decision.
///
/// ### Offer typed memory operations <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/offer_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, add_memory}
/// import dream_agent/memory.{type Memory}
///
/// pub fn offer_memory(
///   agent: Agent(services, input, output),
///   collection: Memory(services, item),
/// ) -> Agent(services, input, output) {
///   agent |> add_memory(collection)
/// }
/// ```
pub fn add_memory(
  agent: Agent(services, input, output),
  memory: Memory(services, item),
) -> Agent(services, input, output) {
  fold(get_memory_tools(memory), agent, add_tool)
}

/// Attach a tool whose services match those of the agent. This grants
/// no permission to call it.
///
/// ### Inspect tools with the same service type <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/equipped.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, add_tool, get_tools}
/// import dream_agent/tool.{type Tool}
///
/// pub fn equipped(
///   definition: Agent(services, input, output),
///   action: Tool(services),
/// ) -> List(Tool(services)) {
///   definition |> add_tool(action) |> get_tools
/// }
/// ```
pub fn add_tool(
  agent: Agent(services, input, output),
  tool: Tool(services),
) -> Agent(services, input, output) {
  Agent(..agent, tools: [tool, ..agent.tools])
}

/// Offer another typed agent to a model or a harness. Keep the exact
/// local definition to distinguish destinations with the same display name.
///
/// ### Declare and match a handoff by agent value <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/destinations.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{
///   type Agent, type Destination, add_handoff, get_handoffs, has_handoff,
/// }
///
/// pub fn destinations(
///   source: Agent(services, input, output),
///   to target: Agent(services, next_input, next_output),
///   description description: String,
/// ) -> #(List(Destination), Bool) {
///   let declared = source |> add_handoff(to: target, description:)
///   #(get_handoffs(declared), has_handoff(declared, to: target))
/// }
/// ```
pub fn add_handoff(
  agent: Agent(services, input, output),
  to target: Agent(services, next_input, next_output),
  description description: String,
) -> Agent(services, input, output) {
  let route =
    Route(description, create_contract(target, Nil), get_structure(target))
  Agent(..agent, handoffs: [route, ..agent.handoffs])
}

/// Present the handoff choices in declaration order.
///
/// ### Declare and match a handoff by agent value <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/destinations.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{
///   type Agent, type Destination, add_handoff, get_handoffs, has_handoff,
/// }
///
/// pub fn destinations(
///   source: Agent(services, input, output),
///   to target: Agent(services, next_input, next_output),
///   description description: String,
/// ) -> #(List(Destination), Bool) {
///   let declared = source |> add_handoff(to: target, description:)
///   #(get_handoffs(declared), has_handoff(declared, to: target))
/// }
/// ```
pub fn get_handoffs(
  agent: Agent(services, input, output),
) -> List(Destination) {
  list.map(reverse(agent.handoffs), get_destination)
}

/// Check a proposed model route against the declared agent value.
/// A match alone cannot authorize a managed transition.
///
/// ### Declare and match a handoff by agent value <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/destinations.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{
///   type Agent, type Destination, add_handoff, get_handoffs, has_handoff,
/// }
///
/// pub fn destinations(
///   source: Agent(services, input, output),
///   to target: Agent(services, next_input, next_output),
///   description description: String,
/// ) -> #(List(Destination), Bool) {
///   let declared = source |> add_handoff(to: target, description:)
///   #(get_handoffs(declared), has_handoff(declared, to: target))
/// }
/// ```
pub fn has_handoff(
  agent: Agent(services, input, output),
  to target: Agent(services, next_input, next_output),
) -> Bool {
  let contract = create_contract(target, Nil)
  any(agent.handoffs, is_target(_, contract))
}

/// Return the tools in declaration order for dispatch by an authorized harness.
///
/// ### Inspect tools with the same service type <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/equipped.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, add_tool, get_tools}
/// import dream_agent/tool.{type Tool}
///
/// pub fn equipped(
///   definition: Agent(services, input, output),
///   action: Tool(services),
/// ) -> List(Tool(services)) {
///   definition |> add_tool(action) |> get_tools
/// }
/// ```
pub fn get_tools(
  agent: Agent(services, input, output),
) -> List(Tool(services)) {
  reverse(agent.tools)
}

/// Inspect the model, tool schemas and output requirements without executing
/// handlers, formatting input, opening a database or starting a provider.
///
/// ### Inspect a managed definition locally <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/inspect_definition.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{
///   type AgentBinding, type ModelDefinition, get_agent, validate_agent,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
///
/// pub fn inspect_definition(
///   binding: AgentBinding(services, input, output),
/// ) -> Result(ModelDefinition, Error(AgentError)) {
///   validate_agent(get_agent(binding))
/// }
/// ```
pub fn validate_agent(
  agent: Agent(services, input, output),
) -> Result(ModelDefinition, Error(AgentError)) {
  use Nil <- try(validate_compactions(get_compactions(agent)))
  use model <- try(require_model(agent))
  use tools <- try(try_map(get_tools(agent), get_definition))
  use format <- try(require_format(agent))
  Ok(ModelDefinition(
    agent.name,
    model,
    reverse(agent.instructions),
    tools,
    format,
  ))
}

/// Register an input or output check. Checks run in declaration order.
///
/// ### Check incoming requests and outgoing replies <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/guarded_agent.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, add_guardrail, agent, model}
/// import dream_agent/guardrail.{
///   type Verdict, Pass, Trip, input_guardrail, output_guardrail,
/// }
/// import dream_agent/provider.{type Model}
/// import gleam/string.{contains}
///
/// pub fn guarded_agent(selected: Model) -> Agent(Nil, String, String) {
///   agent(name: "help")
///   |> model(selected)
///   |> add_guardrail(input_guardrail(name: "credentials", check: check_request))
///   |> add_guardrail(output_guardrail(name: "links", check: check_reply))
/// }
///
/// fn check_request(text: String) -> Verdict {
///   case contains(text, "api_key=") {
///     True -> Trip("Remove credentials")
///     False -> Pass
///   }
/// }
///
/// fn check_reply(text: String) -> Verdict {
///   case contains(text, "internal.example") {
///     True -> Trip("Private link")
///     False -> Pass
///   }
/// }
/// ```
pub fn add_guardrail(
  agent: Agent(services, input, output),
  guardrail: Guardrail,
) -> Agent(services, input, output) {
  Agent(..agent, guardrails: [guardrail, ..agent.guardrails])
}

/// Recheck an effective value after a rewrite or before releasing stored content.
/// The turn engine already checks each formatted input and assembled reply.
///
/// ### Validate the effective input after a rewrite <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_rewrite.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, validate_content}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/guardrail.{InputText}
/// import dream_errors.{type Error}
///
/// pub fn check_rewrite(
///   agent: Agent(services, input, output),
///   text: String,
/// ) -> Result(Nil, Error(AgentError)) {
///   validate_content(agent, InputText(text))
/// }
/// ```
pub fn validate_content(
  agent: Agent(services, input, output),
  content: Content,
) -> Result(Nil, Error(AgentError)) {
  walk_guardrails(reverse(agent.guardrails), content, agent.name)
}

/// Apply the input description explicitly. Keep the result out of public feeds
/// until the harness checks what this audience can see.
///
/// ### Prepare the model input <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/question.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, format_input}
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
///
/// pub fn question(
///   definition: Agent(services, input, output),
///   value: input,
/// ) -> Result(String, Error(AgentError)) {
///   format_input(definition, value)
/// }
/// ```
pub fn format_input(
  agent: Agent(services, input, output),
  value: input,
) -> Result(String, Error(AgentError)) {
  case agent.model, agent.describe {
    Some(_), Some(describe) -> validate_formatted_input(agent, describe(value))
    _, _ -> Error(create_missing_execution(agent.name))
  }
}

/// Decode a model's answer as the declared output. A text agent preserves
/// the complete answer. A structured agent returns field-level errors.
///
/// ### Read the typed answer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/answer.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, parse_output}
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
///
/// pub fn answer(
///   definition: Agent(services, input, output),
///   raw: String,
/// ) -> Result(output, Error(AgentError)) {
///   parse_output(definition, raw)
/// }
/// ```
pub fn parse_output(
  agent: Agent(services, input, output),
  answer: String,
) -> Result(output, Error(AgentError)) {
  use reader <- try(require_reader(agent))
  use Nil <- try(validate_content(agent, OutputText(answer)))
  reader.parse(answer)
}

/// Keep the typed link inside the opaque agent, independent of storage.
@internal
pub fn add_link(
  agent: Agent(services, input, middle),
  child: Child(middle, output),
) -> Agent(services, input, output) {
  let path = case agent.path, agent.reader {
    ModelOnly(channels), Some(reader) -> {
      // Save the model's own parser before changing the final output type.
      let start =
        FromModel(reader.format, fn(raw) {
          build_launch(raw, reader.parse, child.encode, channels)
        })
      Linked(start, Sequence(child.targets, child.choices, [], child.read))
    }
    _, _ -> add_child(agent.path, child)
  }
  Agent(..agent, reader: None, path:)
}

/// Pair the original model input and checked output before dispatch.
@internal
pub fn add_update_link(
  agent: Agent(services, input, middle),
  child: Child(#(input, middle), output),
) -> Agent(services, input, output) {
  let path = case agent.path, agent.reader {
    ModelOnly(channels), Some(reader) -> {
      let start =
        FromUpdate(reader.format, fn(original, raw) {
          build_update(original, raw, reader, child, channels)
        })
      Linked(start, Sequence(child.targets, child.choices, [], child.read))
    }
    _, _ -> Invalid
  }
  Agent(..agent, reader: None, path:)
}

/// Retain the original value only when the model has an update stage.
@internal
pub fn set_update_input(
  agent: Agent(services, input, output),
  value: input,
) -> Agent(services, input, output) {
  case agent.path {
    Linked(FromUpdate(format, read), sequence) ->
      Agent(..agent, path: Linked(FromModel(format, read(value, _)), sequence))
    _ -> agent
  }
}

/// Prepare a named publication without granting permission or dispatching.
/// Bind a stable candidate message ID before building the delivery. The
/// harness checks authority and replies with the committed message ID.
///
/// ### Request a named publication <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/publish_count.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, add_publication, agent, model, output}
/// import dream_agent/provider.{type Model}
/// import dream_agent/schema.{integer_schema}
/// import dream_agent/topic.{type Topic}
///
/// pub fn publish_count(
///   provider: Model,
///   counts: Topic(Int),
/// ) -> Agent(services, String, Int) {
///   agent(name: "counter")
///   |> model(provider)
///   |> output(integer_schema())
///   |> add_publication(to: counts)
/// }
/// ```
pub fn add_publication(
  agent: Agent(services, input, output),
  to channel: Topic(output),
) -> Agent(services, input, output) {
  Agent(..agent, path: add_delivery(agent.path, channel))
}

/// Return a Mermaid flowchart of the declared stages, choices and handoffs.
/// Rendering only reads the definition. It never runs tools or selectors.
/// Names and choice labels are visible to anyone who sees the diagram.
///
/// ### Draw an agent definition <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/draw_agent.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, agent_to_mermaid}
///
/// pub fn draw_agent(definition: Agent(services, input, output)) -> String {
///   agent_to_mermaid(definition)
/// }
/// ```
pub fn agent_to_mermaid(agent: Agent(services, input, output)) -> String {
  structure_to_mermaid(get_structure(agent))
}

/// Keep the nested structure available without inspecting a local contract.
@internal
pub fn get_structure(agent: Agent(services, input, output)) -> Structure {
  Structure(
    agent.name,
    get_targets(agent.path),
    list.map(reverse(agent.handoffs), get_destination_structure),
  )
}

fn get_destination_structure(route: Route) -> Structure {
  route.structure
}

/// Retain the local callback for equality only. Never decode or invoke
/// the heterogeneous registration value.
@internal
pub fn create_workflow_agent(
  name: String,
  contract: LocalContract,
) -> Agent(services, input, output) {
  Agent(name, None, [], [], [], [], [], None, None, Script(contract), None)
}

/// Share the local plan with the registry and pure transition driver.
@internal
pub fn get_path(agent: Agent(services, input, output)) -> Path(input, output) {
  agent.path
}

/// Bind a routing function to the classifier's own checked enum schema.
@internal
pub fn require_choices(
  agent: Agent(services, input, choice),
) -> Result(List(#(String, choice)), Error(AgentError)) {
  case agent.path {
    Linked(_, sequence) -> sequence.choices()
    _ -> require_model_choices(agent)
  }
}

fn require_model_choices(
  agent: Agent(services, input, choice),
) -> Result(List(#(String, choice)), Error(AgentError)) {
  use reader <- try(require_reader(agent))
  use _ <- try(reader.format)
  case reader.choices {
    [] ->
      Error(
        agent_error_to_dream_error(AgentError(
          None,
          Some(agent.name),
          ConfigInvalid(ExpectedRouteChoices),
        )),
      )
    choices -> Ok(choices)
  }
}

fn build_model_path(
  path: Path(input, output),
) -> Path(next_input, next_output) {
  case path {
    Initial(_, []) | ModelOnly([]) -> ModelOnly([])
    Initial(_, [_, ..])
    | ModelOnly([_, ..])
    | Linked(..)
    | Script(_)
    | Invalid -> Invalid
  }
}

fn require_format(
  agent: Agent(services, input, output),
) -> Result(Option(Json), Error(AgentError)) {
  case agent.path {
    Linked(FromModel(format, _), _) | Linked(FromUpdate(format, _), _) -> format
    _ -> {
      use reader <- try(require_reader(agent))
      reader.format
    }
  }
}

fn build_update(
  original,
  raw,
  reader: Reader(middle),
  child: Child(#(input, middle), output),
  channels,
) {
  build_launch(
    raw,
    reader.parse,
    fn(value) { encode_pair(child, original, value) },
    channels,
  )
}

fn encode_pair(child: Child(#(input, middle), output), original, value) {
  child.encode(#(original, value))
}

fn validate_formatted_input(
  agent: Agent(services, input, output),
  text: String,
) -> Result(String, Error(AgentError)) {
  use Nil <- try(validate_content(agent, InputText(text)))
  Ok(text)
}

fn walk_guardrails(
  rules: List(Guardrail),
  content: Content,
  agent: String,
) -> Result(Nil, Error(AgentError)) {
  case rules {
    [] -> Ok(Nil)
    [rule, ..rest] -> {
      use Nil <- try(run_guardrail(rule, content, agent))
      walk_guardrails(rest, content, agent)
    }
  }
}

fn run_guardrail(
  rule: Guardrail,
  content: Content,
  agent: String,
) -> Result(Nil, Error(AgentError)) {
  case rule, content {
    InputGuardrail(name, check), InputText(text)
    | OutputGuardrail(name, check), OutputText(text)
    -> handle_verdict(run_check(apply_check, text, check), agent, name)
    _, _ -> Ok(Nil)
  }
}

fn apply_check(text: String, check: fn(String) -> Verdict) -> Verdict {
  check(text)
}

fn handle_verdict(
  result: Result(Verdict, Dynamic),
  agent: String,
  name: String,
) -> Result(Nil, Error(AgentError)) {
  case result {
    Ok(Pass) -> Ok(Nil)
    Ok(Trip(reason)) ->
      Error(create_trip(agent, GuardrailRejected(name, reason)))
    Error(cause) -> Error(create_trip(agent, GuardrailCrashed(name, cause)))
  }
}

fn create_trip(agent: String, reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, Some(agent), reason))
}

@external(erlang, "dream_agent_hook_ffi", "run")
fn run_check(
  apply: fn(String, fn(String) -> Verdict) -> Verdict,
  text: String,
  check: fn(String) -> Verdict,
) -> Result(Verdict, Dynamic)

fn get_destination(route: Route) -> Destination {
  Destination(route.structure.name, route.description)
}

fn is_target(route: Route, contract: LocalContract) -> Bool {
  route.target == contract
}

fn require_model(
  agent: Agent(services, input, output),
) -> Result(Model, Error(AgentError)) {
  case agent.model {
    None -> Error(create_missing_execution(agent.name))
    Some(model) -> Ok(model)
  }
}

fn require_reader(
  agent: Agent(services, input, output),
) -> Result(Reader(output), Error(AgentError)) {
  case agent.model, agent.reader, agent.path {
    Some(_), Some(reader), ModelOnly(_) -> Ok(reader)
    _, _, _ -> Error(create_missing_execution(agent.name))
  }
}

fn create_missing_execution(name: String) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(
    None,
    Some(name),
    ConfigInvalid(MissingExecution),
  ))
}

fn match_reference(
  binding: AgentBinding(services, input, output),
  reference: AgentRef,
) -> Bool {
  binding.reference == reference
}

fn require_field(fields, key, reference) {
  let failure = create_file_error(reference, InvalidAgentField(key))
  use raw <- try(get(fields, key) |> replace_error(failure))
  use value <- try(run(raw, string) |> replace_error(failure))
  case trim(value) {
    "" -> Error(failure)
    _ -> Ok(value)
  }
}

fn get_file_tools(fields, reference) {
  case get(fields, "tools") {
    Error(Nil) -> Ok([])
    Ok(raw) -> parse_file_tools(raw, reference)
  }
}

fn parse_file_tools(raw, reference) {
  let names = one_of(list(string), or: [decode.map(string, split_names)])
  run(raw, names)
  |> replace_error(create_file_error(reference, InvalidAgentField("tools")))
}

fn split_names(text) {
  text |> split(" ") |> filter(has_name)
}

fn find_file_tools(names, tools, reference) {
  let missing = filter(names, is_missing(tools, _))
  case missing {
    [] -> try_map(names, fn(name) { get_file_tool(tools, name, reference) })
    _ -> Error(create_file_error(reference, MissingFileTools(missing)))
  }
}

fn get_file_tool(tools, name, reference) {
  get(tools, name)
  |> replace_error(create_file_error(reference, MissingFileTools([name])))
}

fn get_file_turns(fields, reference) {
  case get(fields, "max_turns") {
    Error(Nil) -> Ok(None)
    Ok(raw) ->
      run(raw, int)
      |> map(Some)
      |> replace_error(create_file_error(
        reference,
        InvalidAgentField("max_turns"),
      ))
  }
}

fn create_file_error(reference, fault) {
  agent_error_to_dream_error(AgentError(
    None,
    None,
    ConfigInvalid(InvalidAgentFile(reference, fault)),
  ))
}

fn has_name(name: String) -> Bool {
  name != ""
}

fn is_missing(tools: Dict(String, item), name: String) -> Bool {
  !has_key(tools, name)
}
