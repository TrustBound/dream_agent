import dream_agent/timer.{
  type DecisionTimer, type TimerKeeper, type TimerOutcome, ArmFailed, Armed,
  Checked, DecisionTimer, FireFailed, Fired, Inactive, TimerKeeper,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/time/timestamp.{type Timestamp, from_unix_seconds}
import snippets/decision_timers.{recover, wake}

type Problem {
  Disconnected
  Unavailable
  Unconfirmed
  WrongTime
}

pub fn tests() -> TestSuite {
  describe("Decision timer recovery", [
    it("restore all due and future timers from their original deadlines", fn() {
      // Act
      let actual = recover(keeper())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          Checked("late", Fired),
          Checked("now", Fired),
          Armed("next"),
        ]),
      )
      |> or_fail_with(
        "Expected a check for each due timer and registration for the future timer",
      )
    }),
    it("leave an empty timeline empty", fn() {
      // Arrange
      let driver = TimerKeeper(..keeper(), load: fn() { Ok([]) })

      // Act
      let actual = recover(driver)

      // Assert
      actual
      |> should
      |> be_equal(Ok([]))
      |> or_fail_with("Expected no timers without a configured timeline")
    }),
    it("preserve a failed reload instead of reporting an empty timeline", fn() {
      // Arrange
      let driver = TimerKeeper(..keeper(), load: fn() { Error(Disconnected) })

      // Act
      let actual = recover(driver)

      // Assert
      actual
      |> should
      |> be_equal(Error(Disconnected))
      |> or_fail_with("Expected the original connection error")
    }),
    it(
      "keep every scheduling and firing failure beside the other results",
      fn() {
        // Arrange
        let driver =
          TimerKeeper(
            ..keeper(),
            arm: fn(_) { Error(Unavailable) },
            fire: reject,
          )

        // Act
        let actual = recover(driver)

        // Assert
        actual
        |> should
        |> be_equal(
          Ok([
            FireFailed("late", Unconfirmed),
            Checked("now", Inactive),
            ArmFailed("next", Unavailable),
          ]),
        )
        |> or_fail_with(
          "Expected each callback result to identify the original timer",
        )
      },
    ),
    it("arm an early delivery at its original deadline", fn() {
      // Arrange
      let timer = DecisionTimer("next", from_unix_seconds(11))

      // Act
      let actual = wake(timer, keeper())

      // Assert
      actual
      |> should
      |> be_equal(Armed("next"))
      |> or_fail_with("Expected the entire original registration")
    }),
    it("check the current store on duplicate delivery", fn() {
      // Arrange
      let driver = TimerKeeper(..keeper(), fire: reject)
      let timer = DecisionTimer("now", from_unix_seconds(10))

      // Act
      let actual = wake(timer, driver)

      // Assert
      actual
      |> should
      |> be_equal(Checked("now", Inactive))
      |> or_fail_with("Expected the store to report the retired timer")
    }),
  ])
}

fn keeper() -> TimerKeeper(String, Problem) {
  TimerKeeper(load: load, now: now, arm: arm, fire: fire)
}

fn load() -> Result(List(DecisionTimer(String)), Problem) {
  Ok([
    DecisionTimer("late", from_unix_seconds(9)),
    DecisionTimer("now", now()),
    DecisionTimer("next", from_unix_seconds(11)),
  ])
}

fn now() -> Timestamp {
  from_unix_seconds(10)
}

fn arm(timer: DecisionTimer(String)) -> Result(Nil, Problem) {
  case timer == DecisionTimer("next", from_unix_seconds(11)) {
    True -> Ok(Nil)
    False -> Error(WrongTime)
  }
}

fn fire(_key: String, at: Timestamp) -> Result(TimerOutcome, Problem) {
  case at == now() {
    True -> Ok(Fired)
    False -> Error(WrongTime)
  }
}

fn reject(key: String, _at: Timestamp) -> Result(TimerOutcome, Problem) {
  case key {
    "late" -> Error(Unconfirmed)
    _ -> Ok(Inactive)
  }
}
