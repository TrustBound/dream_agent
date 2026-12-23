//// Exercise multiple callers with ordered mailbox handshakes and a logical clock.

import dream_agent/action.{type AttemptId, AttemptId}
import dream_agent/anthropic_test.{request}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{Overloaded, RateLimited}
import dream_agent/gate.{
  type Allocation, type Gate, type Gates, type ProviderKey, type Signal,
  type Turn, Granted, Idle, PauseUntil, Paused, ProviderKey, TurnRequested,
  TurnReturned, find_gate, handle_outcome, require_turn,
}
import dream_agent/mock_model.{type ScriptEvent, Closed, Exchange, Received}
import dream_agent/outcome.{
  type Reason, BudgetNotSet, ProviderFailed, ProviderGateMissing,
  ProviderGateStopped, ProviderTurnClosed,
}
import dream_agent/provider.{
  type AttemptOutcome, type AttemptResult, type ModelRequest, BudgetRefused,
  ConsultBackoff, ConsultGate, ModelFailed, ModelRequest, Recorded,
}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{namespace_dns, namespace_url, nil}
import gleam/erlang/process.{
  type Pid, type Subject, kill, monitor, new_selector, new_subject,
  receive_forever, select_specific_monitor, selector_receive_forever, self, send,
  spawn_unlinked,
}
import gleam/function.{identity}
import gleam/list.{append, map}
import gleam/option.{None, Some}
import snippets/adapter.{capabilities}
import snippets/admitted_request.{admitted_request}
import snippets/close_directory.{close_directory}
import snippets/finish_fixture.{finish_fixture}
import snippets/offer_turn.{offer_turn}
import snippets/scenario.{scenario}
import snippets/scripted_model.{scripted_model}
import snippets/turn_admission.{turn_admission}
import snippets/turn_directory.{turn_directory}

type Directory {
  Directory(
    key: ProviderKey,
    gates: Gates,
    gate: Gate,
    signals: Subject(Signal),
  )
}

type Waiter {
  Waiter(pid: Pid, reply: Subject(Result(Turn, Error(AgentError))))
}

type Offer =
  Result(Allocation, Error(AgentError))

type Completion =
  Result(Nil, Error(AgentError))

