//// Verify startup, isolation and recovery through the public runtime API.

import dream_access.{
  type Principal, Actor, Allow, ForPerson, GrantId, Principal, StandingInFor,
  add_approval, allow, ask, create_agent_ref, permission, role, rules,
}
import dream_agent/access.{ChangeSchedule, Operate}
import dream_agent/agent.{type AgentBinding, agent, create_binding, model}
import dream_agent/authorization.{
  type ManagedAuthority, type StandInKey, AccessDenied, Applied, Current,
  Inactive, ReviewRequired, StandInKey,
}
import dream_agent/config.{
  type Pin, type Registry, type StoredOutput, Pin, StoredOutput, add_agent,
  add_child, add_provider, add_registration, add_schedule, add_secret_text,
  create_config, create_registration, find_active_pin, restore_state,
  serialize_input, validate_config,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{type Run, ReaderId, Run, RunAudience, SharedOrder}
import dream_agent/failure.{
  DuplicateAgentName, DuplicateProvider, DuplicateSchedule, ExposedProbe,
  HiddenProbe, InactivePolicy, InvalidRegistryShutdown, InvalidRestartCount,
  InvalidRestartPeriod, InvalidWarmDuration, ScheduleInvalid, UnknownSchedule,
}
import dream_agent/goal.{Assessment, NotAssessed}
import dream_agent/identity.{DefinitionVersion, RunId, RunVersion, SessionId}
import dream_agent/migration.{schema_version}
import dream_agent/mock_model.{create_text_reply}
import dream_agent/outcome.{
  type Reason, Automatic, Completed, ConfigInvalid, Finished, IsolationFailed,
  OwnershipLost, ProviderTurn, RuleScopeMismatch, RunFinished, Running,
  RuntimeNotFound, RuntimeStartFailed, RuntimeStopFailed, SchemaOutOfDate,
  StandInChanged, StandInUnavailable, TextOutput, WaitingForTask,
}
import dream_agent/protection.{add_text, create_secrets}
import dream_agent/provider.{Model, ModelOptions}
import dream_agent/runtime.{
  type Activity, type DrainStore, type IdleDriver, type Isolation,
  type LiveAccess, type RegistryShutdown, type RestartPolicy, type Runtime,
  type RuntimeConfig, type RuntimeName, type StandIn, type StandInChange,
  type WaitingWorker, AllowRestarts, ApplyingFunction, CallingModel, DeleteTime,
  DrainAuthority, DrainReceipt, DrainStore, Idle, IdleDriver, IgnoreTimer,
  Isolated, IssueStandIn, KeepWarmFor, LiveAccess, LiveMetrics, MetricTimer,
  NoShutdownGrace, ParkImmediately, ParkWorker, Reactivated, RunningTool,
  RuntimeConfig, SaveTime, ScheduleRecovery, ScheduleWriter, ShutdownGrace,
  StandIn, StandInReader, StandInWriter, StayWarm, StillWaiting,
  StopOnFirstRestart, TraceModel, TraceTool, Unsafe, WaitingFor, WaitingWorker,
  WithdrawStandIn, WorkerReplaced, run_with_activity,
}
import dream_agent/schedule.{
  DailyAt, Every, ScheduleClock, Tick, daily_at, every, one_organization,
  schedule,
}
import dream_agent/timer.{ArmFailed, Checked, FireFailed, Fired}
import dream_agent/topic.{type Publication, MessageId, create_text_topic}
import dream_agent/trace.{
  type SpanDescription, AgentRun, CheckedContent, Exporter, ModelCall,
  ToolExecution, build_span, create_trace, run_span,
}
import dream_agent/turn.{
  type Plan, NeedModel, Produced, apply_reply, create_reply, get_plan,
}
import dream_agent/usage.{Usage}
import dream_errors.{type Error, Failed, get_cause}
import dream_test/matchers.{be_equal, be_greater_than, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/dict.{from_list}
import gleam/dynamic.{type Dynamic}
import gleam/erlang/process.{
  type Pid, type Subject, Killed, Normal, kill, monitor, new_selector,
  new_subject, receive_forever, select_specific_monitor,
  selector_receive_forever, self, send, spawn_unlinked,
}
import gleam/erlang/reference.{type Reference}
import gleam/option.{type Option, None, Some}
import gleam/time/duration.{type Duration, nanoseconds, seconds}
import gleam/time/timestamp.{add as advance, system_time}

import dream_agent/subagent.{TreeClaim}
import gleam/otp/actor.{InitExited, InitFailed}
import gleam/otp/static_supervisor.{
  OneForOne, add, new, restart_tolerance, start,
}
import gleam/otp/supervision.{Temporary, Transient}
import gleam/time/calendar.{TimeOfDay}
import rule_fixture.{current, editor}
import snippets/adapter.{adapter}
import snippets/close_intake.{close_intake}
import snippets/daily_schedule.{build_digest}
import snippets/edit_schedule.{change_time, restore_time}
import snippets/host_schedules.{deliver_tick, recover_clock}
import snippets/hosted_runtime.{hosted_runtime}
import snippets/idle_policy.{idle_policy}
import snippets/live_snapshot.{sample_workers}
import snippets/live_stand_in.{check_consent}
import snippets/local_runtime.{local_runtime}
import snippets/locate_runtime.{locate_runtime}
import snippets/metric_source.{register_source, release_source}
import snippets/named_definition.{named_definition}
import snippets/observe_workers.{observe_workers}
import snippets/parking.{parking}
import snippets/provider_activity.{provider_activity}
import snippets/registered.{text_definition}
import snippets/runtime_preflight.{runtime_preflight}
import snippets/runtime_snapshot.{runtime_snapshot}
import snippets/stand_in_actor.{identify_delegate}
import snippets/stand_in_records.{grant_consent, withdraw_consent}
import snippets/stop_selected.{stop_selected}
import snippets/warm_worker.{wait_for_work}

import snippets/traced_activity.{traced_activity}

type ActivityEvent {
  StartedSpan(Option(String), SpanDescription, Option(String))
  FinishedSpan(String, Bool)
  EndOfSpans
}

type Selection =
  Result(Pin, Error(AgentError))

type WarmEvent {
  Armed(Duration)
  Resumed(String)
  Parked(WaitingWorker)
  FailedWait(Error(AgentError))
  Returned
}

pub fn tests() -> TestSuite {
  describe("Managed runtime", [
    it(
      "apply the exact allowed cadence and record its authenticated editor",
      fn() {
        // Arrange
        let events = new_subject()
        let writer = time_writer(events)
        let plan = override_draft("digest") |> daily_at(hour: 21, minute: 5)
        let actor = Principal("lee", "red", ["stale"])
        let change = SaveTime("digest", DailyAt(TimeOfDay(21, 5, 0, 0)))
        // Act
        let actual = change_time(plan, writer, actor)
        // Assert
        let assert #(False, attempted, audit) = receive_forever(events)
        let assert #(True, applied, proof) = receive_forever(events)
        #(
          actual,
          attempted,
          applied,
          audit,
          proof.actor,
          proof.action.operation,
          proof.action.organization,
          proof.verdict,
        )
        |> should
        |> be_equal(#(
          Ok(Applied(Nil)),
          change,
          change,
          proof,
          Actor(ForPerson(editor()), []),
          ChangeSchedule,
          "red",
          Allow,
        ))
        |> or_fail_with(
          "Keep the refreshed identity and one checked time throughout",
        )
      },
    ),
    it(
      "replace the period and delete only the authenticated override by name",
      fn() {
        // Arrange
        let events = new_subject()
        let writer = time_writer(events)
        let draft = override_draft("evening")
        let plan = draft |> daily_at(hour: 9, minute: 0) |> every(seconds(7))
        // Act
        let actual = #(
          change_time(plan, writer, editor()),
          restore_time(draft, writer, editor()),
        )
        // Assert
        let assert #(False, saved, proof) = receive_forever(events)
        let assert #(True, applied, first) = receive_forever(events)
        let assert #(False, removed, audit) = receive_forever(events)
        let assert #(True, deleted, second) = receive_forever(events)
        #(
          actual,
          saved,
          removed,
          proof,
          applied,
          audit,
          deleted,
          second.action.operation,
        )
        |> should
        |> be_equal(#(
          #(Ok(Applied(Nil)), Ok(Applied(Nil))),
          SaveTime("evening", Every(seconds(7))),
          DeleteTime("evening"),
          first,
          saved,
          second,
          removed,
          ChangeSchedule,
        ))
        |> or_fail_with("Both edits require their own check and audit")
      },
    ),
    it("preserve a review request without applying the schedule", fn() {
      // Arrange
      let events = new_subject()
      let required = ask(answered_by: role("admin"))
      let policy =
        rules()
        |> allow(
          role("admin"),
          to: permission(ChangeSchedule) |> add_approval(required),
        )
      let writer =
        ScheduleWriter(
          ..time_writer(events),
          load_editor: fn(_, _) { Ok(current(policy)) },
          apply: fn(_, _, _) { panic },
        )
      // Act
      let actual = restore_time(override_draft("digest"), writer, editor())
      // Assert
      let assert #(False, target, record) = receive_forever(events)
      #(actual, target, record.action.operation)
      |> should
      |> be_equal(#(
        Ok(ReviewRequired(required)),
        DeleteTime("digest"),
        ChangeSchedule,
      ))
      |> or_fail_with("Review grants no write")
    }),
    it("audit current revocation before refusing the cadence change", fn() {
      // Arrange
      let events = new_subject()
      let lost =
        Inactive(Actor(ForPerson(editor()), []), "red", None, "revoked")
      let writer =
        ScheduleWriter(
          ..time_writer(events),
          load_editor: fn(_, _) { Ok(lost) },
          apply: fn(_, _, _) { panic },
        )
      // Act
      let actual =
        change_time(
          override_draft("digest") |> every(seconds(9)),
          writer,
          editor(),
        )
      // Assert
      let assert #(False, target, record) = receive_forever(events)
      #(actual, target, record.action.operation)
      |> should
      |> be_equal(#(
        Ok(AccessDenied("revoked")),
        SaveTime("digest", Every(seconds(9))),
        ChangeSchedule,
      ))
      |> or_fail_with("No edit survives loss of authority")
    }),
    it("reject the wrong editor and tenant before recording an edit", fn() {
      // Arrange
      let draft = override_draft("digest")
      let writer =
        ScheduleWriter(
          ..time_writer(new_subject()),
          record: fn(_, _, _) { panic },
          apply: fn(_, _, _) { panic },
        )
      let other = Principal("lee", "blue", ["admin"])
      let stranger = Principal("other", "red", ["admin"])
      // Act
      let actual = #(
        restore_time(draft, writer, other),
        restore_time(draft, writer, stranger),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(problem(RuleScopeMismatch)),
        Error(problem(RuleScopeMismatch)),
      ))
      |> or_fail_with("Reject substitution of either identity field")
    }),
    it(
      "reject a missing definition or invalid time before accessing the transaction",
      fn() {
        // Arrange
        let writer =
          ScheduleWriter(..time_writer(new_subject()), load_editor: fn(_, _) {
            panic
          })
        let bad = override_draft("digest") |> daily_at(hour: 24, minute: 0)
        let absent = override_draft("missing")
        // Act
        let actual = #(
          change_time(bad, writer, editor()),
          restore_time(absent, writer, editor()),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(problem(ConfigInvalid(ScheduleInvalid("digest")))),
          Error(problem(ConfigInvalid(UnknownSchedule("missing")))),
        ))
        |> or_fail_with("Validate the final clock and registration")
      },
    ),
    it(
      "propagate authority, audit and write failures at their original boundary",
      fn() {
        // Arrange
        let draft = override_draft("digest")
        let writer = time_writer(new_subject())
        let failure = problem(RuntimeNotFound)
        let unreadable =
          ScheduleWriter(
            ..writer,
            load_editor: fn(_, _) { Error(failure) },
            record: fn(_, _, _) { panic },
          )
        let unaudited =
          ScheduleWriter(
            ..writer,
            record: fn(_, _, _) { Error(failure) },
            apply: fn(_, _, _) { panic },
          )
        let rejected =
          ScheduleWriter(..writer, apply: fn(_, _, _) { Error(failure) })
        // Act
        let actual = #(
          restore_time(draft, unreadable, editor()),
          restore_time(draft, unaudited, editor()),
          restore_time(draft, rejected, editor()),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(Error(failure), Error(failure), Error(failure)))
        |> or_fail_with("Errors must abort the owning transaction")
      },
    ),
    it("leave a stopped clock idle until the same registration restarts", fn() {
      // Arrange
      let name = clock_name()
      let tick = occurrence("digest")
      let assert Ok(first) = local_runtime(name)
      let assert Ok(Nil) = stop_selected(first)
      let clock = silent_clock()
      // Act
      let actual = #(
        recover_clock(name, clock),
        deliver_tick(tick, name, clock),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(problem(RuntimeNotFound)),
        Error(problem(RuntimeNotFound)),
      ))
      |> or_fail_with("Do not access the clock outside a live registration")
    }),
    it("leave a runtime with no schedules alone", fn() {
      // Arrange
      let name = named("one")
      let assert Ok(runtime) = local_runtime(name)
      // Act
      let actual = recover_clock(name, silent_clock())
      let assert Ok(Nil) = stop_selected(runtime)
      // Assert
      actual
      |> should
      |> be_equal(Ok([]))
      |> or_fail_with("No schedules need a clock")
    }),
    it("restore later plans after a failed load and retain both results", fn() {
      // Arrange
      let name = clock_name()
      let assert Ok(runtime) = local_runtime(name)
      let evening = occurrence("evening")
      let later =
        Tick(
          ..evening,
          planned: advance(evening.planned, seconds(1)),
          timer: max,
        )
      let failure = problem(OwnershipLost)
      let clock =
        ScheduleClock(
          load_evening(_, failure, evening, later),
          fn() { evening.planned },
          fn(_) { Error(failure) },
          fn(_, _, _) { Error(failure) },
        )
      // Act
      let actual = recover_clock(name, clock)
      let assert Ok(Nil) = stop_selected(runtime)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          ScheduleRecovery("digest", Error(failure)),
          ScheduleRecovery(
            "evening",
            Ok([FireFailed(evening, failure), ArmFailed(later, failure)]),
          ),
        ]),
      )
      |> or_fail_with("Expose separate load, commit and arm failures")
    }),
    it("refuse an unknown schedule before consulting the clock", fn() {
      // Arrange
      let name = clock_name()
      let assert Ok(runtime) = local_runtime(name)
      // Act
      let actual = deliver_tick(occurrence("other"), name, silent_clock())
      let assert Ok(Nil) = stop_selected(runtime)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ConfigInvalid(UnknownSchedule("other")))))
      |> or_fail_with("A stale signal cannot select another registration")
    }),
    it(
      "refuse both ambiguous registrations while restoring the unrelated one",
      fn() {
        // Arrange
        let duplicate =
          schedule(
            name: "digest",
            to: digest_channel(),
            message: fn(_) { panic },
            for: one_organization("other"),
          )
          |> daily_at(hour: 0, minute: 0)
        let config = clock_settings()
        let assert Ok(name) =
          named_definition(
            RuntimeConfig(
              ..config,
              agents: add_schedule(config.agents, duplicate),
            ),
          )
        let assert Ok(runtime) = local_runtime(name)
        let clock =
          ScheduleClock(..silent_clock(), load: fn(key) {
            let assert "evening" = key
            Ok([])
          })
        let duplicate_error =
          problem(ConfigInvalid(DuplicateSchedule("digest")))
        // Act
        let actual = #(
          recover_clock(name, clock),
          deliver_tick(occurrence("digest"), name, clock),
        )
        let assert Ok(Nil) = stop_selected(runtime)
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok([
            ScheduleRecovery("digest", Error(duplicate_error)),
            ScheduleRecovery("evening", Ok([])),
            ScheduleRecovery("digest", Error(duplicate_error)),
          ]),
          Error(duplicate_error),
        ))
        |> or_fail_with("Never select a schedule by declaration order")
      },
    ),
    it("arm the original early signal without looking up another timer", fn() {
      // Arrange
      let name = clock_name()
      let assert Ok(runtime) = local_runtime(name)
      let tick = occurrence("digest")
      let clock =
        ScheduleClock(
          ..silent_clock(),
          now: fn() { advance(tick.planned, seconds(-1)) },
          arm: fn(received) {
            let assert True = received == tick
            Ok(Nil)
          },
        )
      // Act
      let actual = deliver_tick(tick, name, clock)
      let assert Ok(Nil) = stop_selected(runtime)
      // Assert
      actual
      |> should
      |> be_equal(Ok(timer.Armed(tick)))
      |> or_fail_with("Rearm the same stored occurrence before it falls due")
    }),
    it(
      "use bound services and the original message on delivery after restart",
      fn() {
        // Arrange
        let name = clock_name()
        let assert Ok(first) = local_runtime(name)
        let tick = occurrence("digest")
        let before = advance(tick.planned, seconds(-1))
        let after = advance(tick.planned, seconds(1))
        let clock =
          ScheduleClock(
            ..silent_clock(),
            load: load_digest(_, tick),
            now: fn() { before },
            arm: fn(_) { Ok(Nil) },
          )
        let assert Ok([
          ScheduleRecovery("digest", Ok([timer.Armed(pending)])),
          ScheduleRecovery("evening", Ok([])),
        ]) = recover_clock(name, clock)
        let assert Ok(Nil) = stop_selected(first)
        let assert Ok(second) = local_runtime(name)
        let due =
          ScheduleClock(
            ..silent_clock(),
            now: fn() { after },
            commit: fn(stored, observed, publication: Option(Publication)) {
              let assert Some(value) = publication
              let assert True =
                #(stored, observed, value.id, value.body)
                == #(tick, after, tick.message, "\"digest\"")
              Ok(Fired)
            },
          )
        // Act
        let actual = deliver_tick(pending, name, due)
        let assert Ok(Nil) = stop_selected(second)
        // Assert
        actual
        |> should
        |> be_equal(Ok(Checked(tick, Fired)))
        |> or_fail_with(
          "Resolve the same registered plan after a supervisor restart",
        )
      },
    ),
    it("route an excluded tenant through the matching plan's skip path", fn() {
      // Arrange
      let name = clock_name()
      let assert Ok(runtime) = local_runtime(name)
      let tick = occurrence("evening")
      let clock =
        ScheduleClock(
          ..silent_clock(),
          now: fn() { tick.planned },
          commit: fn(_, _, publication) {
            let assert None = publication
            Ok(timer.Inactive)
          },
        )
      // Act
      let actual = deliver_tick(tick, name, clock)
      let assert Ok(Nil) = stop_selected(runtime)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Checked(tick, timer.Inactive)))
      |> or_fail_with("The morning audience cannot authorize evening delivery")
    }),
    it(
      "return the current owner and original expiry on a live consent read",
      fn() {
        // Arrange
        let saved = active_consent()
        let reader =
          StandInReader(Ok(Some(saved)), grant_key().grant, read_consent)

        // Act
        let actual = check_consent(binding(), reader, operator("lab"))

        // Assert
        actual
        |> should
        |> be_equal(Ok(saved))
        |> or_fail_with(
          "Expected to return the current owner and original expiry",
        )
      },
    ),

    it("refuse an expired grant on a live consent read", fn() {
      // Arrange
      let saved = active_consent()
      let reader =
        StandInReader(
          Ok(Some(
            StandIn(..saved, checked_at: advance(saved.expires_at, seconds(1))),
          )),
          grant_key().grant,
          read_consent,
        )

      // Act
      let actual = check_consent(binding(), reader, operator("lab"))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInUnavailable)))
      |> or_fail_with("Expected to refuse an expired grant")
    }),

    it("refuse the expiry instant on a live consent read", fn() {
      // Arrange
      let saved = active_consent()
      let reader =
        StandInReader(
          Ok(Some(StandIn(..saved, checked_at: saved.expires_at))),
          grant_key().grant,
          read_consent,
        )

      // Act
      let actual = check_consent(binding(), reader, operator("lab"))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInUnavailable)))
      |> or_fail_with("Expected to refuse the expiry instant")
    }),

    it("refuse a withdrawn grant on a live consent read", fn() {
      // Arrange
      let saved = active_consent()
      let reader =
        StandInReader(
          Ok(Some(StandIn(..saved, withdrawn_at: Some(saved.issued_at)))),
          grant_key().grant,
          read_consent,
        )

      // Act
      let actual = check_consent(binding(), reader, operator("lab"))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInUnavailable)))
      |> or_fail_with("Expected to refuse a withdrawn grant")
    }),

    it("refuse another grant ID on a live consent read", fn() {
      // Arrange
      let saved = active_consent()
      let reader =
        StandInReader(
          Ok(Some(
            StandIn(
              ..saved,
              key: StandInKey(..saved.key, grant: GrantId("other")),
            ),
          )),
          grant_key().grant,
          read_consent,
        )

      // Act
      let actual = check_consent(binding(), reader, operator("lab"))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInUnavailable)))
      |> or_fail_with("Expected to refuse another grant ID")
    }),

    it("refuse a foreign tenant on a live consent read", fn() {
      // Arrange
      let saved = active_consent()
      let reader =
        StandInReader(
          Ok(Some(
            StandIn(
              ..saved,
              key: StandInKey(..saved.key, organization: "other"),
            ),
          )),
          grant_key().grant,
          read_consent,
        )

      // Act
      let actual = check_consent(binding(), reader, operator("lab"))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInUnavailable)))
      |> or_fail_with("Expected to refuse a foreign tenant")
    }),

    it("refuse another managed agent on a live consent read", fn() {
      // Arrange
      let saved = active_consent()
      let reader =
        StandInReader(
          Ok(Some(
            StandIn(
              ..saved,
              key: StandInKey(..saved.key, agent: create_agent_ref(max)),
            ),
          )),
          grant_key().grant,
          read_consent,
        )

      // Act
      let actual = check_consent(binding(), reader, operator("lab"))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInUnavailable)))
      |> or_fail_with("Expected to refuse another managed agent")
    }),

    it("refuse a different principal on a live consent read", fn() {
      // Arrange
      let saved = active_consent()
      let reader =
        StandInReader(
          Ok(Some(
            StandIn(..saved, owner: Principal(..saved.owner, id: "other")),
          )),
          grant_key().grant,
          read_consent,
        )

      // Act
      let actual = check_consent(binding(), reader, operator("lab"))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInUnavailable)))
      |> or_fail_with("Expected to refuse a different principal")
    }),

    it("refuse a foreign principal on a live consent read", fn() {
      // Arrange
      let saved = active_consent()
      let reader =
        StandInReader(
          Ok(Some(StandIn(..saved, owner: operator("other")))),
          grant_key().grant,
          read_consent,
        )

      // Act
      let actual = check_consent(binding(), reader, operator("lab"))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInUnavailable)))
      |> or_fail_with("Expected to refuse a foreign principal")
    }),

    it("protect an absent or forbidden grant on a live consent read", fn() {
      // Arrange

      let reader = StandInReader(Ok(None), grant_key().grant, read_consent)

      // Act
      let actual = check_consent(binding(), reader, operator("lab"))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInUnavailable)))
      |> or_fail_with("Expected to protect an absent or forbidden grant")
    }),

    it("preserve the store failure on a live consent read", fn() {
      // Arrange

      let reader =
        StandInReader(
          Error(problem(OwnershipLost)),
          grant_key().grant,
          read_consent,
        )

      // Act
      let actual = check_consent(binding(), reader, operator("lab"))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with("Expected to preserve the store failure")
    }),

    it("match the recorded grant when identifying a delegate", fn() {
      // Arrange
      let key = grant_key()
      let owner = operator("lab")

      // Act
      let actual = identify_delegate(binding(), owner, key)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Actor(StandingInFor(owner, key.grant), [key.agent])))
      |> or_fail_with("Expected to match the recorded grant")
    }),
    it("reject a foreign organization when identifying a delegate", fn() {
      // Arrange
      let key = grant_key()
      let owner = operator("lab")

      // Act
      let actual =
        identify_delegate(
          binding(),
          owner,
          StandInKey(..key, organization: "other"),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInChanged)))
      |> or_fail_with("Expected to reject a foreign organization")
    }),
    it("reject a different owner when identifying a delegate", fn() {
      // Arrange
      let key = grant_key()
      let owner = operator("lab")

      // Act
      let actual =
        identify_delegate(binding(), owner, StandInKey(..key, owner: "other"))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInChanged)))
      |> or_fail_with("Expected to reject a different owner")
    }),
    it("reject another agent when identifying a delegate", fn() {
      // Arrange
      let key = grant_key()
      let owner = operator("lab")

      // Act
      let actual =
        identify_delegate(
          binding(),
          owner,
          StandInKey(..key, agent: create_agent_ref(max)),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInChanged)))
      |> or_fail_with("Expected to reject another agent")
    }),
    it("save the exact agent, organization, owner and expiry", fn() {
      // Arrange
      let key = grant_key()
      let expiry = system_time()
      let requested = IssueStandIn(key, expiry)
      let writer =
        StandInWriter(#(requested, Ok(requested)), key.grant, record_consent)

      // Act
      let actual = grant_consent(binding(), writer, operator("lab"), expiry)

      // Assert
      actual
      |> should
      |> be_equal(Ok(key))
      |> or_fail_with(
        "Expected to save the exact agent, organization, owner and expiry",
      )
    }),
    it("reject a changed expiry", fn() {
      // Arrange
      let key = grant_key()
      let expiry = system_time()
      let requested = IssueStandIn(key, expiry)
      let writer =
        StandInWriter(
          #(requested, Ok(IssueStandIn(key, advance(expiry, seconds(1))))),
          key.grant,
          record_consent,
        )

      // Act
      let actual = grant_consent(binding(), writer, operator("lab"), expiry)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInChanged)))
      |> or_fail_with("Expected to reject a changed expiry")
    }),
    it("reject a substituted binding", fn() {
      // Arrange
      let key = grant_key()
      let expiry = system_time()
      let requested = IssueStandIn(key, expiry)
      let writer =
        StandInWriter(
          #(
            requested,
            Ok(IssueStandIn(
              StandInKey(..key, agent: create_agent_ref(max)),
              expiry,
            )),
          ),
          key.grant,
          record_consent,
        )

      // Act
      let actual = grant_consent(binding(), writer, operator("lab"), expiry)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInChanged)))
      |> or_fail_with("Expected to reject a substituted binding")
    }),
    it("propagate a refusal from the live store", fn() {
      // Arrange
      let key = grant_key()
      let expiry = system_time()
      let requested = IssueStandIn(key, expiry)
      let writer =
        StandInWriter(
          #(requested, Error(problem(OwnershipLost))),
          key.grant,
          record_consent,
        )

      // Act
      let actual = grant_consent(binding(), writer, operator("lab"), expiry)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with("Expected to propagate a refusal from the live store")
    }),
    it("withdraw the exact original grant", fn() {
      // Arrange
      let key = grant_key()
      let requested = WithdrawStandIn(key)
      let writer =
        StandInWriter(#(requested, Ok(requested)), key.grant, record_consent)

      // Act
      let actual = withdraw_consent(key, writer, operator("lab"))

      // Assert
      actual
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with("Expected to withdraw the exact original grant")
    }),
    it("refuse a different grant identifier", fn() {
      // Arrange
      let key = grant_key()
      let requested = WithdrawStandIn(key)
      let writer =
        StandInWriter(
          #(requested, Error(problem(OwnershipLost))),
          key.grant,
          record_consent,
        )

      // Act
      let actual =
        withdraw_consent(
          StandInKey(..key, grant: GrantId("other")),
          writer,
          operator("lab"),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInChanged)))
      |> or_fail_with("Expected to refuse a different grant identifier")
    }),
    it("refuse a foreign owner", fn() {
      // Arrange
      let key = grant_key()
      let requested = WithdrawStandIn(key)
      let writer =
        StandInWriter(
          #(requested, Error(problem(OwnershipLost))),
          key.grant,
          record_consent,
        )

      // Act
      let actual =
        withdraw_consent(
          StandInKey(..key, owner: "other"),
          writer,
          operator("lab"),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInChanged)))
      |> or_fail_with("Expected to refuse a foreign owner")
    }),
    it("refuse withdrawal across organizations", fn() {
      // Arrange
      let key = grant_key()
      let requested = WithdrawStandIn(key)
      let writer =
        StandInWriter(
          #(requested, Error(problem(OwnershipLost))),
          key.grant,
          record_consent,
        )

      // Act
      let actual =
        withdraw_consent(
          StandInKey(..key, organization: "other"),
          writer,
          operator("lab"),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInChanged)))
      |> or_fail_with("Expected to refuse withdrawal across organizations")
    }),
    it("reject a substituted withdrawal receipt", fn() {
      // Arrange
      let key = grant_key()
      let requested = WithdrawStandIn(key)
      let writer =
        StandInWriter(
          #(requested, Ok(WithdrawStandIn(StandInKey(..key, owner: "other")))),
          key.grant,
          record_consent,
        )

      // Act
      let actual = withdraw_consent(key, writer, operator("lab"))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(StandInChanged)))
      |> or_fail_with("Expected to reject a substituted withdrawal receipt")
    }),
    it("hibernate and reactivate with only refreshed committed state", fn() {
      // Arrange
      let runtime = live_runtime()
      let events = new_subject()
      let driver =
        IdleDriver(
          ..warm_driver(events),
          override: warm_override,
          refresh: refresh_worker,
        )

      // Act
      let pid =
        spawn_unlinked(fn() {
          wait_for_work(runtime, waiting_child(), "saved", driver)
        })
      let first = receive_forever(events)
      let asleep = wake_hibernating(pid)
      let actual = #(first, asleep, receive_forever(events))
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(#(Armed(seconds(4)), True, Resumed("refreshed")))
      |> or_fail_with("Expected a real hibernation and authorized reactivation")
    }),
    it("park at the original deadline after hibernation", fn() {
      // Arrange
      let runtime = live_runtime()
      let events = new_subject()
      let clocks = new_subject()

      // Act
      let pid =
        spawn_unlinked(fn() {
          let clock = new_subject()
          send(clocks, clock)
          let driver =
            IdleDriver(
              ..warm_driver(events),
              override: warm_override,
              elapsed: fn() { receive_forever(clock) },
            )
          wait_for_work(runtime, waiting_child(), "saved", driver)
        })
      let clock = receive_forever(clocks)
      send(clock, seconds(3))
      let first = receive_forever(events)
      let asleep = wake_hibernating(pid)
      send(clock, seconds(7))
      let actual = #(first, asleep, receive_forever(events))
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(#(Armed(seconds(4)), True, Parked(waiting_child())))
      |> or_fail_with("Expected a fenced park after the remaining time elapsed")
    }),
    it("use the runtime parking policy when no override is present", fn() {
      // Arrange
      let runtime = live_runtime()
      let events = new_subject()
      let base = warm_driver(events)
      let driver = base

      // Act
      wait_for_work(runtime, waiting_child(), "saved", driver)
      send(events, Returned)
      let actual = receive_forever(events)
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(Parked(waiting_child()))
      |> or_fail_with(
        "Expected to use the runtime parking policy when no override is present",
      )
    }),
    it("discard stale worker registrations", fn() {
      // Arrange
      let runtime = live_runtime()
      let events = new_subject()
      let base = warm_driver(events)
      let driver =
        IdleDriver(..base, refresh: fn(worker, state) {
          Ok(StillWaiting(WaitingWorker(..worker, instance: max), state))
        })

      // Act
      wait_for_work(runtime, waiting_child(), "saved", driver)
      send(events, Returned)
      let actual = receive_forever(events)
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(Returned)
      |> or_fail_with("Expected to discard stale worker registrations")
    }),
    it("discard the session after losing ownership", fn() {
      // Arrange
      let runtime = live_runtime()
      let events = new_subject()
      let base = warm_driver(events)
      let driver = IdleDriver(..base, refresh: fn(_, _) { Ok(WorkerReplaced) })

      // Act
      wait_for_work(runtime, waiting_child(), "saved", driver)
      send(events, Returned)
      let actual = receive_forever(events)
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(Returned)
      |> or_fail_with("Expected to discard the session after losing ownership")
    }),
    it("surface refresh errors before scheduling", fn() {
      // Arrange
      let runtime = live_runtime()
      let events = new_subject()
      let base = warm_driver(events)
      let driver =
        IdleDriver(..base, refresh: fn(_, _) { Error(problem(OwnershipLost)) })

      // Act
      wait_for_work(runtime, waiting_child(), "saved", driver)
      send(events, Returned)
      let actual = receive_forever(events)
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(FailedWait(problem(OwnershipLost)))
      |> or_fail_with("Expected to surface refresh errors before scheduling")
    }),
    it("surface a lost park transaction", fn() {
      // Arrange
      let runtime = live_runtime()
      let events = new_subject()
      let base = warm_driver(events)
      let driver =
        IdleDriver(..base, park: fn(_) { Error(problem(OwnershipLost)) })

      // Act
      wait_for_work(runtime, waiting_child(), "saved", driver)
      send(events, Returned)
      let actual = receive_forever(events)
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(FailedWait(problem(OwnershipLost)))
      |> or_fail_with("Expected to surface a lost park transaction")
    }),
    it("reject an invalid per-agent override", fn() {
      // Arrange
      let runtime = live_runtime()
      let events = new_subject()
      let base = warm_driver(events)
      let driver =
        IdleDriver(..base, override: fn(_) { Some(KeepWarmFor(seconds(0))) })

      // Act
      wait_for_work(runtime, waiting_child(), "saved", driver)
      send(events, Returned)
      let actual = receive_forever(events)
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(
        FailedWait(problem(ConfigInvalid(InvalidWarmDuration(seconds(0))))),
      )
      |> or_fail_with("Expected to reject an invalid per-agent override")
    }),
    it("close intake on the audited runtime instance", fn() {
      // Arrange
      let runtime = live_runtime()
      let events = new_subject()
      let original = access("lab")
      let current =
        LiveAccess(..original, record: fn(_, record) {
          send(events, record)
          Ok(Nil)
        })
      let verified = DrainReceipt(max, DrainAuthority(nil))
      let store =
        DrainStore(current, fn(authority, selected, record) {
          let assert True = selected == runtime
          let assert True = record == receive_forever(events)
          let assert True = authority == original.transaction
          Ok(verified)
        })
      // Act
      let actual = close_intake(runtime, store, operator("lab"))
      // Assert
      actual
      |> should
      |> be_equal(Ok(Applied(verified)))
      |> or_fail_with(
        "Expected drain to close intake on the audited runtime instance",
      )
    }),
    it("reject a stopped runtime before touching its replacement", fn() {
      // Arrange
      let runtime = live_runtime()
      let assert Ok(Nil) = stop_selected(runtime)
      let _replacement = live_runtime()
      let store = unavailable_store(access("lab"))
      // Act
      let actual = close_intake(runtime, store, operator("lab"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeNotFound)))
      |> or_fail_with(
        "Expected drain to reject a stopped runtime before touching its replacement",
      )
    }),
    it("preserve a revoked decision before touching admission", fn() {
      // Arrange
      let runtime = live_runtime()
      let original = access("lab")
      let store =
        unavailable_store(
          LiveAccess(
            ..original,
            transaction: Inactive(
              original.transaction.actor,
              "lab",
              None,
              "revoked",
            ),
          ),
        )
      // Act
      let actual = close_intake(runtime, store, operator("lab"))
      // Assert
      actual
      |> should
      |> be_equal(Ok(AccessDenied("revoked")))
      |> or_fail_with(
        "Expected drain to preserve a revoked decision before touching admission",
      )
    }),
    it("refuse a foreign operator without closing intake", fn() {
      // Arrange
      let runtime = live_runtime()
      let store = unavailable_store(access("other"))
      // Act
      let actual = close_intake(runtime, store, operator("lab"))
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(AccessDenied("The operator belongs to another organization.")),
      )
      |> or_fail_with(
        "Expected drain to refuse a foreign operator without closing intake",
      )
    }),
    it("retain required operator approval before starting a drain", fn() {
      // Arrange
      let runtime = live_runtime()
      let original = access("lab")
      let required = ask(answered_by: role("ops"))
      let policy =
        rules()
        |> allow(
          role("on-duty"),
          to: permission(Operate) |> add_approval(required),
        )
      let pending = Current(original.transaction.actor, "lab", None, policy)
      let store =
        unavailable_store(LiveAccess(..original, transaction: pending))
      // Act
      let actual = close_intake(runtime, store, operator("lab"))
      // Assert
      actual
      |> should
      |> be_equal(Ok(ReviewRequired(required)))
      |> or_fail_with(
        "Expected drain to retain required operator approval before starting a drain",
      )
    }),
    it("keep intake open on an audit failure", fn() {
      // Arrange
      let runtime = live_runtime()
      let store =
        unavailable_store(
          LiveAccess(..access("lab"), record: fn(_, _) {
            Error(problem(OwnershipLost))
          }),
        )
      // Act
      let actual = close_intake(runtime, store, operator("lab"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with("Expected drain to keep intake open on an audit failure")
    }),
    it("preserve the rejection of an unbound server instance", fn() {
      // Arrange
      let runtime = live_runtime()
      let store =
        DrainStore(access("lab"), fn(_, _, _) { Error(problem(OwnershipLost)) })
      // Act
      let actual = close_intake(runtime, store, operator("lab"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with(
        "Expected drain to preserve the rejection of an unbound server instance",
      )
    }),
    it("propagate unavailable operator evidence", fn() {
      // Arrange
      let runtime = live_runtime()
      let store =
        unavailable_store(
          LiveAccess(..access("lab"), load: fn(_, _) {
            Error(problem(OwnershipLost))
          }),
        )
      // Act
      let actual = close_intake(runtime, store, operator("lab"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with(
        "Expected drain to propagate unavailable operator evidence",
      )
    }),

    it("refuse a negative restart count before any schema read", fn() {
      // Act
      let actual = invalid(AllowRestarts(-1, 7), ShutdownGrace(3))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ConfigInvalid(InvalidRestartCount(-1)))))
      |> or_fail_with(
        "Expected the operation to refuse a negative restart count before any schema read",
      )
    }),
    it("reject a zero restart period before any schema read", fn() {
      // Act
      let actual = invalid(AllowRestarts(2, 0), ShutdownGrace(3))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ConfigInvalid(InvalidRestartPeriod(0)))))
      |> or_fail_with(
        "Expected the operation to reject a zero restart period before any schema read",
      )
    }),
    it("refuse zero enabled restarts before any schema read", fn() {
      // Act
      let actual = invalid(AllowRestarts(0, 7), ShutdownGrace(3))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ConfigInvalid(InvalidRestartCount(0)))))
      |> or_fail_with(
        "Expected the operation to refuse zero enabled restarts before any schema read",
      )
    }),
    it("reject a zero warm duration before checking the installation", fn() {
      // Arrange
      let zero = seconds(0)
      // Act
      let actual =
        runtime_preflight(
          create_config(),
          Nil,
          unexpected,
          unexpected_probe,
          AllowRestarts(2, 1),
          ShutdownGrace(3),
          KeepWarmFor(zero),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ConfigInvalid(InvalidWarmDuration(zero)))))
      |> or_fail_with("Use ParkImmediately for immediate parking")
    }),
    it("reject negative warm durations before allocating a runtime name", fn() {
      // Arrange
      let negative = nanoseconds(-1)
      let config =
        RuntimeConfig(
          ..settings("one", unexpected),
          idle: KeepWarmFor(negative),
        )
      // Act
      let actual = named_definition(config)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ConfigInvalid(InvalidWarmDuration(negative)))))
      |> or_fail_with("Reject even a fractional negative interval")
    }),
    it("preserve a positive warm duration shorter than a millisecond", fn() {
      // Arrange
      let policy = KeepWarmFor(nanoseconds(1))
      let config =
        RuntimeConfig(..settings("one", current_schema), idle: policy)
      let assert Ok(name) = named_definition(config)
      let assert Ok(runtime) = local_runtime(name)
      // Act
      let actual = idle_policy(runtime)
      // Assert
      actual
      |> should
      |> be_equal(policy)
      |> or_fail_with("Validation must not round the duration")
    }),
    it(
      "reject a zero period when stopping on first restart before any schema read",
      fn() {
        // Act
        let actual = invalid(StopOnFirstRestart(0), ShutdownGrace(3))

        // Assert
        actual
        |> should
        |> be_equal(Error(problem(ConfigInvalid(InvalidRestartPeriod(0)))))
        |> or_fail_with(
          "Expected the operation to reject a zero period when stopping on first restart before any schema read",
        )
      },
    ),
    it("reject a negative restart period before any schema read", fn() {
      // Act
      let actual = invalid(AllowRestarts(2, -1), ShutdownGrace(3))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ConfigInvalid(InvalidRestartPeriod(-1)))))
      |> or_fail_with(
        "Expected the operation to reject a negative restart period before any schema read",
      )
    }),
    it("reject zero enabled shutdown grace", fn() {
      // Act
      let actual = invalid(AllowRestarts(2, 7), ShutdownGrace(0))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ConfigInvalid(InvalidRegistryShutdown(0)))))
      |> or_fail_with(
        "Expected the operation to reject zero enabled shutdown grace",
      )
    }),
    it(
      "reject a negative shutdown instead of letting it become an infinite wait",
      fn() {
        // Act
        let actual = invalid(AllowRestarts(2, 7), ShutdownGrace(-1))

        // Assert
        actual
        |> should
        |> be_equal(Error(problem(ConfigInvalid(InvalidRegistryShutdown(-1)))))
        |> or_fail_with(
          "Expected the operation to reject a negative shutdown instead of letting it become an infinite wait",
        )
      },
    ),
    it(
      "reject a duplicate active name inside a tree before a schema read",
      fn() {
        // Arrange
        let original = settings("existing", unexpected)
        let nested =
          agent(name: "single")
          |> model(Model("example", "local", ModelOptions([])))
          |> create_binding(reference: create_agent_ref(max))
        let version = text_definition(DefinitionVersion("new"))
        let tree =
          create_registration(binding(), definition: version)
          |> add_child(create_registration(nested, definition: version))
        let agents =
          create_config() |> add_provider(adapter()) |> add_registration(tree)

        // Act
        let actual =
          runtime_preflight(
            agents,
            Nil,
            unexpected,
            unexpected_probe,
            original.restart,
            original.registry_shutdown,
            ParkImmediately,
          )

        // Assert
        actual
        |> should
        |> be_equal(Error(problem(ConfigInvalid(DuplicateAgentName("single")))))
        |> or_fail_with(
          "Runtime preflight must reject the nested duplicate before accessing storage",
        )
      },
    ),
    it("reject invalid registration before a schema read", fn() {
      // Arrange
      let invalid_config =
        create_config() |> add_provider(adapter()) |> add_provider(adapter())

      // Act
      let actual =
        runtime_preflight(
          invalid_config,
          Nil,
          unexpected,
          unexpected_probe,
          AllowRestarts(1, 6),
          ShutdownGrace(20),
          ParkImmediately,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ConfigInvalid(DuplicateProvider("example")))))
      |> or_fail_with(
        "Expected the operation to reject invalid registration before a schema read",
      )
    }),
    it("preserve a typed schema read failure", fn() {
      // Arrange
      let reason = problem(OwnershipLost)

      // Act
      let actual =
        runtime_preflight(
          create_config(),
          reason,
          fn(error) { Error(error) },
          unexpected_probe,
          AllowRestarts(1, 7),
          ShutdownGrace(4),
          ParkImmediately,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(reason))
      |> or_fail_with(
        "Expected the operation to preserve a typed schema read failure",
      )
    }),
    it("stop before probing an outdated schema", fn() {
      // Arrange
      let config =
        RuntimeConfig(
          ..settings("one", stale),
          run_isolation_probe: unexpected_probe,
        )
      let assert Ok(name) = named_definition(config)

      // Act
      let actual = local_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(SchemaOutOfDate(schema_version - 1, schema_version))),
      )
      |> or_fail_with("An old schema cannot run the new isolation probe")
    }),
    it("refuse to start when another tenant can see the test row", fn() {
      // Arrange
      let config =
        RuntimeConfig(
          ..settings("one", current_schema),
          run_isolation_probe: exposed,
        )
      let assert Ok(name) = named_definition(config)

      // Act
      let actual = local_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(IsolationFailed(ExposedProbe))))
      |> or_fail_with("A cross-tenant read must prevent startup")
    }),
    it("leave the name unregistered on a failed isolation probe", fn() {
      // Arrange
      let config =
        RuntimeConfig(
          ..settings("one", current_schema),
          run_isolation_probe: exposed,
        )
      let assert Ok(name) = named_definition(config)
      let assert Error(_) = local_runtime(name)

      // Act
      let actual = locate_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeNotFound)))
      |> or_fail_with("A failed isolation check cannot leave a visible runtime")
    }),
    it("report that a tenant cannot read its own test row", fn() {
      // Act
      let actual = preflight(Ok(Unsafe(HiddenProbe)))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(IsolationFailed(HiddenProbe))))
      |> or_fail_with("A hidden probe cannot establish isolation")
    }),
    it("refuse an inactive owner policy", fn() {
      // Act
      let actual = preflight(Ok(Unsafe(InactivePolicy)))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(IsolationFailed(InactivePolicy))))
      |> or_fail_with("The owner must also be subject to the tenant policy")
    }),
    it("preserve an isolation adapter failure", fn() {
      // Arrange
      let failure = problem(OwnershipLost)

      // Act
      let actual = preflight(Error(failure))

      // Assert
      actual
      |> should
      |> be_equal(Error(failure))
      |> or_fail_with("A failed probe cannot be treated as success")
    }),
    it("repeat the isolation check on a hosted restart", fn() {
      // Act
      let actual = restart_after_exposure()

      // Assert
      actual
      |> should
      |> be_equal(#(
        "Another tenant could read the probe",
        Error(problem(RuntimeNotFound)),
      ))
      |> or_fail_with("Old probe success cannot authorize a new supervisor")
    }),
    it("reject a stale installed schema", fn() {
      // Act
      let actual = check_schema(schema_version - 1)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(SchemaOutOfDate(schema_version - 1, schema_version))),
      )
      |> or_fail_with(
        "Expected the operation to reject a stale installed schema",
      )
    }),
    it("reject an unknown future schema", fn() {
      // Act
      let actual = check_schema(schema_version + 1)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(SchemaOutOfDate(schema_version + 1, schema_version))),
      )
      |> or_fail_with(
        "Expected the operation to reject an unknown future schema",
      )
    }),
    it(
      "accept explicit stop on first restart and immediate worker shutdown",
      fn() {
        // Arrange
        let assert Ok(empty) = validate_config(create_config())

        // Act
        let actual = check_schema(schema_version)

        // Assert
        actual
        |> should
        |> be_equal(Ok(empty))
        |> or_fail_with(
          "Expected the operation to accept explicit stop on first restart and immediate worker shutdown",
        )
      },
    ),
    it("keep the same agent identity isolated in independent registries", fn() {
      // Act
      let actual = pins()

      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Pin(create_agent_ref(nil), DefinitionVersion("one"))),
        Ok(Pin(create_agent_ref(nil), DefinitionVersion("two"))),
      ))
      |> or_fail_with(
        "Expected the operation to keep the same agent identity isolated in independent registries",
      )
    }),
    it(
      "run a registered agent turn without a team, scheduler or supervisor agent",
      fn() {
        // Arrange
        let registry = single("one")

        // Act
        let actual = finish(registry)

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(
            Produced(StoredOutput(
              Pin(create_agent_ref(nil), DefinitionVersion("one")),
              "\"done\"",
            )),
          ),
        )
        |> or_fail_with(
          "Expected the operation to run a registered agent turn without a team, scheduler or supervisor agent",
        )
      },
    ),
    it("refuse to name an invalid registration before reading storage", fn() {
      // Arrange
      let agents =
        create_config() |> add_provider(adapter()) |> add_provider(adapter())
      let settings =
        RuntimeConfig(
          agents,
          Nil,
          unexpected,
          unexpected_probe,
          AllowRestarts(1, 3),
          ShutdownGrace(7),
          ParkImmediately,
        )

      // Act
      let actual = named_definition(settings)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ConfigInvalid(DuplicateProvider("example")))))
      |> or_fail_with(
        "Expected the operation to refuse to name an invalid registration before reading storage",
      )
    }),
    it("leave a new name unregistered before startup", fn() {
      // Arrange
      let name = named("one")

      // Act
      let actual = locate_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeNotFound)))
      |> or_fail_with(
        "Expected the operation to leave a new name unregistered before startup",
      )
    }),
    it("return the schema failure to the direct caller", fn() {
      // Arrange
      let assert Ok(name) = named_definition(settings("one", stale))

      // Act
      let actual = local_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(SchemaOutOfDate(schema_version - 1, schema_version))),
      )
      |> or_fail_with(
        "Expected the operation to return the schema failure to the direct caller",
      )
    }),
    it("leave no registration after a failed preflight", fn() {
      // Arrange
      let assert Ok(name) = named_definition(settings("one", stale))
      let assert Error(_) = local_runtime(name)

      // Act
      let actual = locate_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeNotFound)))
      |> or_fail_with(
        "Expected the operation to leave no registration after a failed preflight",
      )
    }),
    it("report an exited startup process without killing its caller", fn() {
      // Arrange
      let assert Ok(name) = named_definition(settings("one", interrupted))

      // Act
      let actual = local_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeStartFailed(InitExited(Killed)))))
      |> or_fail_with(
        "Expected the operation to report an exited startup process without killing its caller",
      )
    }),
    it("give OTP a safe message for a failed schema read", fn() {
      // Arrange
      let assert Ok(name) = named_definition(settings("one", private_failure))
      let child = hosted_runtime(name, Temporary)

      // Act
      let actual = child.start()

      // Assert
      actual
      |> should
      |> be_equal(Error(InitFailed("Run ownership changed")))
      |> or_fail_with(
        "Expected the operation to give OTP a safe message for a failed schema read",
      )
    }),
    it("keep the runtime alive when a linked schema reader exits", fn() {
      // Arrange
      let assert Ok(name) = named_definition(settings("one", read_from_helper))
      let assert Ok(runtime) = local_runtime(name)

      // Act
      let actual = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with(
        "Expected the selected runtime to survive the reader's linked helper",
      )
    }),
    it("return the running instance from its name", fn() {
      // Arrange
      let name = named("one")
      let assert Ok(runtime) = local_runtime(name)

      // Act
      let actual = locate_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Ok(runtime))
      |> or_fail_with(
        "Expected the operation to return the running instance from its name",
      )
    }),
    it(
      "run the selected registration from a standalone supervised runtime",
      fn() {
        // Arrange
        let assert Ok(runtime) = local_runtime(named("one"))

        // Act
        let actual = finish(runtime_snapshot(runtime))

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(
            Produced(StoredOutput(
              Pin(create_agent_ref(nil), DefinitionVersion("one")),
              "\"done\"",
            )),
          ),
        )
        |> or_fail_with(
          "Expected the operation to run the selected registration from a standalone supervised runtime",
        )
      },
    ),
    it("keep equal agent references isolated across running supervisors", fn() {
      // Act
      let actual = running_pins()

      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Pin(create_agent_ref(nil), DefinitionVersion("one"))),
        Ok(Pin(create_agent_ref(nil), DefinitionVersion("two"))),
      ))
      |> or_fail_with(
        "Expected the operation to keep equal agent references isolated across running supervisors",
      )
    }),
    it("reject duplicate startup without taking down the calling process", fn() {
      // Arrange
      let name = named("one")
      let assert Ok(_) = local_runtime(name)

      // Act
      let actual = local_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeStartFailed(InitFailed("shutdown")))))
      |> or_fail_with(
        "Expected the operation to reject duplicate startup without taking down the calling process",
      )
    }),
    it("leave the first runtime available after a duplicate start", fn() {
      // Arrange
      let name = named("one")
      let assert Ok(first) = local_runtime(name)
      let assert Error(_) = local_runtime(name)

      // Act
      let actual = locate_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Ok(first))
      |> or_fail_with(
        "Expected the operation to leave the first runtime available after a duplicate start",
      )
    }),
    it("retain immediate parking in a directly started runtime", fn() {
      // Arrange
      let assert Ok(runtime) = local_runtime(named("one"))

      // Act
      let actual = idle_policy(runtime)
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(ParkImmediately)
      |> or_fail_with("Expected immediate parking to survive startup")
    }),
    it("recover the configured warm duration during runtime lookup", fn() {
      // Arrange
      let expected = KeepWarmFor(seconds(7))
      let config =
        RuntimeConfig(..settings("one", current_schema), idle: expected)
      let assert Ok(name) = named_definition(config)
      let assert Ok(runtime) = local_runtime(name)
      let assert Ok(found) = locate_runtime(name)

      // Act
      let actual = idle_policy(found)
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected lookup to retain the configured warm duration")
    }),
    it("park a committed wait immediately", fn() {
      // Arrange
      let claim = TreeClaim(RunId(nil), max, 1)
      let original =
        WaitingWorker("lab", RunId(max), RunVersion(nil), claim, nil)
      let config =
        RuntimeConfig(..settings("one", current_schema), idle: ParkImmediately)
      let assert Ok(name) = named_definition(config)
      let assert Ok(runtime) = local_runtime(name)
      let current = Some(original)

      // Act
      let actual = parking(runtime, original, current, seconds(0))
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(ParkWorker(original))
      |> or_fail_with(
        "Expected the driver to park a committed wait immediately",
      )
    }),
    it("schedule only the remaining warm interval", fn() {
      // Arrange
      let claim = TreeClaim(RunId(nil), max, 1)
      let original =
        WaitingWorker("lab", RunId(max), RunVersion(nil), claim, nil)
      let config =
        RuntimeConfig(
          ..settings("one", current_schema),
          idle: KeepWarmFor(seconds(7)),
        )
      let assert Ok(name) = named_definition(config)
      let assert Ok(runtime) = local_runtime(name)
      let current = Some(original)

      // Act
      let actual = parking(runtime, original, current, seconds(3))
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(StayWarm(seconds(4)))
      |> or_fail_with(
        "Expected the driver to schedule only the remaining warm interval",
      )
    }),
    it("park at the exact warm boundary", fn() {
      // Arrange
      let claim = TreeClaim(RunId(nil), max, 1)
      let original =
        WaitingWorker("lab", RunId(max), RunVersion(nil), claim, nil)
      let config =
        RuntimeConfig(
          ..settings("one", current_schema),
          idle: KeepWarmFor(seconds(7)),
        )
      let assert Ok(name) = named_definition(config)
      let assert Ok(runtime) = local_runtime(name)
      let current = Some(original)

      // Act
      let actual = parking(runtime, original, current, seconds(7))
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(ParkWorker(original))
      |> or_fail_with("Expected the driver to park at the exact warm boundary")
    }),
    it("park the same worker after a delayed timer", fn() {
      // Arrange
      let claim = TreeClaim(RunId(nil), max, 1)
      let original =
        WaitingWorker("lab", RunId(max), RunVersion(nil), claim, nil)
      let config =
        RuntimeConfig(
          ..settings("one", current_schema),
          idle: KeepWarmFor(seconds(7)),
        )
      let assert Ok(name) = named_definition(config)
      let assert Ok(runtime) = local_runtime(name)
      let current = Some(original)

      // Act
      let actual = parking(runtime, original, current, seconds(8))
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(ParkWorker(original))
      |> or_fail_with(
        "Expected the driver to park the same worker after a delayed timer",
      )
    }),
    it("ignore a timer for a replaced process in the same wait", fn() {
      // Arrange
      let claim = TreeClaim(RunId(nil), max, 1)
      let original =
        WaitingWorker("lab", RunId(max), RunVersion(nil), claim, nil)
      let config =
        RuntimeConfig(
          ..settings("one", current_schema),
          idle: KeepWarmFor(seconds(7)),
        )
      let assert Ok(name) = named_definition(config)
      let assert Ok(runtime) = local_runtime(name)
      let current = Some(WaitingWorker(..original, instance: max))

      // Act
      let actual = parking(runtime, original, current, seconds(8))
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(IgnoreTimer)
      |> or_fail_with(
        "Expected the driver to ignore a timer for a replaced process in the same wait",
      )
    }),
    it("ignore another organization even with matching run and lease", fn() {
      // Arrange
      let claim = TreeClaim(RunId(nil), max, 1)
      let original =
        WaitingWorker("lab", RunId(max), RunVersion(nil), claim, nil)
      let config =
        RuntimeConfig(..settings("one", current_schema), idle: ParkImmediately)
      let assert Ok(name) = named_definition(config)
      let assert Ok(runtime) = local_runtime(name)
      let current = Some(WaitingWorker(..original, organization: "other"))

      // Act
      let actual = parking(runtime, original, current, seconds(0))
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(IgnoreTimer)
      |> or_fail_with(
        "Expected the driver to ignore another organization even with matching run and lease",
      )
    }),
    it("ignore an expired timer after resume", fn() {
      // Arrange
      let claim = TreeClaim(RunId(nil), max, 1)
      let original =
        WaitingWorker("lab", RunId(max), RunVersion(nil), claim, nil)
      let config =
        RuntimeConfig(
          ..settings("one", current_schema),
          idle: KeepWarmFor(seconds(7)),
        )
      let assert Ok(name) = named_definition(config)
      let assert Ok(runtime) = local_runtime(name)
      let current = None

      // Act
      let actual = parking(runtime, original, current, seconds(8))
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(IgnoreTimer)
      |> or_fail_with(
        "Expected the driver to ignore an expired timer after resume",
      )
    }),
    it("ignore a timer for a prior wait on the same worker", fn() {
      // Arrange
      let claim = TreeClaim(RunId(nil), max, 1)
      let original =
        WaitingWorker("lab", RunId(max), RunVersion(nil), claim, nil)
      let config =
        RuntimeConfig(
          ..settings("one", current_schema),
          idle: KeepWarmFor(seconds(7)),
        )
      let assert Ok(name) = named_definition(config)
      let assert Ok(runtime) = local_runtime(name)
      let current = Some(WaitingWorker(..original, version: RunVersion(max)))

      // Act
      let actual = parking(runtime, original, current, seconds(8))
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(IgnoreTimer)
      |> or_fail_with(
        "Expected the driver to ignore a timer for a prior wait on the same worker",
      )
    }),
    it("ignore a timer after takeover by the same server", fn() {
      // Arrange
      let claim = TreeClaim(RunId(nil), max, 1)
      let original =
        WaitingWorker("lab", RunId(max), RunVersion(nil), claim, nil)
      let config =
        RuntimeConfig(
          ..settings("one", current_schema),
          idle: KeepWarmFor(seconds(7)),
        )
      let assert Ok(name) = named_definition(config)
      let assert Ok(runtime) = local_runtime(name)
      let current =
        Some(
          WaitingWorker(..original, claim: TreeClaim(..claim, generation: 2)),
        )

      // Act
      let actual = parking(runtime, original, current, seconds(8))
      let assert Ok(Nil) = stop_selected(runtime)

      // Assert
      actual
      |> should
      |> be_equal(IgnoreTimer)
      |> or_fail_with(
        "Expected the driver to ignore a timer after takeover by the same server",
      )
    }),
    it("return after the selected registry exits", fn() {
      // Arrange
      let name = named("one")
      let assert Ok(runtime) = local_runtime(name)
      let assert Ok(Nil) = stop_selected(runtime)

      // Act
      let actual = locate_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeNotFound)))
      |> or_fail_with(
        "Expected the operation to return after the selected registry exits",
      )
    }),
    it("keep a sibling running when another runtime stops", fn() {
      // Arrange
      let second = named("two")
      let assert Ok(sibling) = local_runtime(second)
      let assert Ok(first) = local_runtime(named("one"))
      let assert Ok(Nil) = stop_selected(first)

      // Act
      let actual = locate_runtime(second)

      // Assert
      actual
      |> should
      |> be_equal(Ok(sibling))
      |> or_fail_with(
        "Expected the operation to keep a sibling running when another runtime stops",
      )
    }),
    it("refuse a stale stop without terminating the replacement", fn() {
      // Arrange
      let name = named("one")
      let assert Ok(first) = local_runtime(name)
      let assert Ok(Nil) = stop_selected(first)
      let assert Ok(second) = local_runtime(name)
      let assert Error(failure) = stop_selected(first)
      let assert RuntimeStopFailed(_) = get_cause(failure).reason

      // Act
      let actual = locate_runtime(name)

      // Assert
      actual
      |> should
      |> be_equal(Ok(second))
      |> or_fail_with(
        "Expected the operation to refuse a stale stop without terminating the replacement",
      )
    }),
    it("remove the registry when a direct owner exits normally", fn() {
      // Act
      let actual = after_owner_exit()

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeNotFound)))
      |> or_fail_with(
        "Expected the operation to remove the registry when a direct owner exits normally",
      )
    }),
    it("stop the runtime on the first registry crash when selected", fn() {
      // Arrange
      let config =
        RuntimeConfig(
          ..settings("one", current_schema),
          restart: StopOnFirstRestart(3),
        )
      let assert Ok(name) = named_definition(config)
      let host = start_host(name)
      // Act
      let actual = crash_registry(host)
      stop_host(host)
      // Assert
      actual
      |> should
      |> be_equal(False)
      |> or_fail_with(
        "Expected the supervisor to stop before replacing the failed worker",
      )
    }),
    it("replace a crashed worker when a restart is permitted", fn() {
      // Arrange
      let host = start_host(named("one"))
      // Act
      let actual = crash_registry(host)
      stop_host(host)
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with(
        "Expected the same supervisor to replace its failed worker",
      )
    }),
    it("restore the same root after restarting its registry worker", fn() {
      // Arrange
      let name = named("one")
      let host = start_host(name)
      let assert Ok(first) = locate_runtime(name)

      // Act
      let actual = after_worker_restart(host, name)

      // Assert
      actual
      |> should
      |> be_equal(Ok(first))
      |> or_fail_with(
        "Expected the operation to restore the same root after restarting its registry worker",
      )
    }),
    it("recheck the installed schema for a hosted restart", fn() {
      // Act
      let actual = host_restart()

      // Assert
      actual
      |> should
      |> be_equal(#(
        "Storage schema is out of date",
        Error(problem(RuntimeNotFound)),
      ))
      |> or_fail_with(
        "Expected the operation to recheck the installed schema for a hosted restart",
      )
    }),
    it(
      "measure a provider wait at a controlled instant and remove a retired worker",
      fn() {
        // Arrange
        let runtime = live_runtime()
        let #(pid, stop) = active_worker(runtime)
        let assert Ok(Applied([row])) = inspect_workers(runtime, "lab")
        let now = advance(row.since, seconds(7))
        // Act
        let assert Ok(Applied(live)) =
          sample_workers(runtime, access("lab"), operator("lab"), now)
        let other =
          sample_workers(runtime, access("other"), operator("other"), now)
        let assert Normal = stop_worker(pid, stop)
        let retired =
          sample_workers(runtime, access("lab"), operator("lab"), now)
        let actual = #(live, other, retired)
        // Assert
        let empty = Ok(Applied(LiveMetrics(from_list([]), None, None, None)))
        actual
        |> should
        |> be_equal(#(
          LiveMetrics(
            from_list([#(create_agent_ref(nil), 1)]),
            Some(row.memory_bytes),
            Some(row.waiting_messages),
            Some(seconds(7)),
          ),
          empty,
          empty,
        ))
        |> or_fail_with(
          "Expected one scoped worker, its actual mailbox and memory, and no stale series",
        )
      },
    ),
    it("measure the same worker against the timer’s observation clock", fn() {
      // Arrange
      let runtime = live_runtime()
      let #(pid, stop) = active_worker(runtime)
      let assert Ok(Applied([row])) = inspect_workers(runtime, "lab")
      let callbacks = new_subject()
      let timer =
        MetricTimer(
          fn(sample) {
            send(callbacks, sample)
            Ok("active")
          },
          fn(_) { Ok(Nil) },
        )
      let assert Ok(source) = register_source(runtime, timer, operator("lab"))
      let tick = receive_forever(callbacks)
      // Act
      let assert Ok(Applied(first)) = tick(access("lab"), row.since)
      let assert Ok(Applied(second)) =
        tick(access("lab"), advance(row.since, seconds(9)))
      let assert Ok(Nil) = release_source(source)
      let assert Normal = stop_worker(pid, stop)
      // Assert
      #(first.longest_provider_wait, second.longest_provider_wait)
      |> should
      |> be_equal(#(Some(seconds(0)), Some(seconds(9))))
      |> or_fail_with("Each tick must use the supplied observation clock")
    }),
    it("recheck a revoked operator on the next metric tick", fn() {
      // Arrange
      let runtime = live_runtime()
      let callbacks = new_subject()
      let timer =
        MetricTimer(
          fn(sample) {
            send(callbacks, sample)
            Ok(Nil)
          },
          fn(_) { Ok(Nil) },
        )
      let assert Ok(source) = register_source(runtime, timer, operator("lab"))
      let tick = receive_forever(callbacks)
      let original = access("lab")
      let revoked = Inactive(original.transaction.actor, "lab", None, "revoked")
      let assert Ok(Applied(_)) = tick(original, system_time())
      // Act
      let actual =
        tick(LiveAccess(..original, transaction: revoked), system_time())
      let assert Ok(Nil) = release_source(source)
      // Assert
      actual
      |> should
      |> be_equal(Ok(AccessDenied("revoked")))
      |> or_fail_with("A timer must not preserve the original permission")
    }),
    it(
      "preserve a failed metric registration without releasing an absent handle",
      fn() {
        // Arrange
        let runtime = live_runtime()
        let timer = MetricTimer(fn(_) { Error(OwnershipLost) }, fn(_) { panic })
        // Act
        let assert Error(actual) =
          register_source(runtime, timer, operator("lab"))
        // Assert
        actual
        |> should
        |> be_equal(OwnershipLost)
        |> or_fail_with("The timer registration failure must survive")
      },
    ),
    it("return a shutdown failure from the original metric registration", fn() {
      // Arrange
      let runtime = live_runtime()
      let registration = new_subject()
      let timer =
        MetricTimer(fn(_) { Ok(registration) }, fn(handle) { Error(handle) })
      let assert Ok(source) = register_source(runtime, timer, operator("lab"))
      // Act
      let actual = release_source(source)
      // Assert
      actual
      |> should
      |> be_equal(Error(registration))
      |> or_fail_with(
        "Unregister must receive the handle returned by this timer",
      )
    }),
    it("combine active operations without counting the same run twice", fn() {
      // Arrange
      let runtime = live_runtime()
      let #(pid, stop) = active_worker(runtime)
      let assert Ok(Applied([first])) = inspect_workers(runtime, "lab")
      let #(second, done) = active_worker(runtime)
      let now = advance(first.since, seconds(9))
      // Act
      let assert Ok(Applied(metrics)) =
        sample_workers(runtime, access("lab"), operator("lab"), now)
      let assert Normal = stop_worker(pid, stop)
      let assert Normal = stop_worker(second, done)
      // Assert
      #(metrics.runs, metrics.longest_provider_wait)
      |> should
      |> be_equal(#(from_list([#(create_agent_ref(nil), 1)]), Some(seconds(9))))
      |> or_fail_with(
        "Expected only one live run regardless of concurrent activity",
      )
    }),
    it(
      "aggregate distinct runs under their binding without arbitrary labels",
      fn() {
        // Arrange
        let runtime = live_runtime()
        let #(pid, stop) = active_worker(runtime)
        let run = Run(..live_run("lab"), id: RunId(max))
        // Act
        let assert Ok(Ok(Applied(metrics))) =
          run_with_activity(
            run,
            runtime,
            path: "private",
            doing: RunningTool("sensitive", "input"),
            during: fn() {
              sample_workers(
                runtime,
                access("lab"),
                operator("lab"),
                system_time(),
              )
            },
          )
        let assert Normal = stop_worker(pid, stop)
        // Assert
        metrics.runs
        |> should
        |> be_equal(from_list([#(create_agent_ref(nil), 2)]))
        |> or_fail_with("Expected opaque registration labels only")
      },
    ),

    it("report a waiting worker and remove its row before it parks", fn() {
      // Arrange
      let runtime = live_runtime()
      let #(pid, stop) = active_worker(runtime)
      let assert Ok(Applied([row])) = inspect_workers(runtime, "lab")
      let assert Normal = stop_worker(pid, stop)

      // Act
      let actual = #(
        row.run_id,
        row.agent_path,
        row.doing,
        inspect_workers(runtime, "lab"),
      )

      // Assert
      actual
      |> should
      |> be_equal(#(
        RunId(nil),
        "lead/helper",
        WaitingFor(ProviderTurn),
        Ok(Applied([])),
      ))
      |> or_fail_with("Only the live worker should appear in the node snapshot")
    }),
    it(
      "withhold a worker from an authorized operator in another organization",
      fn() {
        // Arrange
        let runtime = live_runtime()
        let #(pid, stop) = active_worker(runtime)

        // Act
        let actual = inspect_workers(runtime, "other")
        let assert Normal = stop_worker(pid, stop)

        // Assert
        actual
        |> should
        |> be_equal(Ok(Applied([])))
        |> or_fail_with("Operate must stay within the operator's organization")
      },
    ),
    it("exclude activity from another runtime on the same node", fn() {
      // Arrange
      let first = live_runtime()
      let second = live_runtime()
      let #(pid, stop) = active_worker(first)

      // Act
      let actual = inspect_workers(second, "lab")
      let assert Normal = stop_worker(pid, stop)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Applied([])))
      |> or_fail_with("Each runtime has an independent local registry")
    }),
    it("remove a worker killed in the middle of a provider wait", fn() {
      // Arrange
      let runtime = live_runtime()
      let #(pid, _stop) = active_worker(runtime)
      let watcher = monitor(pid)
      kill(pid)
      let assert Killed =
        new_selector()
        |> select_specific_monitor(watcher, fn(down) { down.reason })
        |> selector_receive_forever

      // Act
      let actual = inspect_workers(runtime, "lab")

      // Assert
      actual
      |> should
      |> be_equal(Ok(Applied([])))
      |> or_fail_with(
        "A dead worker must disappear without a final status write",
      )
    }),
    it(
      "trace live model work under its parent without exporting configured secrets",
      fn() {
        // Arrange
        let runtime = live_runtime()
        let log = new_subject()
        let root = live_trace(log)
        let model = Model("sensitive-host", "v-local", ModelOptions([]))

        // Act
        let result =
          run_span(root, AgentRun("lead"), content: None, work: fn(parent) {
            use _ <- traced_activity(
              live_run("lab"),
              runtime,
              parent,
              TraceModel(model),
            )
            let assert Ok(Applied([item])) = inspect_workers(runtime, "lab")
            Ok(#(item.doing, "private reply"))
          })
        let actual = #(
          result,
          activity_events(log),
          inspect_workers(runtime, "lab"),
        )

        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(#(CallingModel("[secret]-host", "v-local"), "private reply")),
          [
            StartedSpan(None, build_span(AgentRun("lead")), None),
            StartedSpan(
              Some("invoke_agent lead"),
              build_span(
                ModelCall(Model("[secret]-host", "v-[secret]", ModelOptions([]))),
              ),
              None,
            ),
            FinishedSpan("chat v-[secret]", True),
            FinishedSpan("invoke_agent lead", True),
          ],
          Ok(Applied([])),
        ))
        |> or_fail_with(
          "Expected runtime and trace filters to protect the complete model span",
        )
      },
    ),
    it(
      "pass a live tool span to a helper and preserve the private failure",
      fn() {
        // Arrange
        let runtime = live_runtime()
        let log = new_subject()
        let failure = problem(RunFinished(Completed(TextOutput("private"))))

        // Act
        let result =
          traced_activity(
            live_run("lab"),
            runtime,
            live_trace(log),
            TraceTool("sensitive-tool", "private-call"),
            fn(parent) {
              let assert Ok(Applied([item])) = inspect_workers(runtime, "lab")
              let assert RunningTool("[secret]-tool", "private-call") =
                item.doing
              use _ <- run_span(parent, AgentRun("helper"), content: None)
              Error(failure)
            },
          )
        let actual = #(
          result,
          activity_events(log),
          inspect_workers(runtime, "lab"),
        )

        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(failure),
          [
            StartedSpan(None, build_span(ToolExecution("[secret]-tool")), None),
            StartedSpan(
              Some("execute_tool [secret]-tool"),
              build_span(AgentRun("helper")),
              None,
            ),
            FinishedSpan("invoke_agent helper", False),
            FinishedSpan("execute_tool [secret]-tool", False),
          ],
          Ok(Applied([])),
        ))
        |> or_fail_with(
          "Only the local registry should see the call ID and only the caller should see the error",
        )
      },
    ),
    it("open no span when the runtime refuses activity", fn() {
      // Arrange
      let runtime = live_runtime()
      let log = new_subject()
      let assert Ok(Nil) = stop_selected(runtime)

      // Act
      let result =
        traced_activity(
          live_run("lab"),
          runtime,
          live_trace(log),
          TraceTool("read", "call"),
          fn(_) { panic },
        )
      let actual = #(result, activity_events(log))

      // Assert
      actual
      |> should
      |> be_equal(#(Error(problem(RuntimeNotFound)), []))
      |> or_fail_with("A stopped runtime cannot start traced work")
    }),
    it("protect the path and both model labels", fn() {
      // Arrange
      let runtime = live_runtime()

      // Act
      let actual =
        read_activity(runtime, CallingModel("sensitive-host", "v-sensitive"))

      // Assert
      actual
      |> should
      |> be_equal(#(
        RunId(nil),
        "lead/[secret]",
        CallingModel("[secret]-host", "v-[secret]"),
      ))
      |> or_fail_with(
        "Provider and model labels may include registered secrets",
      )
    }),
    it(
      "protect a tool label and call reference without reading arguments",
      fn() {
        // Arrange
        let runtime = live_runtime()

        // Act
        let actual =
          read_activity(
            runtime,
            RunningTool("tool-sensitive", "sensitive-call"),
          )

        // Assert
        actual
        |> should
        |> be_equal(#(
          RunId(nil),
          "lead/[secret]",
          RunningTool("tool-[secret]", "[secret]-call"),
        ))
        |> or_fail_with(
          "Tool inputs are absent and both labels must be protected",
        )
      },
    ),
    it("protect the label of an active application function", fn() {
      // Arrange
      let runtime = live_runtime()

      // Act
      let actual = read_activity(runtime, ApplyingFunction("save-sensitive"))

      // Assert
      actual
      |> should
      |> be_equal(#(
        RunId(nil),
        "lead/[secret]",
        ApplyingFunction("save-[secret]"),
      ))
      |> or_fail_with("Application function labels need the same protection")
    }),
    it("protect the identifiers of an outstanding task", fn() {
      // Arrange
      let runtime = live_runtime()
      let waiting =
        WaitingFor(WaitingForTask("sensitive-box", "task-sensitive"))

      // Act
      let actual = read_activity(runtime, waiting)

      // Assert
      actual
      |> should
      |> be_equal(#(
        RunId(nil),
        "lead/[secret]",
        WaitingFor(WaitingForTask("[secret]-box", "task-[secret]")),
      ))
      |> or_fail_with("Task references are operational metadata")
    }),
    it("audit current operator authority before returning an idle worker", fn() {
      // Arrange
      let runtime = live_runtime()
      let events = new_subject()
      let current = authority("lab")
      let configured =
        LiveAccess(current, fn(state, _) { Ok(state) }, fn(_, record) {
          send(events, record)
          Ok(Nil)
        })
      let assert Ok(Ok(Applied([row]))) =
        run_with_activity(
          live_run("lab"),
          runtime,
          path: "lead",
          doing: Idle,
          during: fn() { observe_workers(runtime, configured, operator("lab")) },
        )
      let event = receive_forever(events)

      // Act
      let actual = #(
        row.doing,
        event.actor,
        event.action.operation,
        event.action.organization,
        event.verdict,
      )

      // Assert
      actual
      |> should
      |> be_equal(#(Idle, current.actor, Operate, "lab", Allow))
      |> or_fail_with(
        "The live view and its audit must use the current operator",
      )
    }),
    it("refuse a revoked operator before reading a stopped runtime", fn() {
      // Arrange
      let runtime = live_runtime()
      let assert Ok(Nil) = stop_selected(runtime)
      let original = access("lab")
      let revoked = Inactive(original.transaction.actor, "lab", None, "revoked")
      let configured = LiveAccess(..original, transaction: revoked)

      // Act
      let actual = observe_workers(runtime, configured, operator("lab"))

      // Assert
      actual
      |> should
      |> be_equal(Ok(AccessDenied("revoked")))
      |> or_fail_with("Revocation must prevent even probing the old runtime")
    }),
    it("refuse a mismatched authority source before any inspection", fn() {
      // Arrange
      let runtime = live_runtime()

      // Act
      let actual = observe_workers(runtime, access("other"), operator("lab"))

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(AccessDenied("The operator belongs to another organization.")),
      )
      |> or_fail_with(
        "A foreign authority cannot select a different organization",
      )
    }),
    it("fail the view if its audit cannot be recorded", fn() {
      // Arrange
      let runtime = live_runtime()
      let configured =
        LiveAccess(..access("lab"), record: fn(_, _) {
          Error(problem(OwnershipLost))
        })

      // Act
      let actual = observe_workers(runtime, configured, operator("lab"))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with("Do not expose activity before recording the decision")
    }),
    it("reject a live view after the runtime has stopped", fn() {
      // Arrange
      let runtime = live_runtime()
      let assert Ok(Nil) = stop_selected(runtime)

      // Act
      let actual = inspect_workers(runtime, "lab")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeNotFound)))
      |> or_fail_with("A missing runtime differs from a live empty registry")
    }),
    it("prevent a worker from starting through a stopped handle", fn() {
      // Arrange
      let runtime = live_runtime()
      let assert Ok(Nil) = stop_selected(runtime)

      // Act
      let actual = provider_activity(live_run("lab"), runtime, fn() { panic })

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeNotFound)))
      |> or_fail_with("No worker callback should run after shutdown")
    }),
    it("isolate an old worker handle from a replacement at the same name", fn() {
      // Arrange
      let name = named("one")
      let assert Ok(older) = local_runtime(name)
      let assert Ok(Nil) = stop_selected(older)
      let assert Ok(_newer) = local_runtime(name)

      // Act
      let actual = provider_activity(live_run("lab"), older, fn() { panic })

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeNotFound)))
      |> or_fail_with("The old handle must never register on a replacement")
    }),
    it("isolate a prior live view from a replacement at the same name", fn() {
      // Arrange
      let name = named("one")
      let assert Ok(older) = local_runtime(name)
      let assert Ok(Nil) = stop_selected(older)
      let assert Ok(_newer) = local_runtime(name)

      // Act
      let actual = inspect_workers(older, "lab")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RuntimeNotFound)))
      |> or_fail_with(
        "A prior runtime must not resolve to the replacement's activity",
      )
    }),
    it("keep a completed run out of the live worker registry", fn() {
      // Arrange
      let outcome = Completed(TextOutput("private"))
      let run = Run(..live_run("lab"), status: Finished(outcome))
      let runtime = live_runtime()

      // Act
      let actual = provider_activity(run, runtime, fn() { panic })

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunFinished(outcome))))
      |> or_fail_with("A finished run cannot register more activity")
    }),
    it(
      "read only mailbox counts and retain the activity start across samples",
      fn() {
        // Arrange
        let runtime = live_runtime()
        let assert Ok(#(before, after)) =
          provider_activity(live_run("lab"), runtime, fn() {
            let inbox = new_subject()
            let assert Ok(Applied([before])) = inspect_workers(runtime, "lab")
            send(inbox, "private message")
            let assert Ok(Applied([after])) = inspect_workers(runtime, "lab")
            let assert "private message" = receive_forever(inbox)
            #(before, after)
          })

        // Act
        let actual = #(after.waiting_messages, after.since)

        // Assert
        actual
        |> should
        |> be_equal(#(before.waiting_messages + 1, before.since))
        |> or_fail_with(
          "Reading the queue length must leave the message with its worker",
        )
      },
    ),
    it("measure work in the worker process during the current activity", fn() {
      // Arrange
      let runtime = live_runtime()
      let assert Ok(#(before, after)) =
        provider_activity(live_run("lab"), runtime, fn() {
          let assert Ok(Applied([before])) = inspect_workers(runtime, "lab")
          let assert Ok(Applied([after])) = inspect_workers(runtime, "lab")
          #(before, after)
        })

      // Act
      let actual = after.work_done

      // Assert
      actual
      |> should
      |> be_greater_than(before.work_done)
      |> or_fail_with("BEAM reductions should reflect work between samples")
    }),
    it("include measured worker memory in a local snapshot", fn() {
      // Arrange
      let runtime = live_runtime()
      let #(pid, stop) = active_worker(runtime)
      let assert Ok(Applied([row])) = inspect_workers(runtime, "lab")
      let assert Normal = stop_worker(pid, stop)

      // Act
      let actual = row.memory_bytes

      // Assert
      actual
      |> should
      |> be_greater_than(0)
      |> or_fail_with("A live worker must have memory assigned to it")
    }),
    it("preserve the approval requirement without inspecting any process", fn() {
      // Arrange
      let runtime = live_runtime()
      let assert Ok(Nil) = stop_selected(runtime)
      let required = ask(answered_by: role("ops"))
      let needs_review = permission(Operate) |> add_approval(required)
      let policy = rules() |> allow(role("on-duty"), to: needs_review)
      let original = access("lab")
      let pending = Current(original.transaction.actor, "lab", None, policy)
      let configured = LiveAccess(..original, transaction: pending)

      // Act
      let actual = observe_workers(runtime, configured, operator("lab"))

      // Assert
      actual
      |> should
      |> be_equal(Ok(ReviewRequired(required)))
      |> or_fail_with(
        "An outstanding review cannot grant access to live activity",
      )
    }),
    it("keep the registry clean after an active callback raises", fn() {
      // Arrange
      let runtime = live_runtime()
      let assert Error(_) =
        rescue(fn() {
          provider_activity(live_run("lab"), runtime, fn() {
            panic as "interrupted"
          })
        })

      // Act
      let actual = inspect_workers(runtime, "lab")

      // Assert
      actual
      |> should
      |> be_equal(Ok(Applied([])))
      |> or_fail_with(
        "An exception must unwind the activity scope even if its caller survives",
      )
    }),
    it("send a shutdown signal with no grace interval when selected", fn() {
      // Arrange
      let config =
        RuntimeConfig(
          ..settings("one", current_schema),
          registry_shutdown: NoShutdownGrace,
        )
      let assert Ok(name) = named_definition(config)
      let host = start_host(name)
      // Act
      let actual = registry_shutdown(host)
      stop_host(host)
      // Assert
      actual
      |> should
      |> be_equal(0)
      |> or_fail_with(
        "Expected an explicit zero interval in the OTP child specification",
      )
    }),
    it("pass the supplied shutdown interval to the registry worker", fn() {
      // Act
      let actual = worker_shutdown()

      // Assert
      actual
      |> should
      |> be_equal(7)
      |> or_fail_with(
        "Expected the operation to pass the supplied shutdown interval to the registry worker",
      )
    }),
  ])
}

