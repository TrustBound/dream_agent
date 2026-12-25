//// Exercise managed startup against database observations collected by
//// scripts/check-storage.py with the real runtime role.

import dream_agent/config.{create_config}
import dream_agent/error.{type AgentError}
import dream_agent/failure.{ExposedProbe, HiddenProbe, InactivePolicy}
import dream_agent/migration.{schema_version}
import dream_agent/outcome.{IsolationFailed, RuntimeNotFound, SchemaOutOfDate}
import dream_agent/runtime.{
  type Isolation, Isolated, ParkImmediately, RegistryShutdown, RestartPolicy,
  RuntimeConfig, Unsafe, create_runtime_name, find_runtime, start_runtime,
  stop_runtime,
}
import dream_errors.{type Error, get_cause, get_message}
import gleam/erlang/charlist.{type Charlist, to_string as charlist_to_string}
import gleam/int.{parse, to_string}
import gleam/io.{println}
import gleam/list.{each}
import snippets/runtime_preflight.{runtime_preflight}

pub fn main() -> Nil {
  let assert [healthy, exposed, hidden, inactive, ..versions] = load_results()
  each(versions, print_validation(_, healthy))
  each([healthy, exposed, hidden, inactive], print_start)
}

@external(erlang, "init", "get_plain_arguments")
fn load_results() -> List(Charlist)

fn print_validation(version: Charlist, observed: Charlist) -> Nil {
  let assert Ok(installed) = parse(charlist_to_string(version))
  let result =
    runtime_preflight(
      create_config(),
      installed,
      Ok,
      fn(_) { read_isolation(observed) },
      RestartPolicy(1, 3),
      RegistryShutdown(7),
      ParkImmediately,
    )
  case result {
    Ok(_) -> println("accepted " <> to_string(installed))
    Error(problem) -> {
      let assert SchemaOutOfDate(found, needed) = get_cause(problem).reason
      println("mismatch " <> to_string(found) <> " " <> to_string(needed))
    }
  }
}

fn read_isolation(observed: Charlist) -> Result(Isolation, Error(AgentError)) {
  case charlist_to_string(observed) {
    "isolated" -> Ok(Isolated)
    "hidden" -> Ok(Unsafe(HiddenProbe))
    "exposed" -> Ok(Unsafe(ExposedProbe))
    "inactive" -> Ok(Unsafe(InactivePolicy))
    _ -> panic as "Unexpected database observation"
  }
}

fn print_start(observed: Charlist) -> Nil {
  let config =
    RuntimeConfig(
      create_config(),
      observed,
      fn(_) { Ok(schema_version) },
      read_isolation,
      RestartPolicy(1, 3),
      RegistryShutdown(7),
      ParkImmediately,
    )
  let assert Ok(name) = create_runtime_name(config)
  case start_runtime(name) {
    Ok(runtime) -> {
      let assert Ok(Nil) = stop_runtime(runtime)
      println("started")
    }
    Error(problem) -> {
      let assert IsolationFailed(_) = get_cause(problem).reason
      let assert Error(absent) = find_runtime(name)
      let assert RuntimeNotFound = get_cause(absent).reason
      println(get_message(problem))
    }
  }
}
