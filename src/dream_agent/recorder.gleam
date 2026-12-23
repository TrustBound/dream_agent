//// One neutral recording per test. The owner starts and closes the recorder.
//// A live call runs in its caller. Playback never invokes the live function.

import dream_agent/failure.{type ProviderFailure}
import dream_agent/internal/recorder/matching.{
  type Key, type Origin, Incoming, Saved, create_key, create_mismatch,
}
import dream_agent/internal/recorder/recording.{
  type Entry, create_entry, deserialize_entries, serialize_entries,
}
import dream_agent/message.{type Message}
import dream_agent/outcome.{
  type Reason, PlaybackExhausted, PlaybackKeyConflict, PlaybackStopped,
  RealModelCallRefused,
}
import dream_agent/protection.{type Secrets}
import dream_agent/provider.{
  type Capabilities, type ModelRequest, type ModelResponse, type Provider,
  type ToolDefinition, create_fixture_provider,
}
import gleam/erlang/process.{
  type Down, type Monitor, type Pid, type Selector, type Subject,
  demonitor_process, monitor, new_selector, new_subject, receive_forever, select,
  select_specific_monitor, selector_receive_forever, self, send, spawn,
}
import gleam/json.{type DecodeError}
import gleam/list.{last, map, reverse, try_map}
import gleam/result.{map_error, try}

/// Select how a test obtains model responses.
pub type Mode {
  /// Gather completed exchanges and write a new recording on explicit stop.
  Record
  /// Read and validate the complete file before the first request.
  Playback(match: Match)
  /// Run live without reading or writing any recording.
  Passthrough
}

/// Choose the request fields explicitly for every playback.
pub type Match {
  /// Match each complete message and tool definition in order.
  MessagesAndTools
  /// Compare only the last message, including its role and parts.
  LastMessageOnly
}

/// A model failure is itself a recordable outcome.
pub type Answer =
  Result(ModelResponse, ProviderFailure)

/// Keep lifecycle failures distinct from provider outcomes.
pub type RecordingFault {
  /// The operating system could not read the selected path.
  ReadFailed(code: String)
  /// The operating system could not write the selected path.
  WriteFailed(code: String)
  /// The document does not describe a recording. Keep details private.
  InvalidRecording(reason: DecodeError)
  /// Redaction would merge different object keys.
  SecretKeyConflict
  /// The next exchange stays available. The reason gives safe positions.
  WrongRequest(reason: Reason)
  /// No recorded outcome remains.
  RecordingExhausted
  /// The owner has exited or the recorder is closed.
  RecorderStopped
  /// The provider answered but the recorder stopped before saving it.
  Interrupted(answer: Answer, reason: RecordingFault)
}

/// Share the handle only inside the test. It belongs to its starting process.
pub opaque type Recorder {
  /// No provider or sender is stored in the recorder.
  Recorder(pid: Pid, inbox: Subject(Command))
}

type Session {
  Session(mode: Source, entries: List(Entry))
}

type Source {
  Saving(path: String, secrets: Secrets)
  Playing(
    selection: Match,
    secrets: Secrets,
    position: Int,
    exchanges: List(Exchange),
  )
  Passing
}

type Exchange {
  Exchange(key: Key, answer: Answer)
}

type Input {
  Input(messages: List(Message), tools: List(ToolDefinition))
}

type Plan {
  Capture
  UseLive
  UseAnswer(Answer)
}

type Command {
  Prepare(Input, Subject(Result(Plan, Reason)))
  Save(entry: Entry, reply: Subject(Result(Nil, RecordingFault)))
  Close(Subject(Result(Nil, RecordingFault)))
  OwnerExited
}