fn load_evening(key, failure, evening, later) {
  case key {
    "digest" -> Error(failure)
    "evening" -> Ok([evening, later])
    _ -> panic
  }
}

fn load_digest(key, tick) {
  case key {
    "digest" -> Ok([tick])
    _ -> Ok([])
  }
}

fn silent_clock() {
  ScheduleClock(fn(_) { panic }, fn() { panic }, fn(_) { panic }, fn(_, _, _) {
    panic
  })
}

fn occurrence(name: String) {
  Tick(name, "lab", nil, system_time(), MessageId(max))
}

fn digest_channel() {
  create_text_topic(name: "mail", version: DefinitionVersion("one"))
}

fn clock_settings() {
  let agents =
    build_digest(
      digest_channel(),
      fn(_) { "digest" },
      fn(ids) { Ok(ids) },
      "other",
    )
  RuntimeConfig(
    agents,
    ["lab"],
    fn(_) { Ok(schema_version) },
    healthy,
    StopOnFirstRestart(3),
    NoShutdownGrace,
    ParkImmediately,
  )
}

fn clock_name() {
  let assert Ok(name) = named_definition(clock_settings())
  name
}

fn operator(organization: String) -> Principal {
  Principal("alex", organization, ["cached-role"])
}

fn live_run(organization: String) -> Run {
  let pin = Pin(create_agent_ref(nil), DefinitionVersion("one"))
  Run(
    RunId(nil),
    RunVersion(max),
    Automatic,
    SessionId(nil),
    SharedOrder,
    pin,
    organization,
    Running,
    None,
    Assessment(NotAssessed, [], []),
    [],
    RunAudience(ReaderId(organization, "alex"), []),
  )
}

