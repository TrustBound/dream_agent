//// Store typed conversions only in the local definition. Persist just the
//// target pin, stage position, encoded value and admitted child reference.

import dream_access.{type AgentRef}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type DefinitionVersion}
import dream_agent/internal/agent/contract.{type LocalContract}
import dream_errors.{type Error}
import gleam/json.{type Json}
import gleam/list.{reverse}
import gleam/option.{type Option}
import gleam/result.{map, try}

pub type Structure {
  Structure(name: String, stages: List(Target), handoffs: List(Structure))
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

pub type Receipt {
  Receipt(contract: LocalContract, body: String)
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
    target: Target,
    choices: fn() -> Result(List(#(String, output)), Error(AgentError)),
    encode: fn(input) -> Json,
    read: fn(Receipt) -> Result(output, Error(AgentError)),
  )
}

pub type Path(input, output) {
  Initial(pass: fn(input) -> output)
  ModelOnly
  Script(contract: LocalContract)
  Invalid
  Linked(first: Start(input), sequence: Sequence(output))
}

pub type Start(input) {
  Direct(encode: fn(input) -> Json)
  FromModel(
    format: Result(Option(Json), Error(AgentError)),
    read: fn(String) -> Result(Json, Error(AgentError)),
  )
}

pub type Sequence(output) {
  Sequence(
    target: Target,
    choices: fn() -> Result(List(#(String, output)), Error(AgentError)),
    reversed: List(Link),
    read: fn(Receipt) -> Result(output, Error(AgentError)),
  )
}

pub type Link {
  Link(target: Target, convert: fn(Receipt) -> Result(Json, Error(AgentError)))
}

pub type Cursor(output) {
  Cursor(
    target: Target,
    remaining: List(Link),
    read: fn(Receipt) -> Result(output, Error(AgentError)),
    position: Int,
  )
}

pub fn get_targets(path: Path(input, output)) -> List(Target) {
  case path {
    Linked(_, sequence) -> [
      sequence.target,
      ..list.map(reverse(sequence.reversed), get_target)
    ]
    _ -> []
  }
}

pub fn add_child(
  path: Path(input, middle),
  child: Child(middle, output),
) -> Path(input, output) {
  case path {
    Initial(pass) ->
      // The first stage retains the input type proof from the empty agent.
      Linked(
        Direct(fn(value) { apply_input(value, pass, child.encode) }),
        Sequence(child.target, child.choices, [], child.read),
      )
    Linked(start, sequence) -> Linked(start, add_next(sequence, child))
    ModelOnly | Script(_) | Invalid -> Invalid
  }
}

pub fn apply_codec(
  body: body,
  read: fn(body) -> Result(value, Error(AgentError)),
  encode: fn(value) -> Json,
) -> Result(Json, Error(AgentError)) {
  map(read(body), encode)
}

pub fn create_cursor(
  sequence: Sequence(output),
  transform: fn(output) -> mapped,
  check: fn(String) -> Result(Nil, Error(AgentError)),
) -> Cursor(mapped) {
  // Project only the final typed value. Intermediate replies belong to their own children.
  Cursor(
    sequence.target,
    reverse(sequence.reversed),
    fn(body) { apply_transform(body, sequence.read, transform, check) },
    1,
  )
}

fn get_target(link: Link) -> Target {
  link.target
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
  encode: fn(middle) -> Json,
) -> Json {
  encode(pass(value))
}

fn add_next(
  sequence: Sequence(middle),
  child: Child(middle, output),
) -> Sequence(output) {
  // Store only the previous decoder with the next encoder while their shared type is known.
  let read = sequence.read
  let encode = child.encode
  let link = Link(child.target, fn(body) { apply_codec(body, read, encode) })
  Sequence(
    sequence.target,
    child.choices,
    [link, ..sequence.reversed],
    child.read,
  )
}
