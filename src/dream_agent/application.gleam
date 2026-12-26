//// Journal a named application function under a pinned workflow step.
//// The store admits work under current authority and the live owner lease.
//// A successful read never executes the original function again.

import dream_access.{type AgentRef}
import dream_agent/agent.{
  type Agent, type AgentBinding, add_update_link, create_binding,
  create_workflow_agent, get_agent, require_choices,
}
import dream_agent/config.{
  type Definition, add_stage, create_stage_target, parse_output,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{WorkflowChanged}
import dream_agent/identity.{type DefinitionVersion}
import dream_agent/internal/agent/contract.{create_contract}
import dream_agent/internal/agent/stages.{Child, Selected, Send}
import dream_agent/outcome.{WorkflowFailed}
import dream_agent/worker.{
  type MemoryBudget, type WorkerPolicy, type WorkerStop, run_application,
}
import dream_agent/workflow.{type StepKey}
import dream_errors.{type Error}
import gleam/json.{to_string}
import gleam/option.{type Option, None, Some, map}
import gleam/result.{try}

/// Actual module and function from the BEAM callback.
pub type Handler {
  /// Use both components, including for private named functions.
  Handler(module_name: String, function_name: String)
}

/// A checked registration with an exact input and output codec.
pub opaque type Application(input, output) {
  /// The version covers the operation, display and both codecs.
  Application(
    handler: Handler,
    operation: fn(input) -> output,
    definition: Definition(input, output),
    describe: fn(output) -> String,
  )
}

/// Keep arguments in removable content, separate from stable step identity.
pub type Invocation {
  /// Compare the entire invocation when loading an existing result.
  Invocation(
    key: StepKey,
    handler: Handler,
    version: DefinitionVersion,
    body: String,
  )
}

/// A committed result. Display text is never the decoder input.
pub type Receipt {
  /// Both bodies follow the source access and content-removal rules.
  Receipt(invocation: Invocation, display: String, body: String)
}

/// Response from the trusted store after committing admission.
pub type Admission {
  /// Only the winner of fresh admission may run this function.
  Admitted
  /// The original call needs reconciliation.
  Outstanding
  /// Return this authorized result under its original binding.
  Recorded(Receipt)
}

/// Bind both operations to the same authorized run and claim.
pub type Journal {
  /// Return a store error on denial or removed content. Never admit again
  /// just because an existing result is unavailable.
  Journal(
    start: fn(Invocation) -> Result(Admission, Error(AgentError)),
    save: fn(Receipt) -> Result(Nil, Error(AgentError)),
  )
}

/// The outcome observed by the caller outside the isolated worker.
pub type Progress(output) {
  /// A new or restored journal result.
  Applied(output)
  /// Do not repeat a pending call.
  Waiting
  /// Preserve the original attempt for reconciliation.
  Interrupted(WorkerStop)
}

/// Reject anonymous or capturing callbacks before registration.
///
/// ### Record a named function <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/record_function.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef}
/// import dream_agent/agent.{type Agent, type AgentBinding}
/// import dream_agent/application.{
///   type Application, type Journal, type Progress, apply, create_application,
///   create_application_binding, run_application_step,
/// }
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/worker.{type WorkerPolicy}
/// import dream_agent/workflow.{type StepKey}
/// import dream_errors.{type Error}
/// import gleam/int.{to_string}
/// import gleam/option.{type Option, None}
/// import gleam/string.{length}
///
/// pub fn register_count(
///   definition: Definition(String, Int),
/// ) -> Option(Application(String, Int)) {
///   create_application(length, definition:, describe: to_string)
/// }
///
/// pub fn count(
///   application: Application(String, Int),
///   key: StepKey,
///   text: String,
///   journal: Journal,
///   policy: WorkerPolicy,
/// ) -> Result(Progress(Int), Error(AgentError)) {
///   run_application_step(
///     application,
///     key:,
///     input: text,
///     journal:,
///     policy:,
///     override: None,
///   )
/// }
///
/// pub fn bind_count(
///   operation: Application(String, Int),
///   reference: AgentRef,
/// ) -> AgentBinding(services, String, Int) {
///   create_application_binding(operation, reference:)
/// }
///
/// pub fn add_count(
///   agent: Agent(services, input, String),
///   operation: Application(String, Int),
///   reference: AgentRef,
/// ) -> Agent(services, input, Int) {
///   agent |> apply(with: operation, reference:)
/// }
/// ```
pub fn create_application(
  operation: fn(input) -> output,
  definition definition: Definition(input, output),
  describe describe: fn(output) -> String,
) -> Option(Application(input, output)) {
  map(get_handler(operation), fn(handler) {
    Application(handler, operation, definition, describe)
  })
}

/// Retain the exact named operation and codecs in the typed registry.
///
/// ### Record a named function <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/record_function.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef}
/// import dream_agent/agent.{type Agent, type AgentBinding}
/// import dream_agent/application.{
///   type Application, type Journal, type Progress, apply, create_application,
///   create_application_binding, run_application_step,
/// }
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/worker.{type WorkerPolicy}
/// import dream_agent/workflow.{type StepKey}
/// import dream_errors.{type Error}
/// import gleam/int.{to_string}
/// import gleam/option.{type Option, None}
/// import gleam/string.{length}
///
/// pub fn register_count(
///   definition: Definition(String, Int),
/// ) -> Option(Application(String, Int)) {
///   create_application(length, definition:, describe: to_string)
/// }
///
/// pub fn count(
///   application: Application(String, Int),
///   key: StepKey,
///   text: String,
///   journal: Journal,
///   policy: WorkerPolicy,
/// ) -> Result(Progress(Int), Error(AgentError)) {
///   run_application_step(
///     application,
///     key:,
///     input: text,
///     journal:,
///     policy:,
///     override: None,
///   )
/// }
///
/// pub fn bind_count(
///   operation: Application(String, Int),
///   reference: AgentRef,
/// ) -> AgentBinding(services, String, Int) {
///   create_application_binding(operation, reference:)
/// }
///
/// pub fn add_count(
///   agent: Agent(services, input, String),
///   operation: Application(String, Int),
///   reference: AgentRef,
/// ) -> Agent(services, input, Int) {
///   agent |> apply(with: operation, reference:)
/// }
/// ```
pub fn create_application_binding(
  application: Application(input, output),
  reference reference: AgentRef,
) -> AgentBinding(services, input, output) {
  let handler = application.handler
  let contract = create_contract(application, Nil)
  create_workflow_agent(
    handler.module_name <> "." <> handler.function_name,
    contract,
  )
  |> create_binding(reference:)
}

/// Add the checked function as a typed stage. Register its binding under
/// the same reference and definition before managed execution.
///
/// ### Record a named function <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/record_function.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef}
/// import dream_agent/agent.{type Agent, type AgentBinding}
/// import dream_agent/application.{
///   type Application, type Journal, type Progress, apply, create_application,
///   create_application_binding, run_application_step,
/// }
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/worker.{type WorkerPolicy}
/// import dream_agent/workflow.{type StepKey}
/// import dream_errors.{type Error}
/// import gleam/int.{to_string}
/// import gleam/option.{type Option, None}
/// import gleam/string.{length}
///
/// pub fn register_count(
///   definition: Definition(String, Int),
/// ) -> Option(Application(String, Int)) {
///   create_application(length, definition:, describe: to_string)
/// }
///
/// pub fn count(
///   application: Application(String, Int),
///   key: StepKey,
///   text: String,
///   journal: Journal,
///   policy: WorkerPolicy,
/// ) -> Result(Progress(Int), Error(AgentError)) {
///   run_application_step(
///     application,
///     key:,
///     input: text,
///     journal:,
///     policy:,
///     override: None,
///   )
/// }
///
/// pub fn bind_count(
///   operation: Application(String, Int),
///   reference: AgentRef,
/// ) -> AgentBinding(services, String, Int) {
///   create_application_binding(operation, reference:)
/// }
///
/// pub fn add_count(
///   agent: Agent(services, input, String),
///   operation: Application(String, Int),
///   reference: AgentRef,
/// ) -> Agent(services, input, Int) {
///   agent |> apply(with: operation, reference:)
/// }
/// ```
pub fn apply(
  agent: Agent(services, input, middle),
  with application: Application(middle, output),
  reference reference: AgentRef,
) -> Agent(services, input, output) {
  let child = create_application_binding(application, reference:)
  add_stage(agent, child, definition: application.definition)
}

/// Follow a model with a named operation on its original input and parsed
/// response. Both arguments form one versioned journal input.
///
/// ### Combine the document and its model result <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/update_report.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef}
/// import dream_agent/agent.{type Agent}
/// import dream_agent/application.{type Application, update}
///
/// pub fn update_report(
///   writer: Agent(services, String, Int),
///   operation: Application(#(String, Int), String),
///   reference: AgentRef,
/// ) -> Agent(services, String, String) {
///   writer |> update(with: operation, reference:)
/// }
/// ```
pub fn update(
  agent: Agent(services, input, middle),
  with operation: Application(#(input, middle), output),
  reference reference: AgentRef,
) -> Agent(services, input, output) {
  let binding = create_application_binding(operation, reference:)
  let target = create_stage_target(binding, operation.definition)
  let definition = operation.definition
  let child = get_agent(binding)
  add_update_link(
    agent,
    Child(
      [target],
      fn() { require_choices(child) },
      fn(pair) { create_update_input(target, definition, pair) },
      fn(receipt) { parse_output(receipt.body, definition.output) },
    ),
  )
}

/// Run only on fresh admission. The effective stage memory policy also
/// covers presentation and serialization of the function result.
///
/// ### Record a named function <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/record_function.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef}
/// import dream_agent/agent.{type Agent, type AgentBinding}
/// import dream_agent/application.{
///   type Application, type Journal, type Progress, apply, create_application,
///   create_application_binding, run_application_step,
/// }
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/worker.{type WorkerPolicy}
/// import dream_agent/workflow.{type StepKey}
/// import dream_errors.{type Error}
/// import gleam/int.{to_string}
/// import gleam/option.{type Option, None}
/// import gleam/string.{length}
///
/// pub fn register_count(
///   definition: Definition(String, Int),
/// ) -> Option(Application(String, Int)) {
///   create_application(length, definition:, describe: to_string)
/// }
///
/// pub fn count(
///   application: Application(String, Int),
///   key: StepKey,
///   text: String,
///   journal: Journal,
///   policy: WorkerPolicy,
/// ) -> Result(Progress(Int), Error(AgentError)) {
///   run_application_step(
///     application,
///     key:,
///     input: text,
///     journal:,
///     policy:,
///     override: None,
///   )
/// }
///
/// pub fn bind_count(
///   operation: Application(String, Int),
///   reference: AgentRef,
/// ) -> AgentBinding(services, String, Int) {
///   create_application_binding(operation, reference:)
/// }
///
/// pub fn add_count(
///   agent: Agent(services, input, String),
///   operation: Application(String, Int),
///   reference: AgentRef,
/// ) -> Agent(services, input, Int) {
///   agent |> apply(with: operation, reference:)
/// }
/// ```
pub fn run_application_step(
  application: Application(input, output),
  key key: StepKey,
  input input: input,
  journal journal: Journal,
  policy policy: WorkerPolicy,
  override override: Option(MemoryBudget),
) -> Result(Progress(output), Error(AgentError)) {
  let definition = application.definition
  let invocation =
    Invocation(
      key,
      application.handler,
      definition.version,
      to_string(definition.input.encode(input)),
    )
  use admission <- try(journal.start(invocation))
  execute(admission, invocation, application, input, journal, policy, override)
}

fn create_update_input(target, definition: Definition(input, output), pair) {
  Send(Selected(target, definition.input.encode(pair)))
}

fn execute(
  admission,
  invocation,
  application,
  input,
  journal: Journal,
  policy,
  override,
) {
  case admission {
    Outstanding -> Ok(Waiting)
    Recorded(receipt) -> restore(receipt, invocation, application)
    Admitted ->
      run_fresh(invocation, application, input, journal, policy, override)
  }
}

fn run_fresh(
  invocation,
  application,
  input,
  journal: Journal,
  policy,
  override,
) {
  let operation = fn(item) { build_receipt(application, invocation, item) }
  case run_application(input, operation:, policy:, override:) {
    Error(reason) -> Ok(Interrupted(reason))
    Ok(receipt) -> {
      use progress <- try(restore(receipt, invocation, application))
      use Nil <- try(journal.save(receipt))
      Ok(progress)
    }
  }
}

fn build_receipt(application: Application(input, output), invocation, input) {
  let result = application.operation(input)
  Receipt(
    invocation,
    application.describe(result),
    to_string(application.definition.output.encode(result)),
  )
}

fn restore(
  receipt: Receipt,
  invocation: Invocation,
  application: Application(input, output),
) {
  case receipt.invocation == invocation {
    False ->
      Error(
        agent_error_to_dream_error(AgentError(
          Some(invocation.key.run),
          None,
          WorkflowFailed(WorkflowChanged(invocation.key.key)),
        )),
      )
    True -> {
      use result <- try(parse_output(
        receipt.body,
        application.definition.output,
      ))
      Ok(Applied(result))
    }
  }
}

@external(erlang, "dream_agent_application_ffi", "identify")
fn get_handler(operation: fn(input) -> output) -> Option(Handler)