pub fn tests() -> TestSuite {
  describe("Shared provider gate", [
    it(
      "preserve the next organization when a queued competitor exits after a grant",
      fn() {
        // Arrange
        let pool = directory()

        let a = AttemptId(nil)
        let b = AttemptId(namespace_dns)
        let c = AttemptId(namespace_url)
        let first = enqueue(pool, "a", a)
        let second = enqueue(pool, "b", b)
        let other = enqueue(pool, "c", c)
        let assert Ok(Granted(_)) = offer_turn(pool.gate, 0)
        let assert Ok(_) = receive_forever(first.reply)
        stop_caller(second.pid)

        // Act
        let actual = orders(pool, [other])

        // Assert
        actual
        |> should
        |> be_equal([Ok(Granted(c)), Ok(Idle)])
        |> or_fail_with(
          "Expected the operation to preserve the next organization when a queued competitor exits after a grant",
        )
      },
    ),
    it("skip a burst without reversing the original organization queue", fn() {
      // Arrange
      let pool = directory()

      let a = AttemptId(nil)
      let b = AttemptId(namespace_dns)
      let c = AttemptId(namespace_url)
      let first = enqueue(pool, "a", a)
      let second = enqueue(pool, "a", b)
      let other = enqueue(pool, "b", c)

      // Act
      let actual = orders(pool, [first, second, other])

      // Assert
      actual
      |> should
      |> be_equal([Ok(Granted(a)), Ok(Granted(c)), Ok(Granted(b)), Ok(Idle)])
      |> or_fail_with(
        "Expected the operation to skip a burst without reversing the original organization queue",
      )
    }),
    it("give a late competitor the next turn even with earlier arrivals", fn() {
      // Arrange
      let pool = directory()

      let a = AttemptId(nil)
      let b = AttemptId(namespace_dns)
      let c = AttemptId(namespace_url)
      let first = enqueue(pool, "a", a)
      let second = enqueue(pool, "a", b)
      let assert Ok(Granted(_)) = offer_turn(pool.gate, 0)
      let assert Ok(_) = receive_forever(first.reply)
      let other = enqueue(pool, "b", c)

      // Act
      let actual = orders(pool, [second, other])

      // Assert
      actual
      |> should
      |> be_equal([Ok(Granted(c)), Ok(Granted(b)), Ok(Idle)])
      |> or_fail_with(
        "Expected the operation to give a late competitor the next turn even with earlier arrivals",
      )
    }),
    it(
      "honor a rate response once for all callers on that key through provider admission",
      fn() {
        // Arrange
        let pool = directory()

        // Act
        let actual = run_script(pool)

        // Assert
        actual
        |> should
        |> be_equal(#(
          Recorded(rate_failure(75)),
          PauseUntil(pool.key, 175),
          Ok(Paused(175)),
          Ok(Granted(AttemptId(namespace_dns))),
          Ok(Granted(AttemptId(namespace_url))),
          Received(input()),
          Closed([]),
        ))
        |> or_fail_with(
          "Expected the operation to honor a rate response once for all callers on that key through provider admission",
        )
      },
    ),
    it("share registrations without delaying a different key", fn() {
      // Arrange
      let pool = directory()

      let assert Ok(other_gate) =
        find_gate(ProviderKey(namespace_url), pool.gates)
      let first = acquire(pool, AttemptId(nil))
      let second =
        enqueue(Directory(..pool, gate: other_gate), "b", AttemptId(nil))

      // Act
      let actual = independent(pool, other_gate, second, first)

      // Assert
      actual
      |> should
      |> be_equal(#(True, Ok(Paused(34)), Ok(Granted(AttemptId(nil)))))
      |> or_fail_with(
        "Expected the operation to share registrations without delaying a different key",
      )
    }),
    it(
      "ignore shorter overlapping pauses and extend only to a later deadline",
      fn() {
        // Arrange
        let pool = directory()

        let first = acquire(pool, AttemptId(nil))
        let second = acquire(pool, AttemptId(namespace_dns))
        let third = acquire(pool, AttemptId(namespace_url))

        // Act
        let actual = overlap(pool, first, second, third)

        // Assert
        actual
        |> should
        |> be_equal(#(
          PauseUntil(pool.key, 60),
          PauseUntil(pool.key, 75),
          Ok(Paused(75)),
          Ok(Idle),
        ))
        |> or_fail_with(
          "Expected the operation to ignore shorter overlapping pauses and extend only to a later deadline",
        )
      },
    ),
    it("reject a duplicate completion without creating a second pause", fn() {
      // Arrange
      let pool = directory()

      let turn = acquire(pool, AttemptId(nil))
      let assert Ok(Nil) =
        handle_outcome(turn, rate_failure(6), observed_milliseconds: 0)

      // Act
      let actual = duplicate(pool, turn)

      // Assert
      actual
      |> should
      |> be_equal(#(Error(problem(ProviderTurnClosed)), Ok(Idle)))
      |> or_fail_with(
        "Expected the operation to reject a duplicate completion without creating a second pause",
      )
    }),
    it("return unused capacity when budget admission refuses the request", fn() {
      // Arrange
      let pool = directory()

      let turn = acquire(pool, AttemptId(nil))

      // Act
      let actual = return_turn(pool, turn)

      // Assert
      actual
      |> should
      |> be_equal(TurnReturned(pool.key, AttemptId(nil)))
      |> or_fail_with(
        "Expected the operation to return unused capacity when budget admission refuses the request",
      )
    }),
    it("leave missing delays and other failures to the configured policy", fn() {
      // Arrange
      let pool = directory()

      let first = acquire(pool, AttemptId(nil))
      let second = acquire(pool, AttemptId(namespace_dns))

      // Act
      let actual = unpaused(pool, first, second)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Idle))
      |> or_fail_with(
        "Expected the operation to leave missing delays and other failures to the configured policy",
      )
    }),
    it("release a pending caller when the directory closes", fn() {
      // Arrange
      let pool = directory()

      let waiter = enqueue(pool, "a", AttemptId(nil))
      close_directory(pool.gates)

      // Act
      let actual = receive_forever(waiter.reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ProviderGateStopped)))
      |> or_fail_with(
        "Expected the operation to release a pending caller when the directory closes",
      )
    }),
    it("reject offers on a stopped gate", fn() {
      // Arrange
      let pool = directory()

      close_directory(pool.gates)

      // Act
      let actual = offer_turn(pool.gate, 4)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ProviderGateStopped)))
      |> or_fail_with(
        "Expected the operation to reject offers on a stopped gate",
      )
    }),
    it("reject a key outside this directory", fn() {
      // Act
      let actual = missing()

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ProviderGateMissing)))
      |> or_fail_with(
        "Expected the operation to reject a key outside this directory",
      )
    }),
    it("remove a departed waiter without losing its neighbor", fn() {
      // Arrange
      let pool = directory()

      let a = AttemptId(nil)
      let b = AttemptId(namespace_dns)
      let first = enqueue(pool, "a", a)
      let second = enqueue(pool, "a", b)
      stop_caller(first.pid)

      // Act
      let actual = orders(pool, [second])

      // Assert
      actual
      |> should
      |> be_equal([Ok(Granted(b)), Ok(Idle)])
      |> or_fail_with(
        "Expected the operation to remove a departed waiter without losing its neighbor",
      )
    }),
    it("drop an organization when its last waiter exits", fn() {
      // Arrange
      let pool = directory()

      let a = AttemptId(nil)
      let b = AttemptId(namespace_dns)
      let first = enqueue(pool, "a", a)
      stop_caller(first.pid)
      let other = enqueue(pool, "b", b)

      // Act
      let actual = orders(pool, [other])

      // Assert
      actual
      |> should
      |> be_equal([Ok(Granted(b)), Ok(Idle)])
      |> or_fail_with(
        "Expected the operation to drop an organization when its last waiter exits",
      )
    }),
    it("forget a grant when the caller exits before reporting a result", fn() {
      // Arrange
      let pool = directory()

      let waiter = enqueue(pool, "a", AttemptId(nil))
      let assert Ok(Granted(_)) = offer_turn(pool.gate, 0)
      let assert Ok(turn) = receive_forever(waiter.reply)
      stop_caller(waiter.pid)

      // Act
      let actual = abandoned(pool, turn)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ProviderTurnClosed)))
      |> or_fail_with(
        "Expected the operation to forget a grant when the caller exits before reporting a result",
      )
    }),
    it("close the gate when the owner exits", fn() {
      // Act
      let actual = owner_exit()

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ProviderGateStopped)))
      |> or_fail_with(
        "Expected the operation to close the gate when the owner exits",
      )
    }),
  ])
}

