//// Reduce a single Messages response. Tool fragments are private data until
//// an explicit tool stop, complete inputs and a terminal event all agree.

import dream_agent/failure.{
  type ProviderFailure, CredentialsRejected, InvalidProviderData, Overloaded,
  RateLimited, ResponseUnreadable, StreamRejected,
}
import dream_agent/internal/anthropic/binding.{
  type Endpoint, create_redacted_part, create_signed_part,
}
import dream_agent/internal/anthropic/events.{
  type Block, type Counts, type Event, type Fragment, Arguments, Begin, Call,
  Close, Finish, Fragment, Ping, Problem, Redacted, Signature, Start, Summary,
  Text, Thinking, Update, Words, parse_event,
}
import dream_agent/internal/provider/value.{build_object_decoder}
import dream_agent/message.{type AssistantPart, AssistantText, ToolUse}
import dream_agent/provider.{
  type ModelEvent, type ModelResponse, type ServerEvent, type StopReason,
  type StreamStep, ContextFull, EndOfTurn, ModelRefused, ModelResponse,
  OutputTokensReached, PausedByProvider, Reading, ResponseReady,
  SchemaEnforcementFailed, StopSequenceReached, TextDelta, ToolInputDelta,
  ToolUseRequested,
}
import dream_agent/usage.{type Usage, Usage}
import gleam/erlang/process.{type Subject, send}
import gleam/json.{type Json, object, parse}
import gleam/list.{filter_map, length, reverse, try_map, unique}
import gleam/option.{type Option, None, Some, unwrap}
import gleam/result.{map_error, try}
import gleam/string.{concat}

pub opaque type State {
  State(
    events: Subject(ModelEvent),
    endpoint: Endpoint,
    message: Option(Message),
  )
}

type Message {
  Message(id: String, usage: Usage, index: Int, parts: List(Part), stage: Stage)
}

type Stage {
  Between
  Collecting(chunks: List(String))
  Bound(part: AssistantPart)
  Writing(chunks: List(String))
  Calling(id: String, name: String, chunks: List(String))
  Ending(reason: Option(String))
}

type Part {
  Complete(part: AssistantPart)
  Proposed(id: String, name: String, chunks: List(String))
  Interrupted
}

type Progress =
  Result(StreamStep(State, ModelResponse), ProviderFailure)

pub fn create_state(events: Subject(ModelEvent), endpoint: Endpoint) -> State {
  State(events, endpoint, None)
}

pub fn apply_event(state: State, event: ServerEvent) -> Progress {
  use decoded <- try(parse_event(event))
  route_event(state, decoded)
}

pub fn route_event(state: State, decoded: Event) -> Progress {
  case decoded {
    Ping -> Ok(Reading(state))
    Problem(code, message) -> Error(create_failure(code, message))
    _ -> apply_message(state, decoded)
  }
}

fn create_failure(code: String, message: String) -> ProviderFailure {
  case code {
    "overloaded_error" -> Overloaded
    "rate_limit_error" -> RateLimited(None)
    "authentication_error" -> CredentialsRejected
    _ -> StreamRejected(code, message)
  }
}

fn apply_message(state: State, event: Event) -> Progress {
  case state.message, event {
    None, Start(id, usage) ->
      build_progress(state, Message(id, usage, 0, [], Between))
    Some(message), Begin(index, block) ->
      apply_start(state, message, index, block)
    Some(message), Fragment(index, piece) ->
      apply_fragment(state, message, index, piece)
    Some(message), Close(index, incomplete) ->
      apply_close(state, message, index, incomplete)
    Some(message), Update(reason, counts) ->
      apply_update(state, message, reason, counts)
    Some(message), Finish -> build_response(message)
    _, _ -> Error(ResponseUnreadable("Unexpected message event"))
  }
}

fn build_progress(state: State, message: Message) -> Progress {
  Ok(Reading(State(..state, message: Some(message))))
}