fn live_runtime() -> Runtime(Nil) {
  let config = settings("one", current_schema)
  let assert Ok(name) =
    named_definition(
      RuntimeConfig(
        ..config,
        agents: add_secret_text(config.agents, "sensitive"),
      ),
    )
  let assert Ok(runtime) = local_runtime(name)
  runtime
}

fn authority(organization: String) -> ManagedAuthority {
  let person = Principal("alex", organization, ["on-duty"])
  let permissions = rules() |> allow(role("on-duty"), to: permission(Operate))
  Current(Actor(ForPerson(person), []), organization, None, permissions)
}

fn access(organization: String) -> LiveAccess(ManagedAuthority) {
  LiveAccess(authority(organization), fn(current, _) { Ok(current) }, fn(_, _) {
    Ok(Nil)
  })
}

fn inspect_workers(runtime: Runtime(Nil), organization: String) {
  observe_workers(runtime, access(organization), operator(organization))
}

fn live_trace(log: Subject(ActivityEvent)) {
  let exporter =
    Exporter(
      fn(parent, span, text) {
        send(log, StartedSpan(parent, span, text))
        span.name
      },
      fn(name, ok) { send(log, FinishedSpan(name, ok)) },
    )
  create_trace(
    exporter,
    secrets: add_text(create_secrets(), "local"),
    capture: CheckedContent,
  )
}

