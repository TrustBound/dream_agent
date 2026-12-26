//// Use explicit signals and private deltas to exercise selection and settlement.

import dream_agent/action.{AttemptId}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/hedge.{Candidate, HedgeControl, NoOutput, Selected}
import dream_agent/limit.{Reservation}
import dream_agent/outcome.{
  AttemptConflict, BudgetNotSet, ModelStepMismatch, ModelTaskFailed,
  OwnershipLost,
}
import dream_agent/provider.{
  type ModelAttempt, Admission, BudgetEntry, BudgetRefused, ModelAttempt,
  ModelReceived, ModelRequest, NotAdmitted, Recorded, TextDelta, Unreconciled,
  create_settings, provider,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil}
import gleam/erlang/process.{
  ProcessDown, is_alive, kill, monitor, new_selector, new_subject,
  receive_forever, select_specific_monitor, selector_receive_forever, self, send,
  spawn_unlinked,
}
import gleam/function.{identity}
import gleam/option.{None, Some}
import model_step_support.{attempt, attempt_id, problem, receipt}
import snippets/adapter.{capabilities}
import snippets/race.{race}

pub fn tests() -> TestSuite {
  describe("Hedged attempts", [
    it("check both overlapping budgets before allowing either send", fn() {
      // Arrange
      let pending = new_subject()
      let timer = new_subject()
      let result = new_subject()
      let denied = Recorded(BudgetRefused(problem(BudgetNotSet)))
      let budget =
        Admission(..gate(), admit: fn(work: ModelAttempt, _) {
          let resume = new_subject()
          send(pending, #(work.id, resume))
          let Nil = receive_forever(resume)
          Error(problem(BudgetNotSet))
        })
      let first = call(attempt(), forbidden, budget)
      let second = call(other(), forbidden, budget)
      let clock =
        HedgeControl(..control(), arm: fn(signal) {
          send(timer, signal)
          Ok(Nil)
        })
      // Act
      let _ = spawn_unlinked(fn() { send(result, race(first, second, clock)) })
      let #(primary, resume_first) = receive_forever(pending)
      send(receive_forever(timer), Nil)
      let #(secondary, resume_second) = receive_forever(pending)
      send(resume_first, Nil)
      send(resume_second, Nil)
      // Assert
      #(primary, secondary, receive_forever(result))
      |> should
      |> be_equal(#(
        attempt_id(),
        other().id,
        Ok(NoOutput(denied, Some(denied))),
      ))
      |> or_fail_with("Expected both hedge identities and no provider dispatch")
    }),
    it("keep a primary response before the configured signal", fn() {
      // Arrange
      let first = call(attempt(), reply, gate())
      let second = call(other(), forbidden, gate())
      // Act
      let actual = race(first, second, control())
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Selected(attempt_id(), Recorded(ModelReceived([], receipt())))),
      )
      |> or_fail_with("Expected primary alone to finish")
    }),
    it("reject reuse of the primary attempt identity", fn() {
      // Arrange
      let first = call(attempt(), forbidden, gate())
      // Act
      let actual = race(first, first, control())
      // Assert
      actual
      |> should
      |> be_equal(Error(unscoped(AttemptConflict)))
      |> or_fail_with("Expected distinct billable attempt IDs")
    }),
    it("reject an incompatible output before admission", fn() {
      // Arrange
      let first = call(attempt(), forbidden, gate())
      let changed =
        ModelAttempt(
          AttemptId(nil),
          ModelRequest(..attempt().request, output: None),
        )
      // Act
      let actual = race(first, call(changed, forbidden, gate()), control())
      // Assert
      actual
      |> should
      |> be_equal(Error(unscoped(ModelStepMismatch)))
      |> or_fail_with("Expected output identity to stay pinned")
    }),
    it("withhold a result when timer registration crashes", fn() {
      // Arrange
      let first = call(attempt(), forbidden, gate())
      let second = call(other(), forbidden, gate())
      let clock =
        HedgeControl(..control(), arm: fn(_) { panic as "unavailable" })
      // Act
      let actual = race(first, second, clock)
      // Assert
      actual
      |> should
      |> be_equal(Error(unscoped(ModelTaskFailed)))
      |> or_fail_with("Expected a failed clock to withhold both calls")
    }),
    it("keep both admissions and reconcile the cancelled primary by ID", fn() {
      // Arrange
      let primary_wins = False
      // Act
      let actual = compete(primary_wins)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Selected(AttemptId(nil), Recorded(ModelReceived([], receipt())))),
        [attempt_id(), AttemptId(nil)],
        #(AttemptId(nil), Some(attempt_id())),
        #(attempt_id(), False),
      ))
      |> or_fail_with(
        "Expected a secondary win without releasing uncertain exposure",
      )
    }),
    it("retain the primary when it streams after the secondary starts", fn() {
      // Arrange
      let primary_wins = True
      // Act
      let actual = compete(primary_wins)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Selected(attempt_id(), Recorded(ModelReceived([], receipt())))),
        [attempt_id(), AttemptId(nil)],
        #(attempt_id(), Some(AttemptId(nil))),
        #(AttemptId(nil), False),
      ))
      |> or_fail_with("Expected primary output to stop only the second attempt")
    }),
    it("preserve a refused primary when there is no output", fn() {
      // Arrange
      let refusal = problem(OwnershipLost)
      let denied = Admission(..gate(), enter: fn(_) { Error(refusal) })
      // Act
      let actual =
        race(
          call(attempt(), forbidden, denied),
          call(other(), forbidden, gate()),
          control(),
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(NoOutput(NotAdmitted(refusal), None)))
      |> or_fail_with("Expected refusal before sending")
    }),
    it("refuse a race when the timer cannot be registered", fn() {
      // Arrange
      let clock =
        HedgeControl(..control(), arm: fn(_) { Error(problem(OwnershipLost)) })
      // Act
      let actual =
        race(
          call(attempt(), forbidden, gate()),
          call(other(), forbidden, gate()),
          clock,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with(
        "Expected to refuse a race when the timer cannot be registered",
      )
    }),
    it("withhold a result after an uncertain winner commit", fn() {
      // Arrange
      let clock =
        HedgeControl(..control(), select: fn(_, _) {
          Error(problem(OwnershipLost))
        })
      // Act
      let actual =
        race(
          call(attempt(), reply, gate()),
          call(other(), forbidden, gate()),
          clock,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with(
        "Expected to withhold a result after an uncertain winner commit",
      )
    }),
    it("withhold the step when the primary crashes before output", fn() {
      // Arrange
      let clock = control()
      // Act
      let actual =
        race(
          call(attempt(), forbidden, gate()),
          call(other(), forbidden, gate()),
          clock,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(unscoped(ModelTaskFailed)))
      |> or_fail_with(
        "Expected to withhold the step when the primary crashes before output",
      )
    }),
    it("never switch after output even when the winning worker crashes", fn() {
      // Arrange
      let clock = control()
      // Act
      let actual =
        race(
          call(attempt(), broken, gate()),
          call(other(), forbidden, gate()),
          clock,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(unscoped(ModelTaskFailed)))
      |> or_fail_with(
        "Expected to never switch after output even when the winning worker crashes",
      )
    }),
    it("stop a blocked attempt when its owner exits", fn() {
      // Arrange
      let #(owner, worker) = blocked()
      // Act
      let actual = lose_owner(owner, worker)
      // Assert
      actual
      |> should
      |> be_equal(False)
      |> or_fail_with("Expected to stop a blocked attempt when its owner exits")
    }),
    it("preserve both refusals when the primary finishes first", fn() {
      // Arrange
      let denied = NotAdmitted(problem(OwnershipLost))
      // Act
      let actual = complete_pair(True, False, Ok(Nil))
      // Assert
      actual
      |> should
      |> be_equal(Ok(NoOutput(denied, Some(denied))))
      |> or_fail_with(
        "Expected to preserve both refusals when the primary finishes first",
      )
    }),
    it("preserve both refusals when the secondary finishes first", fn() {
      // Arrange
      let denied = NotAdmitted(problem(OwnershipLost))
      // Act
      let actual = complete_pair(False, False, Ok(Nil))
      // Assert
      actual
      |> should
      |> be_equal(Ok(NoOutput(denied, Some(denied))))
      |> or_fail_with(
        "Expected to preserve both refusals when the secondary finishes first",
      )
    }),
    it("reconcile a finished loser even when settlement is unavailable", fn() {
      // Arrange
      let refusal = problem(OwnershipLost)
      // Act
      let actual = complete_pair(True, True, Error(refusal))
      // Assert
      actual
      |> should
      |> be_equal(Error(refusal))
      |> or_fail_with(
        "Expected to reconcile a finished loser even when settlement is unavailable",
      )
    }),
    it("accept a final secondary receipt after a failed primary", fn() {
      // Arrange
      let expected =
        Selected(AttemptId(nil), Recorded(ModelReceived([], receipt())))
      // Act
      let actual = complete_pair(True, True, Ok(Nil))
      // Assert
      actual
      |> should
      |> be_equal(Ok(expected))
      |> or_fail_with(
        "Expected to accept a final secondary receipt after a failed primary",
      )
    }),

    it(
      "preserve both usage reports when cancellation interrupts settlement",
      fn() {
        // Arrange
        let first = attempt_id()
        let second = AttemptId(nil)
        let expected =
          ModelReceived([BudgetEntry("shared", Reservation)], receipt())
        // Act
        let actual = settlement_race()
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(Selected(second, Recorded(expected))),
          #(first, expected),
          #(second, expected),
          first,
        ))
        |> or_fail_with(
          "Expected both provider reports and reconciliation of the interrupted settlement",
        )
      },
    ),
    it("keep an unconfirmed successful receipt out of normal completion", fn() {
      // Arrange
      let refusal = problem(OwnershipLost)
      let admission =
        Admission(..gate(), finish: fn(_, _, _) { Error(refusal) })
      // Act
      let actual =
        race(
          call(attempt(), reply, admission),
          call(other(), forbidden, gate()),
          control(),
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Selected(
          attempt_id(),
          Unreconciled(ModelReceived([], receipt()), refusal),
        )),
      )
      |> or_fail_with(
        "Expected the selected attempt to retain settlement uncertainty",
      )
    }),
    it(
      "keep the first complete reply while its accounting write is blocked",
      fn() {
        // Arrange
        let expected =
          Selected(attempt_id(), Recorded(ModelReceived([], receipt())))
        // Act
        let actual = blocked_settlement()
        // Assert
        actual
        |> should
        |> be_equal(#(Ok(expected), #(attempt_id(), None)))
        |> or_fail_with(
          "Expected the provider reply to precede settlement and suppress the hedge",
        )
      },
    ),
  ])
}

