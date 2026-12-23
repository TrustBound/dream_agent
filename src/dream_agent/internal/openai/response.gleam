//// Check streamed output against the final provider snapshot before exposing calls.

import dream_agent/failure.{
  type ProviderFailure, InvalidProviderData, RateLimited, ResponseFailed,
  ResponseUnreadable, StreamRejected,
}
import dream_agent/internal/openai/binding.{create_part, provider_name}
import dream_agent/internal/openai/events.{
  type Channel, type Counts, type Event, type Header, type Item, type Part,
  type Response, Added, Advanced, Arguments, Closed, Complete, Created, Delta,
  Failed, Finished, Function, Input, Interrupted, Message, Problem, Progress,
  Refusal, Refused, Summary, SummaryItem, SummaryText, Text, Words, parse_event,
}
import dream_agent/internal/provider/value.{build_object_decoder}
import dream_agent/message.{type AssistantPart, AssistantText, ToolUse}
import dream_agent/provider.{
  type ModelEvent, type ModelResponse, type ServerEvent, type StopReason,
  type StreamStep, EndOfTurn, ModelRefused, ModelResponse, OutputTokensReached,
  ProviderState, Reading, ReasoningDelta, ResponseIncomplete, ResponseReady,
  TextDelta, ToolInputDelta, ToolUseRequested,
}
import dream_agent/usage.{type Usage, Usage}
import gleam/dict.{
  type Dict, from_list, get, has_key, insert, new, size, to_list, upsert,
}
import gleam/erlang/process.{type Subject, send}
import gleam/json.{parse}
import gleam/list.{
  all, any, filter_map, flat_map, flatten, index_map, length, map, reverse,
  try_each, try_map, unique,
}
import gleam/option.{type Option, None, Some, unwrap}
import gleam/result.{map_error, try}
import gleam/string.{concat}

pub opaque type State {
  State(
    events: Subject(ModelEvent),
    id: Option(String),
    slots: Dict(Int, Slot),
    binding: Option(Binding),
  )
}

type Binding {
  Binding(scope: String, sources: List(String))
}

type Slot {
  Collecting(header: Header, chunks: Dict(Channel, List(String)))
  Sealed(item: Item)
}

type Step =
  Result(StreamStep(State, ModelResponse), ProviderFailure)

pub fn create_state(events: Subject(ModelEvent)) -> State {
  State(events, None, new(), None)
}

pub fn create_bound_state(
  events: Subject(ModelEvent),
  scope: String,
  sources: List(String),
) -> State {
  State(events, None, new(), Some(Binding(scope, sources)))
}

pub fn apply_event(state: State, event: ServerEvent) -> Step {
  use value <- try(parse_event(event))
  route_event(state, value)
}

fn route_event(state: State, event: Event) -> Step {
  case event {
    Problem(Some("rate_limit_exceeded"), _) -> Error(RateLimited(None))
    Problem(code, message) -> Error(StreamRejected(unwrap(code, ""), message))
    Created(id) -> start_response(state, id)
    _ -> handle_response(state, event)
  }
}

fn start_response(state: State, id: String) -> Step {
  case state.id, id {
    None, "" -> Error(ResponseUnreadable("Missing response ID"))
    None, _ -> Ok(Reading(State(..state, id: Some(id))))
    Some(_), _ -> Error(ResponseUnreadable("Duplicate response start"))
  }
}

fn handle_response(state: State, event: Event) -> Step {
  case state.id {
    None -> Error(ResponseUnreadable("Missing response start"))
    Some(id) -> apply_progress(state, id, event)
  }
}

fn apply_progress(state: State, id: String, event: Event) -> Step {
  case event {
    Progress -> Ok(Reading(state))
    Advanced(current) if current == id -> Ok(Reading(state))
    Added(index, header) -> add_item(state, index, header)
    Delta(index, key, channel, value) ->
      apply_delta(state, index, key, channel, value)
    Closed(index, item) -> handle_close(state, index, item)
    Finished(response) if response.id == id -> build_response(state, response)
    Failed(current, code, message) if current == id ->
      Error(ResponseFailed(id, code, message))
    _ -> Error(ResponseUnreadable("Unexpected response identity"))
  }
}