fn activity_events(log: Subject(ActivityEvent)) {
  send(log, EndOfSpans)
  read_spans(log)
}

fn read_spans(log: Subject(ActivityEvent)) -> List(ActivityEvent) {
  case receive_forever(log) {
    EndOfSpans -> []
    item -> [item, ..read_spans(log)]
  }
}

fn read_activity(runtime: Runtime(Nil), activity: Activity) {
  let assert Ok(row) =
    run_with_activity(
      live_run("lab"),
      runtime,
      path: "lead/sensitive",
      doing: activity,
      during: fn() {
        let assert Ok(Applied([item])) = inspect_workers(runtime, "lab")
        item
      },
    )
  #(row.run_id, row.agent_path, row.doing)
}

fn active_worker(runtime: Runtime(Nil)) {
  let ready = new_subject()
  let pid =
    spawn_unlinked(fn() {
      let stop = new_subject()
      let assert Ok(Nil) =
        provider_activity(live_run("lab"), runtime, fn() {
          send(ready, stop)
          receive_forever(stop)
        })
      Nil
    })
  let stop = receive_forever(ready)
  #(pid, stop)
}

fn stop_worker(pid: Pid, stop: Subject(Nil)) {
  let watcher = monitor(pid)
  send(stop, Nil)
  new_selector()
  |> select_specific_monitor(watcher, fn(down) { down.reason })
  |> selector_receive_forever
}

