//// Stop a test worker or its dedicated VM at a named store barrier.

import dream_agent/config.{create_config}
import dream_agent/migration.{schema_version}
import dream_agent/runtime.{
  AllowRestarts, Isolated, ParkImmediately, RuntimeConfig, ShutdownGrace,
  create_runtime_name, find_runtime, start_runtime, stop_runtime,
}
import dream_agent/worker.{
  HeapWords, Interrupted, WorkerKilled, create_memory_budget,
}
import gleam/erlang/process.{kill, self}
import gleam/io.{println}
import gleam/option.{None, Some}
import snippets/run_memory.{drive}

pub fn main() -> Nil {
  let assert "isolated" = exchange("probe")
  let config =
    RuntimeConfig(
      create_config(),
      Nil,
      fn(_) { Ok(schema_version) },
      fn(_) { Ok(Isolated) },
      AllowRestarts(1, 3),
      ShutdownGrace(7),
      ParkImmediately,
    )
  let assert Ok(name) = create_runtime_name(config)
  let assert Ok(runtime) = start_runtime(name)
  let assert Some(budget) = create_memory_budget(HeapWords(200_000))
  let assert Interrupted(WorkerKilled) =
    drive(Nil, perform_step, budget, None, unexpected)
  let assert Ok(_) = find_runtime(name)
  let assert Ok(Nil) = stop_runtime(runtime)
  println("worker stopped")
}

fn unexpected(_) -> Result(Nil, Nil) {
  panic as "Unexpected memory stop"
}

fn perform_step(_) {
  barrier("start")
  barrier("commit start")
  barrier("apply")
  barrier("finish")
  barrier("commit finish")
  panic as "Missing stop"
}

fn barrier(command) {
  case exchange(command) {
    "continue" -> Nil
    "worker" -> kill(self())
    "runtime" -> halt()
    _ -> panic as "Unexpected fixture command"
  }
}

@external(erlang, "erlang", "halt")
fn halt() -> Nil

@external(erlang, "dream_agent_model_step_fixture", "exchange")
fn exchange(command: String) -> String
