import dream_access.{create_agent_ref}
import dream_agent/agent.{
  type Agent, agent, create_binding, get_completion_topic,
}
import dream_agent/config.{
  add_schedule, create_config, get_schedules, validate_config,
}
import dream_agent/error.{AgentError}
import dream_agent/failure.{ScheduleInvalid, SchedulePrecisionLoss}
import dream_agent/identity.{DefinitionVersion}
import dream_agent/outcome.{ConfigInvalid, RuleScopeMismatch}
import dream_agent/schedule.{
  DailyAt, Every, ScheduleClock, StoredTime, Tick, daily_at, every,
  one_organization, schedule, validate_schedule,
}
import dream_agent/timer.{Armed, Checked, FireFailed, Fired, Inactive}
import dream_agent/topic.{MessageId, create_text_topic}
import dream_errors.{Failed, Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil, to_string}
import gleam/option.{None, Some}
import gleam/time/calendar.{TimeOfDay}
import gleam/time/duration.{nanoseconds, seconds}
import gleam/time/timestamp.{add, from_unix_seconds}
import snippets/check_schedule.{build_tick}
import snippets/daily_schedule.{build_digest}
import snippets/interval_schedule.{advance_clock, plan_stored_tick, recurring}
import snippets/registered_schedules.{get_names}
import snippets/schedule_clock.{restore_schedule}
import snippets/tenant_time.{effective_time}