fn problem(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, reason))
}

fn invalid(
  restart: RestartPolicy,
  shutdown: RegistryShutdown,
) -> Result(Registry(Nil), Error(AgentError)) {
  runtime_preflight(
    create_config(),
    Nil,
    unexpected,
    unexpected_probe,
    restart,
    shutdown,
    ParkImmediately,
  )
}

fn healthy(_: services) -> Result(Isolation, Error(AgentError)) {
  Ok(Isolated)
}

fn exposed(_: Nil) -> Result(Isolation, Error(AgentError)) {
  Ok(Unsafe(ExposedProbe))
}

fn unexpected_probe(_: services) -> Result(Isolation, Error(AgentError)) {
  panic as "Settings, registration and schema checks must run before the isolation probe"
}

fn preflight(
  observation: Result(Isolation, Error(AgentError)),
) -> Result(Registry(Nil), Error(AgentError)) {
  runtime_preflight(
    create_config(),
    Nil,
    current_schema,
    fn(_) { observation },
    AllowRestarts(1, 3),
    ShutdownGrace(7),
    ParkImmediately,
  )
}

fn unexpected(_services: Nil) -> Result(Int, Error(AgentError)) {
  panic as "Invalid registration must fail before reading the database"
}

fn check_schema(version: Int) -> Result(Registry(Int), Error(AgentError)) {
  runtime_preflight(
    create_config(),
    version,
    Ok,
    healthy,
    StopOnFirstRestart(1),
    NoShutdownGrace,
    ParkImmediately,
  )
}