fn call(attempt, run, gate) {
  let model =
    provider(
      name: "dream_mock",
      settings: create_settings(),
      send: run,
      describe: fn(_) { capabilities() },
    )
  Candidate(attempt, model, gate)
}

fn reply(_, _, _) {
  Ok(receipt().response)
}

fn forbidden(_, _, _) {
  panic as "unexpected dispatch"
}

fn other() {
  ModelAttempt(AttemptId(nil), attempt().request)
}

fn gate() {
  Admission(fn(_) { Ok(Nil) }, fn(_, _) { Ok([]) }, fn(_, _, _) { Ok(Nil) })
}

fn control() {
  HedgeControl(fn(_) { Ok(Nil) }, fn(_, _) { Ok(Nil) }, fn(_) { Ok(Nil) })
}

fn unscoped(reason) {
  agent_error_to_dream_error(AgentError(None, None, reason))
}

fn compete(primary_wins) {
  let timer = new_subject()
  let ready = new_subject()
  let second_ready = new_subject()
  let done = new_subject()
  let admissions = new_subject()
  let selected = new_subject()
  let cancelled = new_subject()
  let worker = new_subject()
  let first =
    call(
      attempt(),
      fn(_, _, events) {
        let current = new_subject()
        send(ready, current)
        let signal = receive_forever(current)
        let go = new_subject()
        send(timer, go)
        run_first(primary_wins, signal, go, events, worker)
      },
      tracking(admissions),
    )
  let second =
    call(
      other(),
      fn(_, _, events) {
        let current = new_subject()
        send(second_ready, current)
        let go = receive_forever(current)
        case primary_wins {
          True -> {
            send(worker, self())
            send(go, Nil)
            receive_forever(new_subject())
          }
          False -> {
            send(events, TextDelta("private"))
            Ok(receipt().response)
          }
        }
      },
      tracking(admissions),
    )
  let clock =
    HedgeControl(
      fn(signal) {
        send(done, signal)
        Ok(Nil)
      },
      fn(id, other) {
        send(selected, #(id, other))
        Ok(Nil)
      },
      fn(id) {
        send(cancelled, id)
        Ok(Nil)
      },
    )
  let outcome = new_subject()
  let _owner =
    spawn_unlinked(fn() { send(outcome, race(first, second, clock)) })
  send(receive_forever(ready), receive_forever(done))
  send(receive_forever(second_ready), receive_forever(timer))
  let result = receive_forever(outcome)
  #(
    result,
    [receive_forever(admissions), receive_forever(admissions)],
    receive_forever(selected),
    #(receive_forever(cancelled), is_alive(receive_forever(worker))),
  )
}

