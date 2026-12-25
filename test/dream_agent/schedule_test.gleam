import dream_access.{create_agent_ref}
import dream_agent/agent.{
  type Agent, agent, create_binding, get_completion_topic,
}
import dream_agent/config.{
  add_schedule, create_config, get_schedules, validate_config,
}
import dream_agent/error.{AgentError}
import dream_agent/failure.{ScheduleInvalid}
import dream_agent/identity.{DefinitionVersion}
import dream_agent/outcome.{ConfigInvalid}
import dream_agent/schedule.{
  ScheduleClock, Tick, daily_at, one_organization, schedule, validate_schedule,
}
import dream_agent/timer.{Armed, Checked, FireFailed, Fired, Inactive}
import dream_agent/topic.{MessageId, create_text_topic}
import dream_errors.{Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil, to_string}
import gleam/option.{None, Some}
import gleam/time/calendar.{TimeOfDay}
import gleam/time/timestamp.{from_unix_seconds}
import snippets/check_schedule.{build_tick}
import snippets/daily_schedule.{build_digest}
import snippets/registered_schedules.{get_names}
import snippets/schedule_clock.{restore_schedule}

pub fn tests() -> TestSuite {
  describe("Scheduled messages", [
    it("arm future occurrences without constructing early messages", fn() {
      // Arrange
      let assert Ok(plan) =
        validate_schedule(draft() |> daily_at(hour: 0, minute: 0))
      let tick =
        Tick("clock", "tenant", nil, from_unix_seconds(0), MessageId(nil))
      let clock =
        ScheduleClock(
          fn(_) { Ok([tick]) },
          fn() { from_unix_seconds(-1) },
          fn(original) {
            let assert True = original == tick
            Ok(Nil)
          },
          fn(_, _, _) { panic },
        )
      // Act
      let actual = restore_schedule(plan, Nil, clock)
      // Assert
      actual
      |> should
      |> be_equal(Ok([Armed(tick)]))
      |> or_fail_with("Only arm the original tick")
    }),
    it(
      "restore late messages at their planned instant and recheck membership",
      fn() {
        // Arrange
        let assert Ok(plan) =
          validate_schedule(draft() |> daily_at(hour: 0, minute: 0))
        let tick =
          Tick("clock", "tenant", nil, from_unix_seconds(0), MessageId(nil))
        let removed = Tick(..tick, organization: "removed")
        let late = from_unix_seconds(1)
        let expected = plan.build(tick.planned, tick.message)
        let clock =
          ScheduleClock(
            fn(_) { Ok([tick, removed]) },
            fn() { late },
            fn(_) { panic },
            fn(original, observed, publication) {
              check_delivery(
                original,
                observed,
                publication,
                tick,
                removed,
                late,
                expected,
              )
            },
          )
        // Act
        let actual = restore_schedule(plan, Nil, clock)
        // Assert
        actual
        |> should
        |> be_equal(Ok([Checked(tick, Fired), Checked(removed, Inactive)]))
        |> or_fail_with(
          "Preserve message identity and record the removed organization as skipped",
        )
      },
    ),
    it("refuse a tick belonging to another schedule", fn() {
      // Arrange
      let assert Ok(plan) =
        validate_schedule(draft() |> daily_at(hour: 0, minute: 0))
      let tick =
        Tick("other", "tenant", nil, from_unix_seconds(0), MessageId(nil))
      let clock =
        ScheduleClock(
          fn(_) { Ok([tick]) },
          fn() { tick.planned },
          fn(_) { panic },
          fn(_, _, _) { panic },
        )
      let assert Error(reason) = invalid()
      // Act
      let actual = restore_schedule(plan, Nil, clock)
      // Assert
      actual
      |> should
      |> be_equal(Ok([FireFailed(tick, reason)]))
      |> or_fail_with("Reject the changed plan before submission")
    }),
    it("register without loading organizations or building a message", fn() {
      // Arrange
      let config =
        build_digest(channel(), fn(_) { panic }, fn(_) { panic }, "tenant")
      // Act
      let actual = get_names(config)
      // Assert
      actual
      |> should
      |> be_equal(Ok(["digest", "evening"]))
      |> or_fail_with("Keep the declaration order")
    }),
    it("resolve the current organization list for each tick", fn() {
      // Arrange
      let config =
        build_digest(channel(), fn(_) { "body" }, fn(ids) { Ok(ids) }, "tenant")
      let assert Ok(registry) = validate_config(config)
      let assert [daily, local] = get_schedules(registry)
      // Act
      let actual = #(
        daily.load(["a", "b"]),
        daily.load(["c"]),
        local.load(["d"]),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(["a", "b"]), Ok(["c"]), Ok(["tenant"])))
      |> or_fail_with("Preserve the selected organizations")
    }),
    it("keep lookup failure distinct from an empty organization list", fn() {
      // Arrange
      let reason =
        Invalid(
          "lookup failed",
          AgentError(None, None, ConfigInvalid(ScheduleInvalid("source"))),
        )
      let config =
        build_digest(
          channel(),
          fn(_) { "body" },
          fn(_) { Error(reason) },
          "tenant",
        )
      let assert Ok(registry) = validate_config(config)
      let assert [daily, ..] = get_schedules(registry)
      // Act
      let actual = daily.load(Nil)
      // Assert
      actual
      |> should
      |> be_equal(Error(reason))
      |> or_fail_with("Return the original failure")
    }),
    it("replace the selected UTC time before validation", fn() {
      // Arrange
      let plan =
        draft()
        |> daily_at(hour: 25, minute: 0)
        |> daily_at(hour: 23, minute: 59)
      // Act
      let assert Ok(actual) = validate_schedule(plan)
      // Assert
      actual.utc
      |> should
      |> be_equal(TimeOfDay(23, 59, 0, 0))
      |> or_fail_with("Use the last time")
    }),
    it("reject an impossible UTC hour when starting", fn() {
      // Arrange
      let config =
        create_config()
        |> add_schedule(draft() |> daily_at(hour: 25, minute: 0))
      // Act
      let actual = validate_config(config)
      // Assert
      actual
      |> should
      |> be_equal(invalid())
      |> or_fail_with("Reject an invalid hour")
    }),
    it("reject an impossible UTC minute", fn() {
      // Arrange
      let plan = draft() |> daily_at(hour: 0, minute: 60)
      // Act
      let actual = validate_schedule(plan)
      // Assert
      actual
      |> should
      |> be_equal(invalid())
      |> or_fail_with("Reject an invalid minute")
    }),
    it("prevent a timer from impersonating a completed run", fn() {
      // Arrange
      let producer: Agent(Nil, String, String) = agent(name: "notes")
      let topic =
        producer
        |> create_binding(reference: create_agent_ref(nil))
        |> get_completion_topic
      let plan =
        schedule(
          name: "clock",
          to: topic,
          message: fn(_) { "fake" },
          for: one_organization("tenant"),
        )
        |> daily_at(hour: 0, minute: 0)
      // Act
      let actual = validate_schedule(plan)
      // Assert
      actual
      |> should
      |> be_equal(invalid())
      |> or_fail_with("Only named topics accept ticks")
    }),
    it(
      "build the publication with its planned time and original identity",
      fn() {
        // Arrange
        let plan = draft() |> daily_at(hour: 0, minute: 0)
        // Act
        let assert Ok(actual) =
          build_tick(plan, from_unix_seconds(0), MessageId(nil))
        // Assert
        #(
          actual.name,
          actual.version,
          actual.id,
          actual.key,
          actual.subject,
          actual.body,
        )
        |> should
        |> be_equal(#(
          "due",
          DefinitionVersion("v1"),
          MessageId(nil),
          to_string(nil),
          None,
          "\"planned\"",
        ))
        |> or_fail_with("Use the original topic and message")
      },
    ),
  ])
}

fn channel() {
  create_text_topic(name: "due", version: DefinitionVersion("v1"))
}

fn draft() {
  schedule(
    name: "clock",
    to: channel(),
    message: fn(time) {
      case time == from_unix_seconds(0) {
        True -> "planned"
        False -> "late"
      }
    },
    for: one_organization("tenant"),
  )
}

fn invalid() {
  Error(Invalid(
    "Invalid schedule",
    AgentError(None, None, ConfigInvalid(ScheduleInvalid("clock"))),
  ))
}

fn check_delivery(
  original,
  observed,
  publication,
  tick,
  removed,
  late,
  expected,
) {
  let assert True = observed == late
  case publication {
    Some(value) -> {
      let assert True = #(original, value) == #(tick, expected)
      Ok(Fired)
    }
    None -> {
      let assert True = original == removed
      Ok(Inactive)
    }
  }
}
