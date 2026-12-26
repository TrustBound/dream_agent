//// Store typed conversions only in the local definition. Persist just the
//// target pin, stage position, encoded value and admitted child reference.

import dream_access.{type AgentRef}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type DefinitionVersion}
import dream_agent/internal/agent/contract.{type LocalContract}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{DefinitionUnavailable}
import dream_agent/topic.{
  type MessageId, type PayloadCodec, type Publication, type Topic, Completion,
  Named, Publication, build_message, get_source,
}
import dream_errors.{type Error}
import gleam/json.{type Json, preprocessed_array, to_string}
import gleam/list.{filter_map, map as list_map, reverse, try_map}
import gleam/option.{type Option}
import gleam/result.{map, try}

pub type Structure {
  Structure(name: String, stages: List(List(Target)), handoffs: List(Structure))
}

pub type Target {
  Target(
    structure: Structure,
    agent: AgentRef,
    version: DefinitionVersion,
    contract: LocalContract,
    routing: Routing,
  )
}

pub type Routing {
  Fixed
  Classifier(
    choices: List(#(String, Target)),
    choose: fn(String, String) -> Result(Selected, Error(AgentError)),
  )
  Destination(classifier: AgentRef, version: DefinitionVersion)
}

pub type Selected {
  Selected(target: Target, input: Json)
}

pub type Requirement {
  Every
  Minimum(Int)
  AnyOutcome
}

pub type Branch {
  Branch(
    selected: Selected,
    validate: fn(String) -> Result(Nil, Error(AgentError)),
  )
}

pub type JoinOrder {
  ByPosition
  ByCommit(decided: fn(List(#(Int, String))) -> Result(Bool, Error(AgentError)))
}

pub type Batch {
  Batch(rule: Requirement, branches: List(Branch), order: JoinOrder)
}

pub type DispatchInput {
  Send(Selected)
  Scatter(Batch)
}

pub type Receipt {
  Receipt(contract: LocalContract, body: String, parts: List(#(Int, String)))
}

pub type Bound(state) {
  Bound(
    parent: LocalContract,
    target: Target,
    key: String,
    input: Json,
    execution: String,
    advance: fn(String) -> Result(state, Error(AgentError)),
  )
}

pub type Child(input, output) {
  Child(
    targets: List(Target),
    choices: fn() -> Result(List(#(String, output)), Error(AgentError)),
    encode: fn(input) -> DispatchInput,
    read: fn(Receipt) -> Result(output, Error(AgentError)),
  )
}

pub type Path(input, output) {
  Initial(pass: fn(input) -> output, channels: List(Topic(output)))
  ModelOnly(channels: List(Topic(output)))
  Script(contract: LocalContract)
  Invalid
  Linked(first: Start(input), sequence: Sequence(output))
}

pub type Start(input) {
  Direct(encode: fn(input) -> Result(Launch, Error(AgentError)))
  FromUpdate(
    format: Result(Option(Json), Error(AgentError)),
    read: fn(input, String) -> Result(Launch, Error(AgentError)),
  )
  FromModel(
    format: Result(Option(Json), Error(AgentError)),
    read: fn(String) -> Result(Launch, Error(AgentError)),
  )
}

pub type Sequence(output) {
  Sequence(
    targets: List(Target),
    choices: fn() -> Result(List(#(String, output)), Error(AgentError)),
    reversed: List(Link),
    read: fn(Receipt) -> Result(output, Error(AgentError)),
  )
}

pub type Launch {
  Launch(input: DispatchInput, deliveries: List(Prepared))
}

pub type Prepared {
  Prepared(body: String, build: fn(MessageId) -> Publication)
}

pub type Link {
  Publish(prepare: fn(Receipt) -> Result(Prepared, Error(AgentError)))
  Link(
    targets: List(Target),
    convert: fn(Receipt) -> Result(DispatchInput, Error(AgentError)),
  )
}

pub type Cursor(output) {
  Cursor(
    remaining: List(Link),
    read: fn(Receipt) -> Result(output, Error(AgentError)),
    position: Int,
    check: fn(String) -> Result(Nil, Error(AgentError)),
  )
}

pub fn get_targets(path: Path(input, output)) -> List(List(Target)) {
  case path {
    Linked(_, sequence) -> [
      sequence.targets,
      ..filter_map(reverse(sequence.reversed), find_target)
    ]
    _ -> []
  }
}

pub fn input_to_json(input: DispatchInput) -> Json {
  case input {
    Send(selected) -> selected.input
    Scatter(batch) -> preprocessed_array(list_map(batch.branches, get_argument))
  }
}

pub fn add_child(
  path: Path(input, middle),
  child: Child(middle, output),
) -> Path(input, output) {
  case path {
    Initial(pass, channels) ->
      // The first stage retains the input type proof from the empty agent.
      Linked(
        Direct(fn(value) { apply_input(value, pass, child.encode, channels) }),
        Sequence(child.targets, child.choices, [], child.read),
      )
    Linked(start, sequence) -> Linked(start, add_next(sequence, child))
    ModelOnly(_) | Script(_) | Invalid -> Invalid
  }
}

pub fn apply_codec(
  body: body,
  read: fn(body) -> Result(value, Error(AgentError)),
  encode: fn(value) -> DispatchInput,
) -> Result(DispatchInput, Error(AgentError)) {
  map(read(body), encode)
}

pub fn create_cursor(
  sequence: Sequence(output),
  transform: fn(output) -> mapped,
  check: fn(String) -> Result(Nil, Error(AgentError)),
) -> Cursor(mapped) {
  // Project only the final typed value. Intermediate replies belong to their own children.
  Cursor(
    reverse(sequence.reversed),
    fn(body) { apply_transform(body, sequence.read, transform, check) },
    1,
    check,
  )
}

pub fn add_delivery(
  path: Path(input, output),
  channel: Topic(output),
) -> Path(input, output) {
  case path {
    Linked(start, sequence) -> Linked(start, add_post(sequence, channel))
    ModelOnly(channels) -> ModelOnly([channel, ..channels])
    Initial(pass, channels) -> Initial(pass, [channel, ..channels])
    _ -> Invalid
  }
}

pub fn build_launch(
  raw: String,
  read: fn(String) -> Result(value, Error(AgentError)),
  encode: fn(value) -> DispatchInput,
  channels: List(Topic(value)),
) -> Result(Launch, Error(AgentError)) {
  use value <- try(read(raw))
  create_launch(value, encode, channels)
}

pub fn build_deliveries(
  channels: List(Topic(value)),
  value: value,
) -> Result(List(Prepared), Error(AgentError)) {
  try_map(reverse(channels), build_named(_, value))
}

fn get_argument(branch: Branch) -> Json {
  branch.selected.input
}

fn create_launch(
  value: value,
  encode: fn(value) -> DispatchInput,
  channels: List(Topic(value)),
) -> Result(Launch, Error(AgentError)) {
  use deliveries <- try(build_deliveries(channels, value))
  Ok(Launch(encode(value), deliveries))
}

fn add_post(
  sequence: Sequence(output),
  channel: Topic(output),
) -> Sequence(output) {
  let read = sequence.read
  // Store the shared result decoder with this exact typed topic.
  let publish = Publish(fn(body) { build_delivery(body, read, channel) })
  Sequence(..sequence, reversed: [publish, ..sequence.reversed])
}

fn build_delivery(
  body: Receipt,
  read: fn(Receipt) -> Result(value, Error(AgentError)),
  channel: Topic(value),
) -> Result(Prepared, Error(AgentError)) {
  use value <- try(read(body))
  build_named(channel, value)
}

fn build_named(
  channel: Topic(value),
  value: value,
) -> Result(Prepared, Error(AgentError)) {
  case get_source(channel) {
    Completion(_) -> Error(create_error(DefinitionUnavailable))
    Named(codec) -> {
      // The harness allocates an identity only after checking its journal.
      let body = to_string(codec.write(value))
      Ok(
        Prepared(body, fn(id) {
          build_publication(value, channel, codec, id, body)
        }),
      )
    }
  }
}

fn build_publication(
  value: value,
  channel: Topic(value),
  codec: PayloadCodec(value),
  id: MessageId,
  body: String,
) -> Publication {
  let message = build_message(channel, value, id:)
  Publication(codec.name, codec.version, id, message.key, message.subject, body)
}

fn find_target(link: Link) -> Result(List(Target), Nil) {
  case link {
    Link(target, _) -> Ok(target)
    Publish(_) -> Error(Nil)
  }
}

fn apply_transform(
  body: Receipt,
  read: fn(Receipt) -> Result(output, Error(AgentError)),
  transform: fn(output) -> mapped,
  check: fn(String) -> Result(Nil, Error(AgentError)),
) -> Result(mapped, Error(AgentError)) {
  use Nil <- try(check(body.body))
  map(read(body), transform)
}

fn apply_input(
  value: input,
  pass: fn(input) -> middle,
  encode: fn(middle) -> DispatchInput,
  channels: List(Topic(middle)),
) -> Result(Launch, Error(AgentError)) {
  create_launch(pass(value), encode, channels)
}

fn add_next(
  sequence: Sequence(middle),
  child: Child(middle, output),
) -> Sequence(output) {
  // Store only the previous decoder with the next encoder while their shared type is known.
  let read = sequence.read
  let encode = child.encode
  let link = Link(child.targets, fn(body) { apply_codec(body, read, encode) })
  Sequence(
    sequence.targets,
    child.choices,
    [link, ..sequence.reversed],
    child.read,
  )
}