fn tracking(admissions) {
  Admission(..gate(), admit: fn(work: ModelAttempt, _) {
    send(admissions, work.id)
    Ok([])
  })
}

fn broken(_, _, events) {
  send(events, TextDelta("private"))
  panic as "provider failed after output"
}

fn blocked() {
  let started = new_subject()
  let first =
    call(
      attempt(),
      fn(_, _, _) {
        send(started, self())
        receive_forever(new_subject())
      },
      gate(),
    )
  let owner =
    spawn_unlinked(fn() {
      let _outcome = race(first, call(other(), forbidden, gate()), control())
      Nil
    })
  #(owner, receive_forever(started))
}

fn lose_owner(owner, worker) {
  let selector =
    new_selector() |> select_specific_monitor(monitor(worker), identity)
  kill(owner)
  let assert ProcessDown(_, _, _) = selector_receive_forever(selector)
  is_alive(worker)
}

fn complete_pair(primary_first, accept_second, settlement) {
  let primary = new_subject()
  let secondary = new_subject()
  let timer = new_subject()
  let result = new_subject()
  let first = call(attempt(), forbidden, controlled_gate(primary))
  let second = call(other(), reply, controlled_gate(secondary))
  let clock =
    HedgeControl(
      ..control(),
      arm: fn(signal) {
        send(timer, signal)
        Ok(Nil)
      },
      reconcile: fn(_) { settlement },
    )
  let _owner = spawn_unlinked(fn() { send(result, race(first, second, clock)) })
  let left = receive_forever(primary)
  send(receive_forever(timer), Nil)
  let right = receive_forever(secondary)
  let #(earlier, later) = case primary_first {
    True -> #(left, right)
    False -> #(right, left)
  }
  let selector =
    new_selector() |> select_specific_monitor(monitor(earlier.0), identity)
  send(earlier.1, False)
  let assert ProcessDown(_, _, _) = selector_receive_forever(selector)
  send(later.1, accept_second)
  receive_forever(result)
}