pub fn tests() -> TestSuite {
  describe("Scheduled messages", [
    it(
      "load one stored cadence while preserving the registered code and audience",
      fn() {
        // Arrange
        let assert Ok(plan) =
          draft() |> daily_at(hour: 8, minute: 0) |> validate_schedule
        let period = Every(seconds(9))
        let read = fn(tenant, name) {
          Ok(Some(StoredTime(tenant, name, period)))
        }
        // Act
        let assert Ok(updated) = effective_time(plan, "tenant", read)
        // Assert
        #(
          updated.cadence,
          updated.name,
          updated.build,
          updated.load,
          updated.load(Nil),
        )
        |> should
        |> be_equal(#(period, "clock", plan.build, plan.load, Ok(["tenant"])))
        |> or_fail_with("A stored time can only replace the clock")
      },
    ),
    it("restore the registered cadence only when a time is absent", fn() {
      // Arrange
      let assert Ok(plan) =
        draft() |> daily_at(hour: 8, minute: 0) |> validate_schedule
      // Act
      let actual = #(
        effective_time(plan, "tenant", fn(_, _) { Ok(None) }),
        effective_time(plan, "tenant", fn(_, _) { invalid() }),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(plan), invalid()))
      |> or_fail_with("Storage failures cannot establish absence")
    }),
    it("refuse rows for another organization or schedule", fn() {
      // Arrange
      let assert Ok(plan) = draft() |> every(seconds(1)) |> validate_schedule
      let cadence = DailyAt(TimeOfDay(0, 0, 0, 0))
      let wrong_scope =
        Error(Failed(
          "Rule scope mismatch",
          AgentError(None, None, RuleScopeMismatch),
        ))
      // Act
      let actual = #(
        effective_time(plan, "tenant", fn(_, name) {
          Ok(Some(StoredTime("other", name, cadence)))
        }),
        effective_time(plan, "tenant", fn(tenant, _) {
          Ok(Some(StoredTime(tenant, "other", cadence)))
        }),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(wrong_scope, wrong_scope))
      |> or_fail_with(
        "A valid cadence still needs the exact tenant and schedule",
      )
    }),
    it("refuse a malformed saved time without fallback", fn() {
      // Arrange
      let assert Ok(plan) = draft() |> every(seconds(1)) |> validate_schedule
      let read = fn(tenant, name) {
        Ok(Some(StoredTime(tenant, name, Every(seconds(0)))))
      }
      // Act
      let actual = effective_time(plan, "tenant", read)
      // Assert
      actual
      |> should
      |> be_equal(invalid())
      |> or_fail_with("Protect planning against a malformed row")
    }),
    it("reject a zero period at registration", fn() {
      // Arrange
      let config = create_config() |> add_schedule(draft() |> every(seconds(0)))
      // Act
      let actual = validate_config(config)
      // Assert
      actual
      |> should
      |> be_equal(invalid())
      |> or_fail_with("A period must advance the requested instant")
    }),
    it("reject a negative fractional period", fn() {
      // Arrange
      let period = nanoseconds(-1)
      // Act
      let actual = recurring(draft(), period)
      // Assert
      actual
      |> should
      |> be_equal(invalid())
      |> or_fail_with("Do not compare the magnitude of a negative duration")
    }),
    it("reject an interval earlier than minus one second", fn() {
      // Arrange
      let period = nanoseconds(-1_000_000_001)
      // Act
      let actual = recurring(draft(), period)
      // Assert
      actual
      |> should
      |> be_equal(invalid())
      |> or_fail_with("Check the entire signed duration")
    }),
    it("preserve a nanosecond interval in a precise clock", fn() {
      // Arrange
      let anchor = from_unix_seconds(-1)
      let period = nanoseconds(1)
      let assert Ok(plan) = recurring(draft(), period)
      // Act
      let actual = advance_clock(plan, anchor)
      // Assert
      actual
      |> should
      |> be_equal(Ok(add(anchor, period)))
      |> or_fail_with("Do not round on the general clock path")
    }),
    it(
      "reject a period that loses precision even when its first instant aligns",
      fn() {
        // Arrange
        let anchor = add(from_unix_seconds(0), nanoseconds(500))
        let assert Ok(plan) = recurring(draft(), nanoseconds(1500))
        // Act
        let actual = plan_stored_tick(plan, anchor)
        // Assert
        actual
        |> should
        |> be_equal(precision_loss())
        |> or_fail_with("The second tick would drift")
      },
    ),
    it("reject an unrepresentable instant despite an exact interval", fn() {
      // Arrange
      let anchor = add(from_unix_seconds(0), nanoseconds(1))
      let assert Ok(plan) = recurring(draft(), nanoseconds(1000))
      // Act
      let actual = plan_stored_tick(plan, anchor)
      // Assert
      actual
      |> should
      |> be_equal(precision_loss())
      |> or_fail_with("The adapter cannot round the planned timestamp")
    }),
    it("advance by a whole microsecond across a second boundary", fn() {
      // Arrange
      let anchor = add(from_unix_seconds(-1), nanoseconds(999_999_000))
      let assert Ok(plan) = recurring(draft(), nanoseconds(1000))
      // Act
      let actual = plan_stored_tick(plan, anchor)
      // Assert
      actual
      |> should
      |> be_equal(Ok(from_unix_seconds(0)))
      |> or_fail_with("Keep the exact occurrence identity")
    }),
    it(
      "preserve the supplied anchor and advance from the previous planned tick",
      fn() {
        // Arrange
        let assert Ok(plan) = recurring(draft(), nanoseconds(1_000_001_000))
        let assert Ok(first) = plan_stored_tick(plan, from_unix_seconds(1))
        // Act
        let actual = plan_stored_tick(plan, first)
        // Assert
        actual
        |> should
        |> be_equal(Ok(add(from_unix_seconds(3), nanoseconds(2000))))
        |> or_fail_with("The calculation never consults wall time")
      },
    ),
    it("replace an invalid daily time with a period before registration", fn() {
      // Arrange
      let period = seconds(1)
      let config =
        create_config()
        |> add_schedule(
          draft() |> daily_at(hour: 25, minute: 0) |> every(period),
        )
      // Act
      let assert Ok(registry) = validate_config(config)
      let assert [plan] = get_schedules(registry)
      let actual = plan.cadence
      // Assert
      actual
      |> should
      |> be_equal(Every(period))
      |> or_fail_with("Keep the final cadence")
    }),
    it("replace an invalid period with a time before registration", fn() {
      // Arrange
      let daily = draft() |> every(seconds(0)) |> daily_at(hour: 1, minute: 2)
      let assert Ok(plan) = validate_schedule(daily)
      // Act
      let actual = plan_stored_tick(plan, from_unix_seconds(0))
      // Assert
      actual
      |> should
      |> be_equal(Ok(from_unix_seconds(3720)))
      |> or_fail_with("Use the next matching UTC time today")
    }),
    it("advance from the matching UTC time to the following day", fn() {
      // Arrange
      let assert Ok(plan) =
        validate_schedule(draft() |> daily_at(hour: 0, minute: 0))
      // Act
      let actual = advance_clock(plan, from_unix_seconds(0))
      // Assert
      actual
      |> should
      |> be_equal(Ok(from_unix_seconds(86_400)))
      |> or_fail_with("Do not schedule the same occurrence twice")
    }),
    it("advance to midnight after the current day has started", fn() {
      // Arrange
      let assert Ok(plan) =
        validate_schedule(draft() |> daily_at(hour: 0, minute: 0))
      // Act
      let actual = advance_clock(plan, from_unix_seconds(1))
      // Assert
      actual
      |> should
      |> be_equal(Ok(from_unix_seconds(86_400)))
      |> or_fail_with("Use the next day after today's scheduled time")
    }),
    it(
      "deliver the stored interval tick once it is due without rebuilding its identity",
      fn() {
        // Arrange
        let assert Ok(plan) = recurring(draft(), seconds(2))
        let assert Ok(planned) = plan_stored_tick(plan, from_unix_seconds(-2))
        let tick = Tick("clock", "tenant", nil, planned, MessageId(nil))
        let clock =
          ScheduleClock(
            fn(_) { Ok([tick]) },
            fn() { from_unix_seconds(3) },
            fn(_) { panic },
            fn(stored, _, publication) {
              let assert True = stored == tick
              let assert True =
                publication == Some(plan.build(planned, tick.message))
              Ok(Fired)
            },
          )
        // Act
        let actual = restore_schedule(plan, Nil, clock)
        // Assert
        actual
        |> should
        |> be_equal(Ok([Checked(tick, Fired)]))
        |> or_fail_with("Deliver the original planned message on recovery")
      },
    ),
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
      actual.cadence
      |> should
      |> be_equal(DailyAt(TimeOfDay(23, 59, 0, 0)))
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

fn precision_loss() {
  Error(Invalid(
    "Schedule would lose precision in PostgreSQL",
    AgentError(None, None, ConfigInvalid(SchedulePrecisionLoss("clock"))),
  ))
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