fn directory() -> Directory {
  let key = ProviderKey(nil)
  let signals = new_subject()
  let #(gates, loaded) =
    turn_directory([key, key, ProviderKey(namespace_url)], key, signals)
  let assert Ok(gate) = loaded
  Directory(key, gates, gate, signals)
}

fn enqueue(
  pool: Directory,
  organization: String,
  attempt: AttemptId,
) -> Waiter {
  let reply = new_subject()
  let owner = self()
  let pid =
    spawn_unlinked(fn() {
      let down =
        new_selector() |> select_specific_monitor(monitor(owner), identity)
      send(reply, require_turn(attempt, pool.gate, organization: organization))
      let _owner = selector_receive_forever(down)
      Nil
    })
  let assert TurnRequested(_, _) = receive_forever(pool.signals)
  Waiter(pid, reply)
}

fn orders(pool: Directory, waiters: List(Waiter)) -> List(Offer) {
  let results = map(waiters, fn(_) { offer_turn(pool.gate, 0) })
  let last = offer_turn(pool.gate, 0)
  close_directory(pool.gates)
  append(results, [last])
}

fn acquire(pool: Directory, attempt: AttemptId) -> Turn {
  let waiter = enqueue(pool, "a", attempt)
  let assert Ok(Granted(_)) = offer_turn(pool.gate, 0)
  let assert Ok(turn) = receive_forever(waiter.reply)
  turn
}

fn problem(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, reason))
}

fn input() -> ModelRequest {
  ModelRequest(..request([]), model: scripted_model())
}

fn rate_failure(delay: Int) -> AttemptOutcome(String) {
  ModelFailed(
    [],
    problem(ProviderFailed(input().reference, RateLimited(Some(delay)))),
    ConsultGate,
  )
}