fn controlled_gate(target) {
  Admission(..gate(), enter: fn(_) {
    let decision = new_subject()
    send(target, #(self(), decision))
    case receive_forever(decision) {
      True -> Ok(Nil)
      False -> Error(problem(OwnershipLost))
    }
  })
}

fn settlement_race() {
  let ready = new_subject()
  let barrier = new_subject()
  let charges = new_subject()
  let timer = new_subject()
  let pending = new_subject()
  let outcome = new_subject()
  let budget =
    Admission(..gate(), admit: fn(_, _) {
      Ok([BudgetEntry("shared", Reservation)])
    })
  let first =
    call(
      attempt(),
      fn(_, _, _) {
        let gate = new_subject()
        send(ready, gate)
        receive_forever(gate)
        reply(Nil, Nil, Nil)
      },
      Admission(..budget, finish: fn(_, _, report) {
        send(charges, #(attempt_id(), report))
        receive_forever(new_subject())
      }),
    )
  let second =
    call(
      other(),
      reply,
      Admission(..budget, finish: fn(_, _, report) {
        send(charges, #(AttemptId(nil), report))
        Ok(Nil)
      }),
    )
  let clock =
    HedgeControl(
      arm: fn(signal) {
        send(timer, signal)
        Ok(Nil)
      },
      select: fn(_, _) {
        let gate = new_subject()
        send(barrier, gate)
        receive_forever(gate)
        Ok(Nil)
      },
      reconcile: fn(id) {
        send(pending, id)
        Ok(Nil)
      },
    )
  let _owner =
    spawn_unlinked(fn() { send(outcome, race(first, second, clock)) })
  let unblock = receive_forever(ready)
  send(receive_forever(timer), Nil)
  let secondary = receive_forever(charges)
  send(unblock, Nil)
  let original = receive_forever(charges)
  send(receive_forever(barrier), Nil)
  #(receive_forever(outcome), original, secondary, receive_forever(pending))
}

fn run_first(primary_wins, signal, go, events, worker) {
  case primary_wins {
    True -> {
      send(signal, Nil)
      receive_forever(go)
      send(events, TextDelta("private"))
      Ok(receipt().response)
    }
    False -> {
      send(worker, self())
      send(signal, Nil)
      receive_forever(new_subject())
    }
  }
}

fn blocked_settlement() {
  let timer = new_subject()
  let pending = new_subject()
  let chosen = new_subject()
  let finished = new_subject()
  let slow =
    Admission(..gate(), finish: fn(_, _, _) {
      let release = new_subject()
      send(pending, release)
      receive_forever(release)
      Ok(Nil)
    })
  let clock =
    HedgeControl(
      ..control(),
      arm: fn(signal) {
        send(timer, signal)
        Ok(Nil)
      },
      select: fn(winner, loser) {
        send(chosen, #(winner, loser))
        Ok(Nil)
      },
    )
  let first = call(attempt(), reply, slow)
  let second = call(other(), reply, gate())
  let _owner =
    spawn_unlinked(fn() { send(finished, race(first, second, clock)) })
  let release = receive_forever(pending)
  send(receive_forever(timer), Nil)
  let selection = receive_forever(chosen)
  send(release, Nil)
  #(receive_forever(finished), selection)
}
