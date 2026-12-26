import dream_agent/limit.{MemoryLimit}
import dream_agent/outcome.{StoppedAtLimit}
import dream_agent/worker.{
  Bytes, Cancelled, HeapStopped, HeapWords, Interrupted, Mebibytes,
  MemoryExceeded, Returned, SavedStop, Unconfirmed, UnsavedStop, WorkerCancelled,
  WorkerFailed, WorkerKilled, WorkerPolicy, create_memory_budget,
  run_application,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/erlang/process.{
  Killed, ProcessDown, kill, monitor, new_selector, new_subject, receive_forever,
  select_specific_monitor, selector_receive_forever, self, send, spawn_unlinked,
}
import gleam/function.{identity}
import gleam/option.{None, Some}
import gleam/string.{repeat}
import snippets/run_memory.{drive}

pub fn tests() -> TestSuite {
  describe("Worker memory", [
    it("enforce a run budget distinct from the tool allowance", fn() {
      // Arrange
      let assert Some(run) = create_memory_budget(HeapWords(200_000))
      let tools = worker_policy(None)
      // Act
      let actual = #(
        drive(Nil, get_heap, run, None, unexpected),
        run_application(Nil, operation: get_heap, policy: tools, override: None),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(Returned(200_000), Ok(100_000)))
      |> or_fail_with("Expected independent process budgets")
    }),
    it("commit a confirmed heap stop from the surviving owner", fn() {
      // Arrange
      let owner = self()
      let run = worker_policy(None).budget
      let expected = StoppedAtLimit(MemoryLimit(100_000))
      let save = fn(stop) {
        case #(self(), stop) == #(owner, expected) {
          True -> Ok(Nil)
          False -> Error(Nil)
        }
      }
      // Act
      let actual = drive(100_000, run_list, run, Some(confirm_heap), save)
      // Assert
      actual
      |> should
      |> be_equal(SavedStop(expected))
      |> or_fail_with("Expected one terminal memory outcome")
    }),
    it("retain a rejected memory stop for reconciliation", fn() {
      // Arrange
      let run = worker_policy(None).budget
      let expected = StoppedAtLimit(MemoryLimit(100_000))
      // Act
      let actual =
        drive(100_000, run_list, run, Some(confirm_heap), fn(_) {
          Error("stale")
        })
      // Assert
      actual
      |> should
      |> be_equal(UnsavedStop(expected, "stale"))
      |> or_fail_with("Expected the original stop without a restart")
    }),
    it("keep unconfirmed run deaths out of memory accounting", fn() {
      // Arrange
      let run = worker_policy(None).budget
      // Act
      let actual = drive(Nil, stop_worker, run, None, unexpected)
      // Assert
      actual
      |> should
      |> be_equal(Interrupted(WorkerKilled))
      |> or_fail_with("Expected no memory stop")
    }),
    it("stop the stage when the owner disappears", fn() {
      // Arrange
      let gate = new_subject()
      let owner = spawn_unlinked(fn() { run_waiter(gate) })
      let worker = receive_forever(gate)
      let selector =
        new_selector() |> select_specific_monitor(monitor(worker), identity)
      // Act
      kill(owner)
      let assert ProcessDown(_, _, actual) = selector_receive_forever(selector)
      // Assert
      actual
      |> should
      |> be_equal(Killed)
      |> or_fail_with("Expected the waiting stage to stop")
    }),
    it("reject a zero allowance", fn() {
      // Arrange
      let size = HeapWords(0)
      // Act
      let actual = create_memory_budget(size)
      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with("Expected the specified worker behavior")
    }),
    it("reject a negative allowance", fn() {
      // Arrange
      let size = Mebibytes(-1)
      // Act
      let actual = create_memory_budget(size)
      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with("Expected the specified worker behavior")
    }),
    it("reject partial words", fn() {
      // Arrange
      let size = Bytes(get_bytes(100_000) + 1)
      // Act
      let actual = create_memory_budget(size)
      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with("Expected the specified worker behavior")
    }),
    it("reject an unrepresentable heap", fn() {
      // Arrange
      let size = HeapWords(get_impossible())
      // Act
      let actual = create_memory_budget(size)
      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with("Expected the specified worker behavior")
    }),
    it("match exact bytes with words", fn() {
      // Arrange
      let size = Bytes(get_bytes(100_000))
      // Act
      let actual = create_memory_budget(size)
      // Assert
      actual
      |> should
      |> be_equal(create_memory_budget(HeapWords(100_000)))
      |> or_fail_with("Expected the specified worker behavior")
    }),
    it("count binary mebibytes", fn() {
      // Arrange
      let size = Mebibytes(1)
      // Act
      let actual = create_memory_budget(size)
      // Assert
      actual
      |> should
      |> be_equal(create_memory_budget(Bytes(1_048_576)))
      |> or_fail_with("Expected the specified worker behavior")
    }),
    it("inherit the harness budget", fn() {
      // Arrange
      let policy = worker_policy(None)
      // Act
      let actual =
        run_application(Nil, operation: get_heap, policy:, override: None)
      // Assert
      actual
      |> should
      |> be_equal(Ok(100_000))
      |> or_fail_with("Expected the specified worker behavior")
    }),
    it("honor the stage override", fn() {
      // Arrange
      let policy = worker_policy(None)
      let assert Some(other) = create_memory_budget(HeapWords(200_000))
      // Act
      let actual =
        run_application(
          Nil,
          operation: get_heap,
          policy:,
          override: Some(other),
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(200_000))
      |> or_fail_with("Expected the specified worker behavior")
    }),
    it("count shared binaries", fn() {
      // Arrange
      let policy = worker_policy(Some(confirm_heap))
      let input = repeat("x", 1_000_000)
      // Act
      let actual =
        run_application(input, operation: run_binary, policy:, override: None)
      // Assert
      actual
      |> should
      |> be_equal(Error(MemoryExceeded(100_000)))
      |> or_fail_with("Expected the specified worker behavior")
    }),
    it("count list allocations", fn() {
      // Arrange
      let policy = worker_policy(Some(confirm_heap))
      // Act
      let actual =
        run_application(100_000, operation: run_list, policy:, override: None)
      // Assert
      actual
      |> should
      |> be_equal(Error(MemoryExceeded(100_000)))
      |> or_fail_with("Expected the specified worker behavior")
    }),
    it("preserve unknown kills", fn() {
      // Arrange
      let policy = worker_policy(None)
      // Act
      let actual =
        run_application(Nil, operation: stop_worker, policy:, override: None)
      // Assert
      actual
      |> should
      |> be_equal(Error(WorkerKilled))
      |> or_fail_with("Expected the specified worker behavior")
    }),
    it("preserve inconclusive evidence", fn() {
      // Arrange
      let policy = worker_policy(Some(unknown))
      // Act
      let actual =
        run_application(Nil, operation: stop_worker, policy:, override: None)
      // Assert
      actual
      |> should
      |> be_equal(Error(WorkerKilled))
      |> or_fail_with("Expected the specified worker behavior")
    }),
    it("handle failed evidence", fn() {
      // Arrange
      let policy = worker_policy(Some(broken))
      // Act
      let actual =
        run_application(Nil, operation: stop_worker, policy:, override: None)
      // Assert
      actual
      |> should
      |> be_equal(Error(WorkerKilled))
      |> or_fail_with("Expected the specified worker behavior")
    }),
    it("distinguish cancellation", fn() {
      // Arrange
      let policy = worker_policy(Some(cancelled))
      // Act
      let actual =
        run_application(Nil, operation: stop_worker, policy:, override: None)
      // Assert
      actual
      |> should
      |> be_equal(Error(WorkerCancelled))
      |> or_fail_with("Expected the specified worker behavior")
    }),
    it("keep application failures private", fn() {
      // Arrange
      let policy = worker_policy(None)
      // Act
      let actual =
        run_application(Nil, operation: fail_worker, policy:, override: None)
      // Assert
      actual
      |> should
      |> be_equal(Error(WorkerFailed))
      |> or_fail_with("Expected the specified worker behavior")
    }),
  ])
}