/// Open a recording with explicit mode and scope. Only playback reads a file.
/// A mismatch never consumes an exchange. The closest remaining exchange has
/// the fewest changed or missing positions, with ties in recording order.
///
/// ### Choose which fields playback checks <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/playback_mode.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/recorder.{type Mode, MessagesAndTools, Playback}
///
/// pub fn playback_mode() -> Mode {
///   Playback(MessagesAndTools)
/// }
/// ```
///
///
/// ### Select a recording mode explicitly <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recorded_call.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/protection.{type Secrets}
/// import dream_agent/provider.{type ModelRequest}
/// import dream_agent/recorder.{
///   type Answer, type Mode, type RecordingFault, run_recorded, start_recorder,
///   stop_recorder,
/// }
/// import gleam/result.{try}
///
/// pub fn recorded_call(
///   request: ModelRequest,
///   live: fn(ModelRequest) -> Answer,
///   file path: String,
///   mode selected: Mode,
///   secrets secrets: Secrets,
/// ) -> Result(Answer, RecordingFault) {
///   use active <- try(start_recorder(file: path, mode: selected, secrets:))
///   let outcome = run_recorded(request, active, live:)
///   use Nil <- try(stop_recorder(active))
///   outcome
/// }
/// ```
pub fn start_recorder(
  file path: String,
  mode mode: Mode,
  secrets secrets: Secrets,
) -> Result(Recorder, RecordingFault) {
  use session <- try(load_session(path, mode, secrets))
  let ready = new_subject()
  let owner = self()
  let pid = spawn(fn() { start_session(session, owner, ready) })
  Ok(Recorder(pid, receive_forever(ready)))
}

/// Register a playback-only provider. No live sender is accepted.
/// Record and Passthrough refuse model calls through this provider.
///
/// ### Serve a recording without a live fallback <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/playback_provider.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/provider.{type Capabilities, type Provider}
/// import dream_agent/recorder.{type Recorder, create_playback_provider}
///
/// pub fn playback_provider(
///   active: Recorder,
///   describe: fn(String) -> Capabilities,
/// ) -> Provider {
///   create_playback_provider(active, name: "example", describe:)
/// }
/// ```
pub fn create_playback_provider(
  recorder: Recorder,
  name name: String,
  describe describe: fn(String) -> Capabilities,
) -> Provider {
  // The fixture stores its recorder for subsequent requests.
  create_fixture_provider(name:, answer: run_playback(_, recorder), describe:)
}

/// Return the recorded outcome or call the live function in this caller.
/// The inner result preserves provider failures. The outer result describes
/// recorder failures. Complete all calls before closing the recorder.
///
/// ### Select a recording mode explicitly <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recorded_call.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/protection.{type Secrets}
/// import dream_agent/provider.{type ModelRequest}
/// import dream_agent/recorder.{
///   type Answer, type Mode, type RecordingFault, run_recorded, start_recorder,
///   stop_recorder,
/// }
/// import gleam/result.{try}
///
/// pub fn recorded_call(
///   request: ModelRequest,
///   live: fn(ModelRequest) -> Answer,
///   file path: String,
///   mode selected: Mode,
///   secrets secrets: Secrets,
/// ) -> Result(Answer, RecordingFault) {
///   use active <- try(start_recorder(file: path, mode: selected, secrets:))
///   let outcome = run_recorded(request, active, live:)
///   use Nil <- try(stop_recorder(active))
///   outcome
/// }
/// ```
pub fn run_recorded(
  request: ModelRequest,
  recorder: Recorder,
  live live: fn(ModelRequest) -> Answer,
) -> Result(Answer, RecordingFault) {
  use plan <- try(get_plan(request, recorder) |> map_error(reason_to_fault))
  run_plan(plan, request, recorder, live)
}

/// Watch the recorder's lifetime from an independent test driver.
/// The watcher receives a down signal even if the owner exits without stopping.
///
/// ### Monitor cleanup from another process <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/watch_recording.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/recorder.{type Recorder, create_monitor}
/// import gleam/erlang/process.{
///   type Down, type Selector, new_selector, select_specific_monitor,
/// }
/// import gleam/function.{identity}
///
/// pub fn watch_recording(active: Recorder) -> Selector(Down) {
///   new_selector() |> select_specific_monitor(create_monitor(active), identity)
/// }
/// ```
pub fn create_monitor(recorder: Recorder) -> Monitor {
  monitor(recorder.pid)
}

/// Stop the recorder. Record mode writes the complete file in completion
/// order. Stop explicitly and check this result before leaving the test.
///
/// ### Select a recording mode explicitly <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recorded_call.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/protection.{type Secrets}
/// import dream_agent/provider.{type ModelRequest}
/// import dream_agent/recorder.{
///   type Answer, type Mode, type RecordingFault, run_recorded, start_recorder,
///   stop_recorder,
/// }
/// import gleam/result.{try}
///
/// pub fn recorded_call(
///   request: ModelRequest,
///   live: fn(ModelRequest) -> Answer,
///   file path: String,
///   mode selected: Mode,
///   secrets secrets: Secrets,
/// ) -> Result(Answer, RecordingFault) {
///   use active <- try(start_recorder(file: path, mode: selected, secrets:))
///   let outcome = run_recorded(request, active, live:)
///   use Nil <- try(stop_recorder(active))
///   outcome
/// }
/// ```
pub fn stop_recorder(recorder: Recorder) -> Result(Nil, RecordingFault) {
  run_command(recorder, Close, RecorderStopped)
}

