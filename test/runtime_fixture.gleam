//// Check the public managed runtime against committed PostgreSQL versions.
//// The host test reads the versions under its runtime role in migration order.

import dream_agent/config.{create_config}
import dream_agent/outcome.{SchemaOutOfDate}
import dream_agent/runtime.{RegistryShutdown, RestartPolicy}
import dream_errors.{get_cause}
import gleam/erlang/charlist.{type Charlist, to_string as charlist_to_string}
import gleam/int.{parse, to_string}
import gleam/io.{println}
import gleam/list.{each}
import snippets/runtime_preflight.{runtime_preflight}

pub fn main() -> Nil {
  each(load_versions(), print_validation)
}

@external(erlang, "init", "get_plain_arguments")
fn load_versions() -> List(Charlist)

fn print_validation(version: Charlist) -> Nil {
  let assert Ok(installed) = parse(charlist_to_string(version))
  let result =
    runtime_preflight(
      create_config(),
      installed,
      Ok,
      RestartPolicy(1, 3),
      RegistryShutdown(7),
    )
  case result {
    Ok(_) -> println("accepted " <> to_string(installed))
    Error(problem) -> {
      let assert SchemaOutOfDate(found, needed) = get_cause(problem).reason
      println("mismatch " <> to_string(found) <> " " <> to_string(needed))
    }
  }
}
