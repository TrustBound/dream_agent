//// Deterministic, local model exchanges for tests. An individual script
//// belongs to its creating process. No credentials, timer or network required.

import dream_agent/failure.{
  type ProviderFailure, ScriptExhausted, ScriptStopped, UnexpectedRequest,
}
import dream_agent/message.{AssistantText, ToolUse}
import dream_agent/outcome.{type Reason}
import dream_agent/provider.{
  type Capabilities, type Model, type ModelOptions, type ModelRequest,
  type ModelResponse, type Provider, EndOfTurn, Model, ModelResponse,
  ToolUseRequested, create_fixture_provider,
}
import dream_agent/usage.{type Usage}
import gleam/erlang/process.{
  type Down, type Pid, type Selector, type Subject, demonitor_process, monitor,
  new_selector, new_subject, receive_forever, select, select_specific_monitor,
  selector_receive_forever, self, send, spawn,
}
import gleam/function.{identity}
import gleam/json.{type Json}
import gleam/option.{None}

/// One exact request and its scripted response or provider failure.
pub type Exchange {
  /// A match consumes the exchange, including a scripted failure.
  Exchange(
    expected: ModelRequest,
    reply: Result(ModelResponse, ProviderFailure),
  )
}

/// Private test evidence delivered to a script's observer.
pub type ScriptEvent {
  /// The exact request, including requests that fail to match.
  Received(request: ModelRequest)
  /// The script ended. These expected exchanges were never consumed.
  Closed(pending: List(Exchange))
}

/// An isolated sequence shared by every adapter built from this handle.
pub opaque type Script {
  /// The process owns the remaining exchanges. The test owns its observations.
  Script(pid: Pid, inbox: Subject(Command))
}

type Command {
  Request(
    request: ModelRequest,
    reply: Subject(Result(ModelResponse, ProviderFailure)),
  )
  Stop
}

const provider_name = "dream_mock"

/// Create a model that routes to the scripted adapter.
///
/// ### Route to a local model <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/scripted_model.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/mock_model.{create_mock_model}
/// import dream_agent/provider.{type Model, ModelOptions}
///
/// pub fn scripted_model() -> Model {
///   create_mock_model(id: "orders", options: ModelOptions([]))
/// }
/// ```
pub fn create_mock_model(
  id id: String,
  options options: ModelOptions,
) -> Model {
  Model(provider_name, id, options)
}

/// Start an isolated script. Each request reaching it is sent to the supplied
/// private observer, even on a mismatch or after exhaustion. The observer can
/// contain sensitive test data. The script stops when its owner exits.
///
/// ### Use a private observer for a scripted provider <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/scenario.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/mock_model.{
///   type Exchange, type Script, type ScriptEvent, create_mock_provider,
///   start_script,
/// }
/// import dream_agent/provider.{type Capabilities, type Provider}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn scenario(
///   exchanges: List(Exchange),
///   observed: Subject(ScriptEvent),
///   describe: fn(String) -> Capabilities,
/// ) -> #(Script, Provider) {
///   let script = start_script(exchanges, observed:)
///   #(script, create_mock_provider(script, describe:))
/// }
/// ```
pub fn start_script(
  exchanges: List(Exchange),
  observed observed: Subject(ScriptEvent),
) -> Script {
  let ready = new_subject()
  let owner = self()
  let pid = spawn(fn() { start_fixture(owner, ready, observed, exchanges) })
  Script(pid, receive_forever(ready))
}

/// Build an ordinary provider using the test's capability description.
/// Requests must match the complete next expected value, including its
/// reference, options, messages and tools. A mismatch leaves it available.
///
/// ### Use a private observer for a scripted provider <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/scenario.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/mock_model.{
///   type Exchange, type Script, type ScriptEvent, create_mock_provider,
///   start_script,
/// }
/// import dream_agent/provider.{type Capabilities, type Provider}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn scenario(
///   exchanges: List(Exchange),
///   observed: Subject(ScriptEvent),
///   describe: fn(String) -> Capabilities,
/// ) -> #(Script, Provider) {
///   let script = start_script(exchanges, observed:)
///   #(script, create_mock_provider(script, describe:))
/// }
/// ```
pub fn create_mock_provider(
  script: Script,
  describe describe: fn(String) -> Capabilities,
) -> Provider {
  // The provider stores its adapter callback with the script it draws from.
  create_fixture_provider(
    name: provider_name,
    answer: run_reply(script, _),
    describe:,
  )
}