fn binding() -> AgentBinding(Nil, String, String) {
  agent(name: "single")
  |> model(Model("example", "local", ModelOptions([])))
  |> create_binding(reference: create_agent_ref(nil))
}

fn settings(
  version: String,
  reader: fn(Nil) -> Result(Int, Error(AgentError)),
) -> RuntimeConfig(Nil) {
  let agents =
    create_config()
    |> add_agent(
      binding(),
      definition: text_definition(DefinitionVersion(version)),
    )
    |> add_provider(adapter())
  RuntimeConfig(
    agents,
    Nil,
    reader,
    healthy,
    AllowRestarts(1, 3),
    ShutdownGrace(7),
    ParkImmediately,
  )
}

fn single(version: String) -> Registry(Nil) {
  let config = settings(version, current_schema)
  let assert Ok(registry) =
    runtime_preflight(
      config.agents,
      config.services,
      config.load_schema_version,
      config.run_isolation_probe,
      config.restart,
      config.registry_shutdown,
      ParkImmediately,
    )
  registry
}

fn current_schema(_services: Nil) -> Result(Int, Error(AgentError)) {
  Ok(schema_version)
}

fn stale(_services: Nil) -> Result(Int, Error(AgentError)) {
  Ok(schema_version - 1)
}

fn interrupted(_services: Nil) -> Result(Int, Error(AgentError)) {
  kill(self())
  Ok(schema_version)
}