fn run_script(
  pool: Directory,
) -> #(
  AttemptResult(String),
  Signal,
  Offer,
  Offer,
  Offer,
  ScriptEvent,
  ScriptEvent,
) {
  let events = new_subject()
  let #(script, provider) =
    scenario([Exchange(input(), Error(RateLimited(Some(75))))], events, fn(_) {
      capabilities()
    })
  let reply = new_subject()
  let admission =
    turn_admission(pool.gate, "a", fn() { 100 }, fn(_, _) { Ok([]) })
  let _worker =
    spawn_unlinked(fn() {
      send(
        reply,
        admitted_request(
          input(),
          provider,
          admission,
          AttemptId(nil),
          new_subject(),
        ),
      )
    })
  let assert TurnRequested(_, _) = receive_forever(pool.signals)
  let assert Ok(Granted(_)) = offer_turn(pool.gate, 95)
  let result = receive_forever(reply)
  let pause = receive_forever(pool.signals)
  let _first = enqueue(pool, "c", AttemptId(namespace_dns))
  let _second = enqueue(pool, "d", AttemptId(namespace_url))
  let early = offer_turn(pool.gate, 174)
  let first = offer_turn(pool.gate, 175)
  let second = offer_turn(pool.gate, 175)
  finish_fixture(script)
  close_directory(pool.gates)
  #(
    result,
    pause,
    early,
    first,
    second,
    receive_forever(events),
    receive_forever(events),
  )
}

fn independent(
  pool: Directory,
  other: Gate,
  waiter: Waiter,
  first: Turn,
) -> #(Bool, Offer, Offer) {
  let assert Ok(same) = find_gate(pool.key, pool.gates)
  let assert Ok(Nil) =
    handle_outcome(first, rate_failure(30), observed_milliseconds: 4)
  let shared = offer_turn(same, 20)
  let separate = offer_turn(other, 20)
  let assert Ok(_) = receive_forever(waiter.reply)
  close_directory(pool.gates)
  #(same == pool.gate, shared, separate)
}

fn overlap(
  pool: Directory,
  first: Turn,
  second: Turn,
  third: Turn,
) -> #(Signal, Signal, Offer, Offer) {
  let assert Ok(Nil) =
    handle_outcome(first, rate_failure(50), observed_milliseconds: 10)
  let assert Ok(Nil) =
    handle_outcome(second, rate_failure(15), observed_milliseconds: 15)
  let assert Ok(Nil) =
    handle_outcome(third, rate_failure(55), observed_milliseconds: 20)
  let result = #(
    receive_forever(pool.signals),
    receive_forever(pool.signals),
    offer_turn(pool.gate, 60),
    offer_turn(pool.gate, 75),
  )
  close_directory(pool.gates)
  result
}

fn duplicate(pool: Directory, turn: Turn) -> #(Completion, Offer) {
  let repeated =
    handle_outcome(turn, rate_failure(60), observed_milliseconds: 3)
  let resumed = offer_turn(pool.gate, 6)
  close_directory(pool.gates)
  #(repeated, resumed)
}

fn return_turn(pool: Directory, turn: Turn) -> Signal {
  let assert Ok(Nil) =
    handle_outcome(
      turn,
      BudgetRefused(problem(BudgetNotSet)),
      observed_milliseconds: 1,
    )
  close_directory(pool.gates)
  receive_forever(pool.signals)
}

fn unpaused(pool: Directory, first: Turn, second: Turn) -> Offer {
  let missing =
    ModelFailed(
      [],
      problem(ProviderFailed("a", RateLimited(None))),
      ConsultGate,
    )
  let overload =
    ModelFailed([], problem(ProviderFailed("b", Overloaded)), ConsultBackoff)
  let assert Ok(Nil) = handle_outcome(first, missing, observed_milliseconds: 3)
  let assert Ok(Nil) =
    handle_outcome(second, overload, observed_milliseconds: 4)
  let result = offer_turn(pool.gate, 4)
  close_directory(pool.gates)
  result
}

fn missing() -> Result(Gate, Error(AgentError)) {
  let #(gates, result) = turn_directory([], ProviderKey(nil), new_subject())
  close_directory(gates)
  result
}

fn stop_caller(pid: Pid) -> Nil {
  let down = new_selector() |> select_specific_monitor(monitor(pid), identity)
  kill(pid)
  let _exited = selector_receive_forever(down)
  Nil
}

fn abandoned(pool: Directory, turn: Turn) -> Completion {
  let result = handle_outcome(turn, rate_failure(1), observed_milliseconds: 7)
  close_directory(pool.gates)
  result
}

fn owner_exit() -> Result(Turn, Error(AgentError)) {
  let ready = new_subject()
  let finish = new_subject()
  let _pid =
    spawn_unlinked(fn() {
      let pool = directory()
      let closed = new_subject()
      send(ready, #(pool.gate, closed))
      let _stop = receive_forever(closed)
      send(finish, Nil)
    })
  let #(gate, closed) = receive_forever(ready)
  send(closed, Nil)
  receive_forever(finish)
  require_turn(AttemptId(nil), gate, organization: "a")
}
