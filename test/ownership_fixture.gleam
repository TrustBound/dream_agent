//// Pause the public step driver at the SQL adapter for a real takeover.

import dream_access.{type Principal, Principal, create_agent_ref}
import dream_agent/config.{Pin, create_test_config, validate_config}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{
  type Run, type RunStore, ReaderId, Run, RunAudience, RunStore, SharedOrder,
  run_next_step,
}
import dream_agent/goal.{Assessment, NotAssessed}
import dream_agent/identity.{DefinitionVersion, RunId, RunVersion, SessionId}
import dream_agent/outcome.{Manual, OwnershipLost, Running}
import dream_agent/subagent.{type TreeClaim, TreeClaim}
import dream_errors.{type Error, Conflict}
import dream_uuid.{type Uuid, from_string, to_string}
import gleam/int.{parse, to_string as integer_to_string}
import gleam/io.{println}
import gleam/option.{None, Some}
import gleam/string.{split}

type Observation {
  Observation(run: Run, claim: TreeClaim)
}

pub fn main() -> Nil {
  case exchange("snapshot") {
    "finished" -> println("complete")
    row -> run_observation(row)
  }
}

fn run_observation(row: String) -> Nil {
  let assert [
    "red",
    id,
    session,
    version,
    agent,
    "v1",
    "manual",
    "running",
    owner,
    generation,
  ] = split(row, "|")
  let assert Ok(number) = parse(generation)
  let actor = Principal("lee", "red", [])
  let run =
    Run(
      RunId(uuid(id)),
      RunVersion(uuid(version)),
      Manual,
      SessionId(uuid(session)),
      SharedOrder,
      Pin(create_agent_ref(uuid(agent)), DefinitionVersion("v1")),
      "red",
      Running,
      None,
      Assessment(NotAssessed, [], []),
      [],
      RunAudience(ReaderId("red", "lee"), []),
    )
  let observed = Observation(run, TreeClaim(run.id, uuid(owner), number))
  let expected =
    Conflict(
      "Run ownership changed",
      AgentError(Some(run.id), None, OwnershipLost),
    )
  let actual = run_next_step(run, commands(observed), by: actor)
  let assert True = actual == Error(expected)
  main()
}

fn commands(
  observed: Observation,
) -> RunStore(Observation, Nil, String, String) {
  let assert Ok(registry) = validate_config(create_test_config())
  RunStore(
    observed,
    registry,
    None,
    None,
    fn(_, _, _) { panic as "Unexpected recording" },
    fn(_, _, _) { panic as "Unexpected receipt" },
    fn(_, _, _) { panic as "Unexpected inheritance" },
    fn(_, _) { panic as "Unexpected submission" },
    fn(snapshot, id, actor) {
      let assert True =
        snapshot.run.id == id && actor.organization == snapshot.run.organization
      Ok(Some(snapshot.run))
    },
    advance,
    fn(_, _, _, _) { panic as "Unexpected await" },
  )
}

fn advance(
  observed: Observation,
  run: Run,
  actor: Principal,
) -> Result(Run, Error(AgentError)) {
  let assert True = run == observed.run
  let RunId(root) = observed.claim.root
  let RunVersion(version) = run.version
  let command =
    actor.organization
    <> "|"
    <> to_string(root)
    <> "|"
    <> to_string(version)
    <> "|"
    <> to_string(observed.claim.owner)
    <> "|"
    <> integer_to_string(observed.claim.generation)
  let assert "55000" = exchange(command)
  Error(
    agent_error_to_dream_error(AgentError(Some(run.id), None, OwnershipLost)),
  )
}

fn uuid(value: String) -> Uuid {
  let assert Ok(id) = from_string(value)
  id
}

@external(erlang, "dream_agent_model_step_fixture", "exchange")
fn exchange(command: String) -> String