fn apply_start(
  state: State,
  message: Message,
  index: Int,
  block: Block,
) -> Progress {
  case message.stage, message.index == index {
    Between, True ->
      build_progress(
        state,
        Message(..message, stage: block_to_stage(block, state.endpoint)),
      )
    _, _ -> Error(ResponseUnreadable("Unexpected content start"))
  }
}

fn block_to_stage(block: Block, endpoint: Endpoint) -> Stage {
  case block {
    Thinking -> Collecting([])
    Redacted(data) -> Bound(create_redacted_part(data, endpoint))
    Text(text) -> Writing([text])
    Call(id, name) -> Calling(id, name, [])
  }
}

fn apply_fragment(
  state: State,
  message: Message,
  index: Int,
  piece: Fragment,
) -> Progress {
  case index == message.index {
    True -> add_fragment(state, message, piece)
    False -> Error(ResponseUnreadable("Wrong content index"))
  }
}

fn add_fragment(state: State, message: Message, piece: Fragment) -> Progress {
  case message.stage, piece {
    Collecting(chunks), Summary(text) ->
      build_progress(
        state,
        Message(..message, stage: Collecting([text, ..chunks])),
      )
    Collecting(chunks), Signature(signature) ->
      build_progress(
        state,
        Message(
          ..message,
          stage: Bound(create_signed_part(
            concat(reverse(chunks)),
            signature,
            state.endpoint,
          )),
        ),
      )
    Writing(chunks), Words(text) ->
      add_delta(state, message, Writing([text, ..chunks]), TextDelta(text))
    Calling(id, name, chunks), Arguments(input) ->
      add_delta(
        state,
        message,
        Calling(id, name, [input, ..chunks]),
        ToolInputDelta(id, input),
      )
    _, _ -> Error(ResponseUnreadable("Unexpected content delta"))
  }
}

fn add_delta(
  state: State,
  message: Message,
  stage: Stage,
  delta: ModelEvent,
) -> Progress {
  send(state.events, delta)
  build_progress(state, Message(..message, stage:))
}

fn apply_close(
  state: State,
  message: Message,
  index: Int,
  incomplete: Bool,
) -> Progress {
  case index == message.index {
    True -> add_part(state, message, incomplete)
    False -> Error(ResponseUnreadable("Wrong completed content index"))
  }
}

fn add_part(state: State, message: Message, incomplete: Bool) -> Progress {
  use part <- try(stage_to_part(message.stage, incomplete))
  build_progress(
    state,
    Message(..message, stage: Between, index: message.index + 1, parts: [
      part,
      ..message.parts
    ]),
  )
}

fn stage_to_part(
  stage: Stage,
  incomplete: Bool,
) -> Result(Part, ProviderFailure) {
  case stage, incomplete {
    Writing(_), True
    | Calling(_, _, _), True
    | Collecting(_), True
    | Bound(_), True
    -> Ok(Interrupted)
    Collecting(_), False ->
      Error(ResponseUnreadable("Missing thinking signature"))
    Bound(part), False -> Ok(Complete(part))
    Writing(chunks), False ->
      Ok(Complete(AssistantText(concat(reverse(chunks)))))
    Calling(id, name, chunks), False -> Ok(Proposed(id, name, chunks))
    _, _ -> Error(ResponseUnreadable("Missing content start"))
  }
}

fn apply_update(
  state: State,
  message: Message,
  reason: Option(String),
  counts: Counts,
) -> Progress {
  use stage <- try(validate_stop(message.stage, reason))
  let usage = apply_counts(message.usage, counts)
  build_progress(state, Message(..message, usage:, stage:))
}

fn validate_stop(
  stage: Stage,
  reason: Option(String),
) -> Result(Stage, ProviderFailure) {
  case stage, reason {
    Between, _ | Ending(None), _ -> Ok(Ending(reason))
    Ending(Some(previous)), Some(value) if previous != value ->
      Error(ResponseUnreadable("Conflicting stop reasons"))
    Ending(_), _ -> Ok(stage)
    _, _ -> Error(ResponseUnreadable("Unfinished content block"))
  }
}