fn add_item(state: State, index: Int, header: Header) -> Step {
  case has_key(state.slots, index) {
    True -> Error(ResponseUnreadable("Duplicate output position"))
    False -> set_slot(state, index, Collecting(header, new()))
  }
}

fn set_slot(state: State, index: Int, slot: Slot) -> Step {
  Ok(Reading(State(..state, slots: insert(state.slots, index, slot))))
}

fn apply_delta(
  state: State,
  index: Int,
  id: String,
  channel: Channel,
  value: String,
) -> Step {
  case get(state.slots, index) {
    Ok(Collecting(header, chunks)) if header.id == id -> {
      use signal <- try(build_signal(header, channel, value))
      send(state.events, signal)
      let updated = upsert(chunks, channel, add_chunk(_, value))
      set_slot(state, index, Collecting(header, updated))
    }
    Error(Nil) | Ok(_) ->
      Error(ResponseUnreadable("Delta outside the matching item"))
  }
}

fn add_chunk(chunks: Option(List(String)), value: String) -> List(String) {
  [value, ..unwrap(chunks, [])]
}

fn build_signal(
  header: Header,
  channel: Channel,
  value: String,
) -> Result(ModelEvent, ProviderFailure) {
  case header, channel {
    SummaryItem(_), SummaryText(_) -> Ok(ReasoningDelta(value))
    Function(_, call, _), Arguments -> Ok(ToolInputDelta(call, value))
    Message(_), Text(_) | Message(_), Refusal(_) -> Ok(TextDelta(value))
    _, _ -> Error(ResponseUnreadable("Delta for a different output kind"))
  }
}

fn handle_close(state: State, index: Int, item: Item) -> Step {
  case get(state.slots, index) {
    Ok(Collecting(header, chunks)) if header == item.header -> {
      use Nil <- try(validate_chunks(item, chunks))
      set_slot(state, index, Sealed(item))
    }
    Error(Nil) | Ok(_) ->
      Error(ResponseUnreadable("Unexpected output item closure"))
  }
}

fn validate_chunks(
  item: Item,
  chunks: Dict(Channel, List(String)),
) -> Result(Nil, ProviderFailure) {
  let content = from_list(index_map(item.parts, part_to_channel))
  try_each(to_list(chunks), validate_channel(_, content))
}

fn part_to_channel(part: Part, index: Int) -> #(Channel, String) {
  #(get_channel(part, index), get_value(part))
}

fn get_channel(part: Part, index: Int) -> Channel {
  case part {
    Summary(_) -> SummaryText(index)
    Input(_) -> Arguments
    Words(_) -> Text(index)
    Refused(_) -> Refusal(index)
  }
}

fn get_value(part: Part) -> String {
  case part {
    Summary(value) | Input(value) | Words(value) | Refused(value) -> value
  }
}

fn validate_channel(
  entry: #(Channel, List(String)),
  content: Dict(Channel, String),
) -> Result(Nil, ProviderFailure) {
  case get(content, entry.0) == Ok(concat(reverse(entry.1))) {
    True -> Ok(Nil)
    False -> Error(ResponseUnreadable("Stream fragments disagree with output"))
  }
}

fn build_response(state: State, response: Response) -> Step {
  use Nil <- try(validate_output(state, response.output))
  use #(stop, parts, calls) <- try(build_parts(response))
  use usage <- try(build_usage(response.counts, calls))
  let held = case state.binding, response.finish {
    Some(binding), Complete ->
      Some(ProviderState(
        provider_name,
        binding.scope,
        response.id,
        binding.sources,
      ))
    _, _ -> None
  }
  Ok(ResponseReady(ModelResponse(response.id, parts, stop, usage, held, None)))
}

fn validate_output(
  state: State,
  output: List(Item),
) -> Result(Nil, ProviderFailure) {
  let ids = map(output, get_id)
  case size(state.slots) == length(output), unique(ids) == ids {
    True, True ->
      try_each(index_map(output, item_to_pair), validate_item(_, state.slots))
    _, _ -> Error(ResponseUnreadable("Missing or ambiguous response item"))
  }
}

fn get_id(item: Item) -> String {
  item.header.id
}

fn item_to_pair(item: Item, index: Int) -> #(Int, Item) {
  #(index, item)
}

