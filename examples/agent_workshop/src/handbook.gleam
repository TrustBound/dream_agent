//// Retrieve sourced passages before asking a model for a shared answer.

import connection.{type Backend}
import dream_access.{
  Actor, AllRows, ForPerson, Principal, SharedAccess, allow, authorize_audience,
  permission, role, rules,
}
import dream_agent/history.{Original, Source, Sourced, create_denial}
import dream_agent/identity.{RunId, SessionId}
import dream_agent/memory.{Roles, Search, Store, set_audience, set_store}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/schema.{string_schema}
import dream_agent/turn.{type ModelWork, load_recalled_state, recall}
import dream_uuid.{v4}
import gleam/function.{identity}
import gleam/json
import gleam/list.{filter_map, index_map}
import gleam/option.{Some}
import gleam/result.{map_error, try}
import gleam/string.{lowercase}
import workshop.{
  type Problem, Rejected, Unexpected, finish, get_arguments, print_result,
  run_command,
}

/// Choose the second reader in a shared session.
pub type Audience {
  /// A member with access to the handbook.
  Team
  /// A guest without access.
  Visitor
}

type Operation {
  ReadHandbook
}

/// Run the handbook example with command-line input.
///
/// ```gleam
/// import handbook
///
/// pub fn example() {
///   handbook.main()
/// }
/// ```
pub fn main() -> Nil {
  run_command(run_scenario)
}

/// Retrieve a section visible to both readers.
///
/// ```gleam
/// import handbook
///
/// pub fn example(backend) {
///   handbook.answer(backend, handbook.Team, "leave")
/// }
/// ```
pub fn answer(
  backend: Backend,
  audience: Audience,
  topic: String,
) -> Result(String, Problem) {
  // Fixtures stand in for trusted session identities. The CLI picks a scenario.
  let operator = Actor(ForPerson(Principal("sam", "studio", ["editor"])), [])
  let roles = get_roles(audience)
  let reader = Actor(ForPerson(Principal("lee", "studio", roles)), [])
  let readers =
    rules()
    |> allow(role("editor"), to: permission(ReadHandbook))
    |> allow(role("staff"), to: permission(ReadHandbook))
    |> authorize_audience(ReadHandbook, by: operator, readers: [Some(reader)])
  let assistant =
    workshop.assistant(
      backend,
      "guide",
      "Answer from the supplied handbook passage. Cite its section.",
    )
  use recalled <- try(
    recall(assistant, handbook())
    |> load_recalled_state(
      input: "Find " <> topic,
      reference: "ask",
      search: Search(topic),
      for: readers,
    )
    |> map_error(Rejected("Cannot share the handbook with this audience.", _)),
  )
  let #(state, origins) = recalled
  case origins {
    [] -> Ok("No matching section.")
    _ -> finish(state, backend, quote)
  }
}

fn run_scenario(backend) {
  case get_arguments() {
    ["team", topic] -> answer(backend, Team, topic) |> print_result
    ["visitor", topic] -> answer(backend, Visitor, topic) |> print_result
    _ -> print_result(Error(Unexpected("Supply team or visitor and a topic.")))
  }
}

fn handbook() {
  let store =
    Store(
      find: find_sections,
      save: fn(_, _, _) { Error(create_denial("Read only")) },
      forget: fn(_, _) { Error(create_denial("Read only")) },
      tools: fn() { [] },
    )
  memory.memory(
    name: "handbook",
    schema: string_schema(),
    to_json: json.string,
    describe: identity,
  )
  |> set_store(store)
  |> set_audience(fn(_) { Roles(["editor", "staff"]) })
}

// Every row has the same audience. Only the private policy above grants access.
fn find_sections(search: memory.Search, access) {
  case access {
    SharedAccess(AllRows(_), [AllRows(_)]) -> {
      let session = SessionId(v4())
      let run = RunId(v4())
      let rows = [
        #("leave", "Leave (§4) — Send the dates to your manager."),
        #("travel", "Travel (§6) — Save your receipts."),
      ]
      rows
      |> index_map(fn(row, i) {
        #(
          row.0,
          Sourced(Original(Source("studio", session, run, i, v4())), row.1),
        )
      })
      |> filter_map(fn(row) { select_section(row, search.text) })
      |> Ok
    }
    _ -> Error(create_denial("Audience mismatch"))
  }
}

fn quote(work: ModelWork) {
  case work.messages {
    [UserMessage([UserText(passage)]), UserMessage(_)] ->
      Ok(workshop.text(passage))
    _ -> Error(Unexpected("Expected one sourced section."))
  }
}

fn get_roles(audience) {
  case audience {
    Team -> ["staff"]
    Visitor -> []
  }
}

fn select_section(row, text) {
  let #(topic, passage) = row
  case topic == lowercase(text) {
    True -> Ok(passage)
    False -> Error(Nil)
  }
}