fn apply_counts(usage: Usage, counts: Counts) -> Usage {
  Usage(
    ..usage,
    input_tokens: unwrap(counts.input, usage.input_tokens),
    output_tokens: counts.output,
    cache_read_tokens: unwrap(counts.reads, usage.cache_read_tokens),
    cache_write_tokens: unwrap(counts.writes, usage.cache_write_tokens),
  )
}

fn build_response(message: Message) -> Progress {
  case message.stage {
    Ending(Some(reason)) -> build_receipt(message, reason)
    _ -> Error(ResponseUnreadable("Missing stop reason"))
  }
}

fn build_receipt(message: Message, reason: String) -> Progress {
  use stop <- try(parse_stop(reason))
  use #(parts, uses) <- try(build_parts(reverse(message.parts), stop))
  let usage = Usage(..message.usage, tool_uses: uses)
  Ok(ResponseReady(ModelResponse(message.id, parts, stop, usage, None, None)))
}

fn parse_stop(reason: String) -> Result(StopReason, ProviderFailure) {
  case reason {
    "end_turn" -> Ok(EndOfTurn)
    "stop_sequence" -> Ok(StopSequenceReached)
    "tool_use" -> Ok(ToolUseRequested)
    "max_tokens" -> Ok(OutputTokensReached)
    "model_context_window_exceeded" -> Ok(ContextFull)
    "refusal" -> Ok(ModelRefused)
    "schema_enforcement_failed" -> Ok(SchemaEnforcementFailed)
    "pause_turn" -> Ok(PausedByProvider)
    _ -> Error(ResponseUnreadable("Unknown stop reason"))
  }
}

fn build_parts(
  parts: List(Part),
  stop: StopReason,
) -> Result(#(List(AssistantPart), Int), ProviderFailure) {
  case stop {
    ToolUseRequested -> build_proposals(parts)
    EndOfTurn | StopSequenceReached -> build_complete_parts(parts)
    _ -> Ok(#(filter_map(parts, find_complete_part), 0))
  }
}

fn build_complete_parts(
  parts: List(Part),
) -> Result(#(List(AssistantPart), Int), ProviderFailure) {
  let complete = filter_map(parts, find_complete_part)
  case length(complete) == length(parts) {
    True -> Ok(#(complete, 0))
    False -> Error(ResponseUnreadable("Incomplete turn or missing tool stop"))
  }
}

fn find_complete_part(part: Part) -> Result(AssistantPart, Nil) {
  case part {
    Complete(part) -> Ok(part)
    _ -> Error(Nil)
  }
}

fn build_proposals(
  parts: List(Part),
) -> Result(#(List(AssistantPart), Int), ProviderFailure) {
  let calls = filter_map(parts, find_id)
  use _ <- try(validate_calls(calls))
  use complete <- try(try_map(parts, part_to_assistant))
  Ok(#(complete, length(calls)))
}

fn validate_calls(calls: List(String)) -> Result(Nil, ProviderFailure) {
  case calls, unique(calls) == calls {
    [_, ..], True -> Ok(Nil)
    _, _ -> Error(ResponseUnreadable("Missing or ambiguous tool call"))
  }
}

fn find_id(part: Part) -> Result(String, Nil) {
  case part {
    Proposed(id, _, _) -> Ok(id)
    _ -> Error(Nil)
  }
}

fn part_to_assistant(part: Part) -> Result(AssistantPart, ProviderFailure) {
  case part {
    Complete(part) -> Ok(part)
    Proposed(id, name, chunks) -> build_proposal(id, name, chunks)
    Interrupted -> Error(ResponseUnreadable("Incomplete tool turn"))
  }
}

fn build_proposal(
  id: String,
  name: String,
  chunks: List(String),
) -> Result(AssistantPart, ProviderFailure) {
  use arguments <- try(parse_arguments(chunks))
  Ok(ToolUse(id, name, arguments))
}

fn parse_arguments(chunks: List(String)) -> Result(Json, ProviderFailure) {
  case chunks {
    [] -> Ok(object([]))
    _ ->
      parse(concat(reverse(chunks)), build_object_decoder())
      |> map_error(InvalidProviderData)
  }
}