fn validate_item(
  entry: #(Int, Item),
  slots: Dict(Int, Slot),
) -> Result(Nil, ProviderFailure) {
  let #(index, item) = entry
  match_slot(get(slots, index), item)
}

fn match_slot(
  slot: Result(Slot, Nil),
  item: Item,
) -> Result(Nil, ProviderFailure) {
  case slot {
    Ok(Sealed(value)) if value == item -> Ok(Nil)
    Ok(Collecting(header, chunks)) if header == item.header ->
      validate_chunks(item, chunks)
    Error(Nil) | Ok(_) ->
      Error(ResponseUnreadable("Final output does not match the stream"))
  }
}

fn build_usage(counts: Counts, calls: Int) -> Result(Usage, ProviderFailure) {
  let ordinary = counts.input - counts.cached - counts.written
  case
    all(
      [ordinary, counts.output, counts.written, counts.cached],
      is_valid_count,
    )
  {
    True ->
      Ok(Usage(ordinary, counts.output, counts.written, counts.cached, 1, calls))
    False -> Error(ResponseUnreadable("Invalid token accounting"))
  }
}

fn is_valid_count(value: Int) -> Bool {
  value >= 0
}

fn build_parts(
  response: Response,
) -> Result(#(StopReason, List(AssistantPart), Int), ProviderFailure) {
  let content = flat_map(response.output, get_parts)
  route_parts(response, content)
}

fn route_parts(
  response: Response,
  content: List(Part),
) -> Result(#(StopReason, List(AssistantPart), Int), ProviderFailure) {
  case response.finish, any(content, is_refusal) {
    Interrupted(reason), _ ->
      Ok(#(get_stop(reason), filter_map(content, find_text), 0))
    Complete, True -> Ok(#(ModelRefused, filter_map(content, find_text), 0))
    Complete, False -> build_completed(response.output)
  }
}

fn get_parts(item: Item) -> List(Part) {
  item.parts
}

fn is_refusal(part: Part) -> Bool {
  case part {
    Refused(_) -> True
    _ -> False
  }
}

fn get_stop(reason: Option(String)) -> StopReason {
  case reason {
    Some("max_output_tokens") -> OutputTokensReached
    Some("content_filter") -> ModelRefused
    _ -> ResponseIncomplete(reason)
  }
}

fn find_text(part: Part) -> Result(AssistantPart, Nil) {
  case part {
    Words(text) | Refused(text) -> Ok(AssistantText(text))
    Input(_) | Summary(_) -> Error(Nil)
  }
}

fn build_completed(
  output: List(Item),
) -> Result(#(StopReason, List(AssistantPart), Int), ProviderFailure) {
  let calls = filter_map(output, find_call)
  case all(output, is_complete), unique(calls) == calls {
    True, True -> parse_items(output, calls)
    _, _ -> Error(ResponseUnreadable("Incomplete or ambiguous response output"))
  }
}

fn is_complete(item: Item) -> Bool {
  case item.status, item.header {
    Some("completed"), _ | None, Function(..) | None, SummaryItem(_) -> True
    _, _ -> False
  }
}

fn find_call(item: Item) -> Result(String, Nil) {
  case item.header {
    Function(_, id, _) -> Ok(id)
    Message(_) | SummaryItem(_) -> Error(Nil)
  }
}

fn parse_items(
  output: List(Item),
  calls: List(String),
) -> Result(#(StopReason, List(AssistantPart), Int), ProviderFailure) {
  use parts <- try(try_map(output, item_to_parts))
  case calls {
    [] -> Ok(#(EndOfTurn, flatten(parts), 0))
    _ -> Ok(#(ToolUseRequested, flatten(parts), length(calls)))
  }
}

fn item_to_parts(item: Item) -> Result(List(AssistantPart), ProviderFailure) {
  case item.header, item.parts {
    SummaryItem(id), parts ->
      Ok([create_part(id, map(parts, get_value), item.sealed)])
    Function(_, id, name), [Input(raw)] -> build_call(id, name, raw)
    _, parts -> Ok(filter_map(parts, find_text))
  }
}

fn build_call(
  id: String,
  name: String,
  raw: String,
) -> Result(List(AssistantPart), ProviderFailure) {
  use arguments <- try(
    parse(raw, build_object_decoder()) |> map_error(InvalidProviderData),
  )
  Ok([ToolUse(id, name, arguments)])
}