fn private_failure(_services: Nil) -> Result(Int, Error(AgentError)) {
  Error(Failed(
    "private connection details",
    AgentError(None, None, OwnershipLost),
  ))
}

fn named(version: String) -> RuntimeName(Nil) {
  let assert Ok(name) = named_definition(settings(version, current_schema))
  name
}

fn running_pins() -> #(Selection, Selection) {
  let assert Ok(first) = local_runtime(named("one"))
  let assert Ok(second) = local_runtime(named("two"))
  let key = create_agent_ref(nil)
  #(
    find_active_pin(key, runtime_snapshot(first)),
    find_active_pin(key, runtime_snapshot(second)),
  )
}

fn pins() -> #(Selection, Selection) {
  let key = create_agent_ref(nil)
  #(find_active_pin(key, single("one")), find_active_pin(key, single("two")))
}

fn finish(
  registry: Registry(Nil),
) -> Result(Plan(StoredOutput), Error(AgentError)) {
  let input =
    serialize_input(
      "start",
      binding(),
      definition: text_definition(DefinitionVersion("one")),
    )
  let assert Ok(state) = restore_state(input, registry, reference: "turn")
  let assert Ok(NeedModel(request)) = get_plan(state)
  let answer =
    create_text_reply(
      "done",
      message_id: "example",
      usage: Usage(1, 1, 0, 0, 1, 0),
    )
  let assert Ok(done) =
    apply_reply(state, create_reply(request, result: Ok(answer)))
  get_plan(done)
}