fn run_playback(
  request: ModelRequest,
  recorder: Recorder,
) -> Result(Answer, Reason) {
  use plan <- try(get_plan(request, recorder))
  case plan {
    UseAnswer(answer) -> Ok(answer)
    UseLive | Capture -> Error(RealModelCallRefused)
  }
}

fn get_plan(request: ModelRequest, recorder: Recorder) -> Result(Plan, Reason) {
  let input = Input(request.messages, request.tools)
  run_command(recorder, Prepare(input, _), PlaybackStopped)
}

fn reason_to_fault(reason: Reason) -> RecordingFault {
  case reason {
    PlaybackStopped -> RecorderStopped
    PlaybackExhausted -> RecordingExhausted
    PlaybackKeyConflict -> SecretKeyConflict
    _ -> WrongRequest(reason)
  }
}

fn run_plan(
  plan: Plan,
  request: ModelRequest,
  recorder: Recorder,
  live: fn(ModelRequest) -> Answer,
) -> Result(Answer, RecordingFault) {
  case plan {
    UseLive -> Ok(live(request))
    UseAnswer(answer) -> Ok(answer)
    Capture -> save_answer(recorder, request, live(request))
  }
}

fn load_session(
  path: String,
  mode: Mode,
  secrets: Secrets,
) -> Result(Session, RecordingFault) {
  case mode {
    Record -> Ok(Session(Saving(path, secrets), []))
    Playback(selection) -> load_file(path, selection, secrets)
    Passthrough -> Ok(Session(Passing, []))
  }
}

fn load_file(
  path: String,
  selection: Match,
  secrets: Secrets,
) -> Result(Session, RecordingFault) {
  use bytes <- try(load_bytes(path) |> map_error(ReadFailed))
  use entries <- try(deserialize_entries(bytes) |> map_error(InvalidRecording))
  // The list callback keeps the same projection for the complete fixture.
  use exchanges <- try(try_map(entries, create_exchange(_, selection, secrets)))
  Ok(Session(Playing(selection, secrets, 1, exchanges), []))
}

fn create_exchange(
  entry: Entry,
  selection: Match,
  secrets: Secrets,
) -> Result(Exchange, RecordingFault) {
  use key <- try(
    build_key(Input(entry.messages, entry.tools), selection, secrets, Saved)
    |> map_error(reason_to_fault),
  )
  Ok(Exchange(key, entry.reply))
}

fn build_key(
  input: Input,
  selection: Match,
  secrets: Secrets,
  origin: Origin,
) -> Result(Key, Reason) {
  let selected = case selection {
    MessagesAndTools -> input
    LastMessageOnly -> Input(get_last_messages(input.messages), [])
  }
  create_key(selected.messages, selected.tools, secrets, origin)
  |> map_error(create_playback_conflict)
}

fn get_last_messages(messages: List(Message)) -> List(Message) {
  case last(messages) {
    Ok(message) -> [message]
    Error(Nil) -> []
  }
}

fn start_session(
  session: Session,
  owner: Pid,
  ready: Subject(Subject(Command)),
) -> Nil {
  let inbox = new_subject()
  let selector =
    new_selector()
    |> select(inbox)
    |> select_specific_monitor(monitor(owner), handle_owner_exit)
  send(ready, inbox)
  run_session(selector, session)
}

fn run_session(selector: Selector(Command), session: Session) -> Nil {
  case selector_receive_forever(selector) {
    OwnerExited -> Nil
    Close(reply) -> send(reply, save_session(session))
    Prepare(input, reply) ->
      run_session(selector, handle_plan(session, input, reply))
    Save(entry, reply) ->
      run_session(selector, handle_entry(session, entry, reply))
  }
}