fn worker_policy(evidence) {
  let assert Some(budget) = create_memory_budget(HeapWords(100_000))
  WorkerPolicy(budget, evidence)
}

fn confirm_heap(_) {
  HeapStopped
}

fn cancelled(_) {
  Cancelled
}

fn unknown(_) {
  Unconfirmed
}

fn broken(_) {
  panic as "no evidence"
}

fn stop_worker(_) {
  kill(self())
}

fn fail_worker(_: Nil) -> Nil {
  panic as "private"
}

@external(erlang, "dream_agent_worker_fixture", "inspect")
fn get_heap(input: Nil) -> Int

@external(erlang, "dream_agent_worker_fixture", "hold")
fn run_binary(input: String) -> Int

@external(erlang, "dream_agent_worker_fixture", "allocate")
fn run_list(count: Int) -> Int

@external(erlang, "dream_agent_worker_fixture", "byte_size_of_words")
fn get_bytes(count: Int) -> Int

@external(erlang, "dream_agent_worker_fixture", "impossible")
fn get_impossible() -> Int

fn run_waiter(gate) {
  run_application(
    gate,
    operation: wait_for_owner,
    policy: worker_policy(None),
    override: None,
  )
}

fn wait_for_owner(gate) -> Nil {
  send(gate, self())
  receive_forever(new_subject())
}

fn unexpected(_) -> Result(Nil, Nil) {
  panic as "unexpected save"
}