fn after_owner_exit() -> Result(Runtime(Nil), Error(AgentError)) {
  let channel = new_subject()
  let assert Ok(name) =
    named_definition(settings("one", fn(_) { report_parent(channel) }))
  let _owner = spawn_unlinked(fn() { own_tree(name, channel) })
  let parent = receive_forever(channel)
  let owner = receive_forever(channel)
  release_owner(parent, owner)
  locate_runtime(name)
}

fn report_parent(channel: Subject(Pid)) -> Result(Int, Error(AgentError)) {
  send(channel, self())
  Ok(schema_version)
}

fn own_tree(name: RuntimeName(Nil), channel: Subject(Pid)) -> Nil {
  let assert Ok(_) = local_runtime(name)
  send(channel, self())
  await_release()
}

fn start_host(name: RuntimeName(Nil)) -> Pid {
  let assert Ok(outer) =
    new(strategy: OneForOne)
    |> restart_tolerance(intensity: 1, period: 3)
    |> add(hosted_runtime(name, Temporary))
    |> start
  outer.pid
}

fn after_worker_restart(
  host: Pid,
  name: RuntimeName(Nil),
) -> Result(Runtime(Nil), Error(AgentError)) {
  restart_registry(host)
  let restored = locate_runtime(name)
  stop_host(host)
  restored
}

fn worker_shutdown() -> Int {
  let host = start_host(named("one"))
  let milliseconds = registry_shutdown(host)
  stop_host(host)
  milliseconds
}

fn host_restart() -> #(String, Result(Runtime(Nil), Error(AgentError))) {
  let reader = schema_reader(schema_version)
  let assert Ok(name) =
    named_definition(settings("one", fn(_) { Ok(read_version(reader)) }))
  restart_host(name, reader)
}

fn restart_after_exposure() -> #(
  String,
  Result(Runtime(Nil), Error(AgentError)),
) {
  let reader = schema_reader(schema_version)
  let config =
    RuntimeConfig(..settings("one", current_schema), run_isolation_probe: fn(_) {
      observe_policy(reader)
    })
  let assert Ok(name) = named_definition(config)
  restart_host(name, reader)
}

fn observe_policy(reader: Reference) -> Result(Isolation, Error(AgentError)) {
  case read_version(reader) == schema_version {
    True -> Ok(Isolated)
    False -> Ok(Unsafe(ExposedProbe))
  }
}

fn restart_host(
  name: RuntimeName(Nil),
  reader: Reference,
) -> #(String, Result(Runtime(Nil), Error(AgentError))) {
  let assert Ok(outer) =
    new(strategy: OneForOne)
    |> restart_tolerance(intensity: 1, period: 3)
    |> add(hosted_runtime(name, Transient))
    |> start
  let failure = restart_under_stale_schema(outer.pid, reader)
  let missing = locate_runtime(name)
  stop_host(outer.pid)
  #(failure, missing)
}

@external(erlang, "dream_agent_runtime_fixture", "release_owner")
fn release_owner(parent: Pid, owner: Pid) -> Nil

@external(erlang, "dream_agent_runtime_fixture", "await_release")
fn await_release() -> Nil

@external(erlang, "dream_agent_runtime_fixture", "restart_registry")
fn restart_registry(host: Pid) -> Nil

@external(erlang, "dream_agent_runtime_fixture", "stop_host")
fn stop_host(host: Pid) -> Nil

@external(erlang, "dream_agent_runtime_fixture", "registry_shutdown")
fn registry_shutdown(host: Pid) -> Int

@external(erlang, "dream_agent_runtime_fixture", "schema_reader")
fn schema_reader(version: Int) -> Reference

@external(erlang, "dream_agent_runtime_fixture", "read_version")
fn read_version(reader: Reference) -> Int

@external(erlang, "dream_agent_runtime_fixture", "restart_under_stale_schema")
fn restart_under_stale_schema(host: Pid, reader: Reference) -> String

fn read_from_helper(_services: Nil) -> Result(Int, Error(AgentError)) {
  Ok(read_with_link(schema_version))
}

@external(erlang, "dream_agent_runtime_fixture", "read_with_link")
fn read_with_link(version: Int) -> Int

@external(erlang, "dream_agent_runtime_fixture", "rescue")
fn rescue(work: fn() -> value) -> Result(value, Dynamic)

fn unavailable_store(
  access: LiveAccess(ManagedAuthority),
) -> DrainStore(Nil, ManagedAuthority) {
  DrainStore(access, fn(_, _, _) { panic as "Unexpected intake change" })
}

fn waiting_child() -> WaitingWorker {
  WaitingWorker(
    "lab",
    RunId(max),
    RunVersion(nil),
    TreeClaim(RunId(nil), max, 1),
    nil,
  )
}

fn warm_override(agent) {
  case agent == create_agent_ref(nil) {
    True -> Some(KeepWarmFor(seconds(7)))
    False -> None
  }
}

fn warm_driver(events: Subject(WarmEvent)) -> IdleDriver(String) {
  IdleDriver(
    create_agent_ref(nil),
    fn(_) { None },
    fn() { seconds(3) },
    fn(worker, state) { Ok(StillWaiting(worker, state)) },
    fn(_, remaining) { send(events, Armed(remaining)) },
    await_release,
    fn(state) { send(events, Resumed(state)) },
    fn(worker) {
      send(events, Parked(worker))
      Ok(Nil)
    },
    fn(reason) { send(events, FailedWait(reason)) },
  )
}

@external(erlang, "dream_agent_runtime_fixture", "wake_hibernating")
fn wake_hibernating(pid: Pid) -> Bool

fn refresh_worker(worker, state) {
  case state {
    "saved" -> Ok(StillWaiting(worker, "retained"))
    "retained" -> Ok(Reactivated("refreshed"))
    _ -> Error(problem(OwnershipLost))
  }
}

fn grant_key() -> StandInKey {
  StandInKey("lab", GrantId("owner-consent"), "alex", create_agent_ref(nil))
}

fn record_consent(
  store: #(StandInChange, Result(StandInChange, Error(AgentError))),
  owner: Principal,
  change: StandInChange,
) -> Result(StandInChange, Error(AgentError)) {
  case #(owner, change) == #(operator("lab"), store.0) {
    True -> store.1
    False -> Error(problem(OwnershipLost))
  }
}

fn active_consent() -> StandIn {
  let now = system_time()
  StandIn(
    grant_key(),
    Principal("alex", "lab", ["current"]),
    now,
    advance(now, seconds(1)),
    None,
    now,
  )
}

fn read_consent(
  record: Result(Option(StandIn), Error(AgentError)),
  person: Principal,
  key: StandInKey,
) -> Result(Option(StandIn), Error(AgentError)) {
  let assert True = person == operator("lab")
  let assert True = key == grant_key()
  record
}

@external(erlang, "dream_agent_runtime_fixture", "crash_registry")
fn crash_registry(host: Pid) -> Bool

fn override_draft(name) {
  schedule(
    name: name,
    to: digest_channel(),
    message: fn(_) { panic },
    for: one_organization("unrelated"),
  )
}

fn time_writer(events) {
  let policy = rules() |> allow(role("admin"), to: permission(ChangeSchedule))
  ScheduleWriter(
    clock_name(),
    events,
    fn(_, _) { Ok(current(policy)) },
    fn(stream, change, proof) {
      send(stream, #(False, change, proof))
      Ok(Nil)
    },
    fn(stream, change, proof) {
      send(stream, #(True, change, proof))
      Ok(Nil)
    },
  )
}
