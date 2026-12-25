//// Exercise the transaction adapter against a locked PostgreSQL run.
//// Each invocation starts in a new VM with only the submitted snapshot.

import dream_access.{
  Actor, ForPerson, Principal, allow, anyone, create_agent_ref, permission,
  rules,
}
import dream_agent/access.{CancelRun, ResumeRun}
import dream_agent/authorization.{Applied, Current, ManagedStore}
import dream_agent/config.{Pin}
import dream_agent/driver.{ModelScope}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/execution.{
  type Run, Cancel, ControlDriver, ControlScope, ControlStore, ReaderId, Resume,
  Run, RunAudience, SharedOrder,
}
import dream_agent/goal.{Assessment, NotAssessed}
import dream_agent/identity.{DefinitionVersion, RunId, RunVersion, SessionId}
import dream_agent/outcome.{
  Automatic, Cancelled, Finished, ModelTaskInterrupted, Ready, RunChanged,
}
import dream_agent/replay.{AgentDefinition}
import dream_uuid.{from_string, to_string}
import gleam/erlang/process.{
  is_alive, new_subject, receive_forever, self, send, spawn,
}
import gleam/io.{println}
import gleam/option.{None, Some}
import model_step_support.{initial, settings}
import snippets/control_worker.{control_worker}
import snippets/model_task.{drive_task, interrupt_task}

pub fn main() -> Nil {
  let scenario = exchange("scenario")
  let original =
    Run(
      RunId(id("30000")),
      RunVersion(id("30006")),
      Automatic,
      SessionId(id("30001")),
      SharedOrder,
      Pin(create_agent_ref(id("30003")), DefinitionVersion("v1")),
      "red",
      Ready,
      None,
      Assessment(NotAssessed, [], []),
      [],
      RunAudience(ReaderId("red", "lee"), []),
    )
  let cancelled =
    Run(
      ..original,
      version: RunVersion(id("30101")),
      status: Finished(Cancelled("lee", "pause")),
    )
  let #(submitted, change, operation) =
    get_request(scenario, original, cancelled)
  let caller = Principal("lee", "red", ["member"])
  let policy = rules() |> allow(anyone(), to: permission(operation))
  let authority =
    ManagedStore(
      Nil,
      fn(_, actual, person) {
        let assert True = #(actual, person) == #(operation, caller)
        Ok(Current(Actor(ForPerson(caller), []), "red", Some("lee"), policy))
      },
      fn(_, record) {
        let assert True = record.action.operation == operation
        let assert "recorded" = exchange("allow")
        Ok(Nil)
      },
      fn(_, _) {
        let assert Ok(version) = from_string(exchange("lock"))
        let current = get_snapshot(original, cancelled)
        Ok(ControlScope(Run(..current, version: RunVersion(version)), "lee"))
      },
    )
  let store =
    ControlStore(authority, fn(_, scope, actual) {
      let assert True = #(scope.current, actual) == #(submitted, change)
      let RunVersion(version) = scope.current.version
      let assert Ok(saved) =
        from_string(exchange("save " <> to_string(version)))
      Ok(RunVersion(saved))
    })
  let driver =
    ControlDriver(
      fn(apply) {
        let result = apply(store)
        finish_transaction(result)
        result
      },
      get_signal(scenario, original),
    )
  let result = control_worker(submitted, driver, by: caller, change:)
  case scenario {
    "stale" -> {
      let expected =
        agent_error_to_dream_error(AgentError(
          Some(original.id),
          None,
          RunChanged,
        ))
      let assert True = result == Error(expected)
      println("rejected")
    }
    _ -> {
      let expected = get_expected(scenario, original, cancelled)
      let assert True = result == Ok(Applied(expected))
      println("applied")
    }
  }
}

fn id(number: String) {
  let assert Ok(value) =
    from_string("01940000-0000-7000-8000-0000000" <> number)
  value
}

@external(erlang, "dream_agent_model_step_fixture", "exchange")
fn exchange(command: String) -> String

fn get_request(scenario, original, cancelled) {
  let Run(id, ..) = original
  case scenario {
    "resume" -> #(cancelled, Resume, ResumeRun(id))
    _ -> #(original, Cancel("pause"), CancelRun(id))
  }
}

fn get_snapshot(original, cancelled) {
  case exchange("status") {
    "ready" -> original
    "cancelled" -> cancelled
    _ -> panic as "Unexpected stored run"
  }
}

fn get_expected(scenario, original: Run, cancelled) {
  case scenario {
    "resume" -> Run(..original, version: RunVersion(id("30103")))
    _ -> cancelled
  }
}

fn finish_transaction(result) {
  case result {
    Ok(_) -> {
      let assert "committed" = exchange("commit")
      Nil
    }
    Error(_) -> {
      let assert "aborted" = exchange("rollback")
      Nil
    }
  }
}

fn get_signal(scenario, original: Run) {
  case scenario {
    "cancel" -> start_pending(original)
    _ -> fn(_, _, _) { panic as "Unexpected interruption" }
  }
}

// Hold the local worker at the admission read. No provider call is made.
fn start_pending(run: Run) {
  let started = new_subject()
  let ready = new_subject()
  let finished = new_subject()
  let scope =
    ModelScope(
      run.organization,
      run.id,
      AgentDefinition(create_agent_ref(id("30003")), DefinitionVersion("v1")),
      "double",
    )
  let _owner =
    spawn(fn() {
      let result =
        drive_task(
          initial(),
          fn(_) {
            send(ready, self())
            receive_forever(new_subject())
          },
          started,
          scope:,
          settings: settings(),
        )
      send(finished, result)
    })
  let task = receive_forever(started)
  let worker = receive_forever(ready)
  fn(organization, id, version) {
    let assert True =
      #(organization, id, version) == #(run.organization, run.id, run.version)
    let assert True = is_alive(worker)
    interrupt_task(task)
    let expected =
      agent_error_to_dream_error(AgentError(
        Some(run.id),
        None,
        ModelTaskInterrupted,
      ))
    let assert True = receive_forever(finished) == Error(expected)
    let assert False = is_alive(worker)
    let assert "confirmed" = exchange("stopped")
    Nil
  }
}