fn handle_plan(
  session: Session,
  input: Input,
  reply: Subject(Result(Plan, Reason)),
) -> Session {
  case session.mode {
    Saving(..) -> apply_plan(session, reply, Ok(Capture))
    Passing -> apply_plan(session, reply, Ok(UseLive))
    Playing(_, _, _, []) -> apply_plan(session, reply, Error(PlaybackExhausted))
    Playing(selection, secrets, position, [first, ..rest]) ->
      handle_match(
        session,
        reply,
        first.answer,
        Playing(selection, secrets, position + 1, rest),
        match_input(input, selection, secrets, position, first, rest),
      )
  }
}

fn match_input(
  input: Input,
  selection: Match,
  secrets: Secrets,
  position: Int,
  first: Exchange,
  rest: List(Exchange),
) -> Result(Nil, Reason) {
  use actual <- try(build_key(input, selection, secrets, Incoming))
  case actual == first.key {
    True -> Ok(Nil)
    False ->
      Error(create_mismatch(actual, first.key, map(rest, get_key), position))
  }
}

fn get_key(exchange: Exchange) -> Key {
  exchange.key
}

fn handle_match(
  session: Session,
  reply: Subject(Result(Plan, Reason)),
  answer: Answer,
  next: Source,
  result: Result(Nil, Reason),
) -> Session {
  case result {
    Ok(Nil) -> apply_plan(Session(next, []), reply, Ok(UseAnswer(answer)))
    Error(reason) -> apply_plan(session, reply, Error(reason))
  }
}

fn apply_plan(
  session: Session,
  reply: Subject(Result(Plan, Reason)),
  plan: Result(Plan, Reason),
) -> Session {
  send(reply, plan)
  session
}

fn handle_entry(
  session: Session,
  entry: Entry,
  reply: Subject(Result(Nil, RecordingFault)),
) -> Session {
  send(reply, Ok(Nil))
  Session(..session, entries: [entry, ..session.entries])
}

fn save_answer(
  recorder: Recorder,
  request: ModelRequest,
  answer: Answer,
) -> Result(Answer, RecordingFault) {
  case
    run_command(
      recorder,
      Save(create_entry(request, answer), _),
      RecorderStopped,
    )
  {
    Ok(Nil) -> Ok(answer)
    Error(reason) -> Error(Interrupted(answer, reason))
  }
}

fn save_session(session: Session) -> Result(Nil, RecordingFault) {
  case session.mode {
    Saving(path, secrets) -> save_file(path, secrets, reverse(session.entries))
    Playing(..) | Passing -> Ok(Nil)
  }
}

fn save_file(
  path: String,
  secrets: Secrets,
  entries: List(Entry),
) -> Result(Nil, RecordingFault) {
  use bytes <- try(
    apply_secrets(serialize_entries(entries), secrets)
    |> map_error(create_conflict),
  )
  use _checked <- try(deserialize_entries(bytes) |> map_error(InvalidRecording))
  save_bytes(path, bytes) |> map_error(WriteFailed)
}

fn run_command(
  recorder: Recorder,
  command: fn(Subject(Result(value, failure))) -> Command,
  closed: failure,
) -> Result(value, failure) {
  let reply = new_subject()
  let watcher = create_monitor(recorder)
  let selector =
    new_selector()
    |> select(reply)
    // The selector stores the typed exit response for this command.
    |> select_specific_monitor(watcher, handle_recorder_exit(_, closed))
  send(recorder.inbox, command(reply))
  let result = selector_receive_forever(selector)
  demonitor_process(watcher)
  result
}

fn create_playback_conflict(_reason: Nil) -> Reason {
  PlaybackKeyConflict
}

fn create_conflict(_reason: Nil) -> RecordingFault {
  SecretKeyConflict
}

fn handle_owner_exit(_down: Down) -> Command {
  OwnerExited
}

fn handle_recorder_exit(
  _down: Down,
  closed: failure,
) -> Result(value, failure) {
  Error(closed)
}

@external(erlang, "dream_agent_recording_ffi", "load_bytes")
fn load_bytes(path: String) -> Result(BitArray, String)

@external(erlang, "dream_agent_recording_ffi", "save_bytes")
fn save_bytes(path: String, bytes: BitArray) -> Result(Nil, String)

@external(erlang, "dream_agent_recording_ffi", "apply_secrets")
fn apply_secrets(document: String, secrets: Secrets) -> Result(BitArray, Nil)