/// End a fixture explicitly. The observer receives Closed with any
/// unconsumed exchanges. Calls after shutdown return ScriptStopped.
///
/// ### Stop a script when the test is done <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/finish_fixture.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/mock_model.{type Script, stop_script}
///
/// pub fn finish_fixture(script: Script) -> Nil {
///   stop_script(script)
/// }
/// ```
pub fn stop_script(script: Script) -> Nil {
  let down =
    new_selector() |> select_specific_monitor(monitor(script.pid), identity)
  send(script.inbox, Stop)
  let _stopped = selector_receive_forever(down)
  Nil
}

/// Build a text reply with the test's own message ID and usage.
///
/// ### Expect a text response <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/final_exchange.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/mock_model.{type Exchange, Exchange, create_text_reply}
/// import dream_agent/provider.{type ModelRequest}
/// import dream_agent/usage.{type Usage}
///
/// pub fn final_exchange(expected: ModelRequest, usage: Usage) -> Exchange {
///   let response =
///     create_text_reply("Order shipped.", message_id: "answer", usage:)
///   Exchange(expected, Ok(response))
/// }
/// ```
pub fn create_text_reply(
  text: String,
  message_id message_id: String,
  usage usage: Usage,
) -> ModelResponse {
  ModelResponse(message_id, [AssistantText(text)], EndOfTurn, usage, None, None)
}

/// Build a proposal. Its call ID correlates a message and never dispatches a tool.
///
/// ### Script a tool proposal without running it <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/tool_exchange.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/mock_model.{type Exchange, Exchange, create_tool_reply}
/// import dream_agent/provider.{type ModelRequest}
/// import dream_agent/usage.{type Usage}
/// import gleam/json.{type Json}
///
/// pub fn tool_exchange(
///   expected: ModelRequest,
///   arguments: Json,
///   usage: Usage,
/// ) -> Exchange {
///   let response =
///     create_tool_reply(
///       name: "lookup",
///       arguments:,
///       call_id: "call",
///       message_id: "proposal",
///       usage:,
///     )
///   Exchange(expected, Ok(response))
/// }
/// ```
pub fn create_tool_reply(
  name name: String,
  arguments arguments: Json,
  call_id call_id: String,
  message_id message_id: String,
  usage usage: Usage,
) -> ModelResponse {
  ModelResponse(
    message_id,
    [ToolUse(call_id, name, arguments)],
    ToolUseRequested,
    usage,
    None,
    None,
  )
}

fn start_fixture(
  owner: Pid,
  ready: Subject(Subject(Command)),
  observed: Subject(ScriptEvent),
  exchanges: List(Exchange),
) -> Nil {
  let inbox = new_subject()
  let selector =
    new_selector()
    |> select(inbox)
    |> select_specific_monitor(monitor(owner), handle_owner_exit)
  send(ready, inbox)
  run_script(selector, observed, exchanges)
}

fn run_script(
  selector: Selector(Command),
  observed: Subject(ScriptEvent),
  exchanges: List(Exchange),
) -> Nil {
  case selector_receive_forever(selector) {
    Stop -> send(observed, Closed(exchanges))
    Request(request, reply) -> {
      send(observed, Received(request))
      let #(result, remaining) = match_exchange(request, exchanges)
      send(reply, result)
      run_script(selector, observed, remaining)
    }
  }
}

fn match_exchange(
  request: ModelRequest,
  exchanges: List(Exchange),
) -> #(Result(ModelResponse, ProviderFailure), List(Exchange)) {
  case exchanges {
    [] -> #(Error(ScriptExhausted), [])
    [Exchange(expected, reply), ..rest] if expected == request -> #(reply, rest)
    [Exchange(expected, _), ..] -> #(
      Error(UnexpectedRequest(expected.reference)),
      exchanges,
    )
  }
}

fn run_reply(
  script: Script,
  request: ModelRequest,
) -> Result(Result(ModelResponse, ProviderFailure), Reason) {
  Ok(run_exchange(script, request))
}

fn run_exchange(
  script: Script,
  request: ModelRequest,
) -> Result(ModelResponse, ProviderFailure) {
  let reply = new_subject()
  let watcher = monitor(script.pid)
  let selector =
    new_selector()
    |> select(reply)
    |> select_specific_monitor(watcher, handle_script_exit)
  send(script.inbox, Request(request, reply))
  let result = selector_receive_forever(selector)
  demonitor_process(watcher)
  result
}

fn handle_owner_exit(_down: Down) -> Command {
  Stop
}

fn handle_script_exit(_down: Down) -> Result(ModelResponse, ProviderFailure) {
  Error(ScriptStopped)
}
