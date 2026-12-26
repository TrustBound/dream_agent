//// Exercise managed commands with an independently supplied transactional adapter.

import checked_capacity.{capacity, depth}
import dream_access.{
  type Principal, Actor, Allow, AsItself, Deny, ForPerson, Principal,
  add_approval, allow, anyone, ask, create_agent_ref, itself, permission, role,
  rules,
}
import dream_agent/access.{type Operation, CancelRun, ResumeRun, Start}
import dream_agent/action.{ActionRef, ActionRevision}
import dream_agent/agent.{
  type AgentBinding, add_subscription, add_tool, agent, create_binding, model,
}
import dream_agent/authorization.{
  type ManagedAuthority, AccessDenied as ControlDenied, Applied, Current,
  Inactive, ManagedStore, ReviewRequired,
}
import dream_agent/config.{
  type Pin, Codec, Definition, Pin, StoredInput, add_agent, add_provider,
  create_config, create_controls, set_defaults, validate_config,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{
  type Acceptance, type ActionBinding, type InputKey, type InputSource,
  type RecordedInput, type ReturnWhen, type Run, type RunAudience,
  type RunControl, type RunRequest, type RunStore, type Speaker, type Submission,
  Acceptance, ActionBinding, ActiveSession, Cancel, ControlDriver, ControlScope,
  ControlStore, ExistingSession, FinishedStep, InputKey, InputSource, NewSession,
  OnFinish, OnPauseOrFinish, PerSourceOrder, ReaderId, RecordedInput,
  RestoreAgent, Resume, Run, RunAudience, RunStore, ScheduledBy, SharedOrder,
  Speaker, SponsorChangeWriter, SponsorRecord, SponsorScope, SponsorWriter,
  StartCommand, StartScope, StartedStep, StartsEnabled, StartsSuspended,
  Submission, SubmittedBy, SuspendAgent, add_action, add_parts,
  create_continuation, create_request, create_run, run_next_step, set_budget,
  set_goal, set_input, set_limits, set_readers, set_session, set_session_order,
  set_source, start_run,
}
import dream_agent/goal.{
  Achieved, Assessment, EvidenceRef, GoalRef, NotAssessed, PartiallyAchieved,
  RequirementRef, RequirementResult, Unknown, Unmet,
}
import dream_agent/identity.{
  type RunId, type SessionId, DefinitionVersion, RunId, RunVersion, SessionId,
}
import dream_agent/limit.{
  CountUnfinished, HelperBudget, RequestCap, ResolvedControls, Shape,
  create_budget, create_limits, set_max_turns,
}
import dream_agent/message.{UserText}
import dream_agent/outcome.{
  type Driver, type Reason, type RunStatus, Automatic, BudgetNotSet, Cancelled,
  Completed, ContentRemoved, DefinitionUnavailable, Failed, Finished,
  HistoryDenied, Manual, OwnershipLost, ProviderTurn, Ready, RuleScopeMismatch,
  RunChanged, RunFinished, RunNotFound, Running, StartRefused,
  StartReviewRequired, StoredInputInvalid, TextOutput, ToolBindingMismatch,
  ToolCallStep, UnknownAgent, UserMessageStep, Waiting,
}
import dream_agent/provider.{Model, ModelOptions}
import dream_agent/recovery.{
  type ForkBody, type ForkHistory, type ForkLink, type ForkRecovery,
  type JournalStep, ForkFact, ForkHistory, ForkInput, ForkLink, ForkRecovery,
  JournalStep,
}
import dream_agent/replay.{
  type Binding, AccessDenied, AgentDefinition, Authorized, Available, Confirmed,
  Effect, MissingDefinition, PendingEffect, Removed, StageInvocation,
  WorkflowInvocation,
}
import dream_agent/schedule.{Tick}
import dream_agent/topic.{MessageId, Publication, create_text_topic}
import gleam/time/timestamp.{from_unix_seconds}
import snippets/control_worker.{control_worker}
import snippets/independent_agent.{independent_agent}
import snippets/recover_branch.{recover_branch}
import snippets/run_control.{control_snapshot}
import snippets/scheduled_start.{start_subscriber}
import snippets/session_input.{session_input}
import snippets/sponsor_change.{change_starts}

import dream_agent/tool.{get_definition, set_strict_input}
import dream_errors.{type Error}
import dream_uuid.{max, namespace_dns, namespace_oid, namespace_url, nil}
import gleam/dynamic/decode.{success}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/json.{UnexpectedEndOfInput, string}
import gleam/option.{type Option, None, Some, map}
import gleam/result.{try}
import snippets/adapter.{adapter}
import snippets/answer_in_channel.{answer_in_channel}
import snippets/automatic_run.{automatic_run}
import snippets/bound_request.{bound_request}
import snippets/calculator.{calculator}
import snippets/continued_session.{continued_session}
import snippets/echo_tool.{echo_tool}
import snippets/manual_run.{manual_run}
import snippets/observe_run.{observe_run}
import snippets/pause_run.{pause_run}
import snippets/read_assessment.{read_assessment}
import snippets/read_run.{read_run}
import snippets/ready_request.{ready_request}
import snippets/registered.{registered, text_definition}

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}

type Transcript {
  Transcript(
    history: List(#(InputSource, String, RunId)),
    receipt: Option(Acceptance),
  )
}

pub fn tests() -> TestSuite {
  describe("Managed run commands", [
    it(
      "suspend and restore through the current sponsor with a private record of each change",
      fn() {
        // Arrange
        let changes = new_subject()
        let starts = new_subject()
        let writer = change_writer(active_registry(), changes)
        let adapter = sponsored_commands(manual(), active_registry(), starts)
        let old = Principal(..sponsor(), roles: ["stale"])
        // Act
        let assert Ok(Applied(off)) =
          change_starts(pin().agent, writer, old, SuspendAgent)
        let denied =
          create_run(request(), with_gate(adapter, off), by: caller())
        let assert Ok(Applied(on)) =
          change_starts(pin().agent, writer, old, RestoreAgent)
        let allowed =
          create_run(request(), with_gate(adapter, on), by: caller())
        // Assert
        let #(agent, source, first) = receive_forever(starts)
        let #(_, _, second) = receive_forever(starts)
        #(
          off,
          denied,
          on,
          allowed,
          agent,
          source,
          first.verdict,
          second.verdict,
          receive_forever(changes),
          receive_forever(changes),
        )
        |> should
        |> be_equal(#(
          StartsSuspended,
          Error(
            problem_without_run(StartRefused(
              "Independent starts are suspended.",
            )),
          ),
          StartsEnabled,
          Ok(manual()),
          pin(),
          SubmittedBy(caller()),
          Deny("Independent starts are suspended."),
          Allow,
          SponsorRecord(pin(), sponsor(), SuspendAgent, Allow),
          SponsorRecord(pin(), sponsor(), RestoreAgent, Allow),
        ))
        |> or_fail_with(
          "Only the authorized restoration may reopen the start gate",
        )
      },
    ),
    it(
      "refuse an unrelated person with the same role for either sponsor change",
      fn() {
        // Arrange
        let events = new_subject()
        let person = Principal("lee", "studio", sponsor().roles)
        let writer =
          SponsorChangeWriter(
            ..change_writer(active_registry(), events),
            load: fn(_, _, _) { Ok(SponsorScope(person, "live")) },
            apply: fn(_, _) { panic },
          )
        // Act
        let actual = #(
          change_starts(pin().agent, writer, person, SuspendAgent),
          change_starts(pin().agent, writer, person, RestoreAgent),
        )
        // Assert
        let reason = "A current sponsor is required."
        let denied = Ok(ControlDenied(reason))
        #(actual, receive_forever(events), receive_forever(events))
        |> should
        |> be_equal(#(
          #(denied, denied),
          SponsorRecord(pin(), person, SuspendAgent, Deny(reason)),
          SponsorRecord(pin(), person, RestoreAgent, Deny(reason)),
        ))
        |> or_fail_with("An unrelated actor cannot change either state")
      },
    ),
    it(
      "recheck sponsorship before restoration and retain a rejected change",
      fn() {
        // Arrange
        let changes = new_subject()
        let people = new_subject()
        send(people, [caller(), sponsor()])
        send(people, [caller()])
        let registry =
          sponsored_registry(fn(org, services) {
            let assert #("studio", "live") = #(org, services)
            Ok(receive_forever(people))
          })
        let writer = change_writer(registry, changes)
        // Act
        let actual = #(
          change_starts(pin().agent, writer, sponsor(), SuspendAgent),
          change_starts(pin().agent, writer, sponsor(), RestoreAgent),
        )
        // Assert
        let reason = "A current sponsor is required."
        #(actual, receive_forever(changes), receive_forever(changes))
        |> should
        |> be_equal(#(
          #(Ok(Applied(StartsSuspended)), Ok(ControlDenied(reason))),
          SponsorRecord(pin(), sponsor(), SuspendAgent, Allow),
          SponsorRecord(pin(), sponsor(), RestoreAgent, Deny(reason)),
        ))
        |> or_fail_with(
          "The sponsor who disabled the agent may no longer restore it",
        )
      },
    ),
    it("block an otherwise allowed scheduled subscriber while suspended", fn() {
      // Arrange
      let events = new_subject()
      let writer =
        SponsorWriter(
          ..schedule_writer(agent_policy()),
          load: fn(_, _, source) {
            Ok(StartScope(source, "live", agent_policy(), StartsSuspended))
          },
          accept: fn(_, _, _, _, _) { panic },
        )
      // Act
      let actual =
        start_subscriber(
          due_tick(),
          due_message(),
          pin(),
          active_registry(),
          events,
          writer,
        )
      // Assert
      let #(target, source, audit) = receive_forever(events)
      let reason = "Independent starts are suspended."
      #(actual, target, source, audit.verdict)
      |> should
      |> be_equal(#(
        Ok(ControlDenied(reason)),
        pin(),
        ScheduledBy(due_tick()),
        Deny(reason),
      ))
      |> or_fail_with("A scheduled start cannot bypass a suspension")
    }),
    it("preserve existing denials after lifting a suspension", fn() {
      // Arrange
      let writer = change_writer(active_registry(), new_subject())
      let base = sponsored_commands(manual(), active_registry(), new_subject())
      let store = with_start_policy(base, rules())
      // Act
      let assert Ok(Applied(status)) =
        change_starts(pin().agent, writer, sponsor(), RestoreAgent)
      let actual =
        create_run(
          request(),
          with_gate_and_rules(store, status, rules()),
          by: caller(),
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          problem_without_run(StartRefused(
            "Add an allow rule for this authority and operation.",
          )),
        ),
      )
      |> or_fail_with("Restoration never grants the Start permission")
    }),
    it(
      "refuse a mismatched authenticated person without consulting the sponsor loader",
      fn() {
        // Arrange
        let writer =
          change_writer(sponsored_registry(fn(_, _) { panic }), new_subject())
        // Act
        let actual = change_starts(pin().agent, writer, caller(), RestoreAgent)
        // Assert
        actual
        |> should
        |> be_equal(Error(problem_without_run(RuleScopeMismatch)))
        |> or_fail_with(
          "The authenticated actor must match the submitted identity",
        )
      },
    ),
    it("reject a mixed organization result from the sponsor loader", fn() {
      // Arrange
      let registry =
        sponsored_registry(fn(_, _) {
          Ok([sponsor(), Principal(..sponsor(), organization: "other")])
        })
      let writer = change_writer(registry, new_subject())
      // Act
      let actual = change_starts(pin().agent, writer, sponsor(), SuspendAgent)
      // Assert
      actual
      |> should
      |> be_equal(Ok(ControlDenied("A current sponsor is required.")))
      |> or_fail_with("Foreign registration data must fail closed")
    }),
    it("require an independent registration for a sponsor change", fn() {
      // Arrange
      let writer = change_writer(commands(manual()).registry, new_subject())
      // Act
      let actual = change_starts(pin().agent, writer, sponsor(), SuspendAgent)
      // Assert
      actual
      |> should
      |> be_equal(Ok(ControlDenied("A current sponsor is required.")))
      |> or_fail_with("A personal registration has no sponsors")
    }),
    it(
      "keep the lookup error private while auditing a failed sponsor change",
      fn() {
        // Arrange
        let events = new_subject()
        let failure = problem_without_run(OwnershipLost)
        let writer =
          change_writer(sponsored_registry(fn(_, _) { Error(failure) }), events)
        // Act
        let actual = change_starts(pin().agent, writer, sponsor(), RestoreAgent)
        // Assert
        #(actual, receive_forever(events))
        |> should
        |> be_equal(#(
          Error(failure),
          SponsorRecord(
            pin(),
            sponsor(),
            RestoreAgent,
            Deny("Sponsor lookup failed."),
          ),
        ))
        |> or_fail_with("No protected mutation can follow a failed lookup")
      },
    ),
    it("never apply a sponsor change when audit storage failed", fn() {
      // Arrange
      let failure = problem_without_run(OwnershipLost)
      let writer =
        SponsorChangeWriter(
          ..change_writer(active_registry(), new_subject()),
          record: fn(_, _) { Error(failure) },
          apply: fn(_, _) { panic },
        )
      // Act
      let actual = change_starts(pin().agent, writer, sponsor(), SuspendAgent)
      // Assert
      actual
      |> should
      |> be_equal(Error(failure))
      |> or_fail_with("Audit must succeed before any change")
    }),
    it("roll back a sponsor writer returning a different status", fn() {
      // Arrange
      let writer =
        SponsorChangeWriter(
          ..change_writer(active_registry(), new_subject()),
          apply: fn(_, _) { Ok(StartsEnabled) },
        )
      // Act
      let actual = change_starts(pin().agent, writer, sponsor(), SuspendAgent)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RuleScopeMismatch)))
      |> or_fail_with("A mismatched receipt requires reconciliation")
    }),
    it(
      "load sponsors at each start and audit current members without borrowing the submitter's roles",
      fn() {
        // Arrange
        let events = new_subject()
        let people = new_subject()
        send(people, [sponsor()])
        send(people, [])
        let registry =
          sponsored_registry(fn(organization, services) {
            let assert #("studio", "live") = #(organization, services)
            Ok(receive_forever(people))
          })
        let adapter = sponsored_commands(manual(), registry, events)
        // Act
        let actual = #(
          create_run(request(), adapter, by: caller()),
          create_run(request(), adapter, by: caller()),
        )
        // Assert
        let assert #(first, SubmittedBy(person), audit) =
          receive_forever(events)
        let #(second, _, refusal) = receive_forever(events)
        #(
          actual,
          first,
          second,
          person,
          audit.actor,
          audit.action.operation,
          audit.verdict,
          refusal.verdict,
        )
        |> should
        |> be_equal(#(
          #(
            Ok(manual()),
            Error(problem_without_run(StartRefused("No current sponsors."))),
          ),
          pin(),
          pin(),
          caller(),
          Actor(AsItself(pin().agent, "studio", [sponsor()]), []),
          Start(pin().agent),
          Allow,
          Deny("No current sponsors."),
        ))
        |> or_fail_with("Never reuse a sponsor list after a membership change")
      },
    ),
    it("refuse independent starts without the protected adapter", fn() {
      // Arrange
      let registry = sponsored_registry(fn(_, _) { panic })
      let store =
        RunStore(..commands(manual()), registry:, accept: fn(_, _) { panic })
      // Act
      let actual = create_run(request(), store, by: caller())
      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem_without_run(StartRefused("Missing sponsor writer."))),
      )
      |> or_fail_with("The personal writer cannot start an independent agent")
    }),
    it("reject a different organization or user before querying sponsors", fn() {
      // Arrange
      let registry = sponsored_registry(fn(_, _) { panic })
      let base = sponsored_commands(automatic(), registry, new_subject())
      let wrong =
        with_start_source(base, SubmittedBy(Principal("lee", "other", [])))
      let stranger =
        with_start_source(base, SubmittedBy(Principal("other", "studio", [])))
      // Act
      let actual = #(
        start_run(request(), wrong, by: caller()),
        start_run(request(), stranger, by: caller()),
      )
      // Assert
      let expected = Error(problem_without_run(RuleScopeMismatch))
      actual
      |> should
      |> be_equal(#(expected, expected))
      |> or_fail_with(
        "Authenticate the original submitter before resolving the agent identity",
      )
    }),
    it(
      "refuse a sponsor from a different organization even with an explicit agent grant",
      fn() {
        // Arrange
        let events = new_subject()
        let registry =
          sponsored_registry(fn(_, _) {
            Ok([sponsor(), Principal("foreign", "other", [])])
          })
        let store = sponsored_commands(manual(), registry, events)
        // Act
        let actual = create_run(request(), store, by: caller())
        // Assert
        let #(_, _, record) = receive_forever(events)
        let reason = "Supply current authority for this organization."
        #(actual, record.verdict)
        |> should
        |> be_equal(#(
          Error(problem_without_run(StartRefused(reason))),
          Deny(reason),
        ))
        |> or_fail_with("All sponsors belong to the same scope")
      },
    ),
    it("retain a failed sponsor lookup and record a safe refusal", fn() {
      // Arrange
      let events = new_subject()
      let failure = problem_without_run(HistoryDenied("private lookup detail"))
      let registry = sponsored_registry(fn(_, _) { Error(failure) })
      let store = sponsored_commands(manual(), registry, events)
      // Act
      let actual = create_run(request(), store, by: caller())
      // Assert
      let #(_, _, record) = receive_forever(events)
      #(actual, record.verdict)
      |> should
      |> be_equal(#(Error(failure), Deny("Sponsor lookup failed.")))
      |> or_fail_with("Keep private causes out of the refusal")
    }),
    it("do not transfer sponsor or submitter permissions to the agent", fn() {
      // Arrange
      let events = new_subject()
      let base = sponsored_commands(automatic(), active_registry(), events)
      let policy =
        rules()
        |> allow(role("reader"), to: permission(Start(pin().agent)))
        |> allow(role("admin"), to: permission(Start(pin().agent)))
      let store = with_start_policy(base, policy)
      // Act
      let actual = start_run(request(), store, by: caller())
      // Assert
      let reason = "Add an allow rule for this authority and operation."
      actual
      |> should
      |> be_equal(Error(problem_without_run(StartRefused(reason))))
      |> or_fail_with("Require a rule matching the agent")
    }),
    it("surface required review without starting the automatic driver", fn() {
      // Arrange
      let need = ask(answered_by: role("admin"))
      let policy =
        rules()
        |> allow(
          itself(pin().agent),
          to: permission(Start(pin().agent)) |> add_approval(need),
        )
      let base =
        sponsored_commands(automatic(), active_registry(), new_subject())
      // Act
      let actual =
        start_run(request(), with_start_policy(base, policy), by: caller())
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(StartReviewRequired(need))))
      |> or_fail_with("Review is pending")
    }),
    it("stop admission on audit failure or a lost membership snapshot", fn() {
      // Arrange
      let base =
        sponsored_commands(automatic(), active_registry(), new_subject())
      let assert Some(writer) = base.sponsored
      let failure = problem_without_run(DefinitionUnavailable)
      let unavailable =
        SponsorWriter(..writer, load: fn(_, _, _) { Error(failure) })
      let unaudited =
        SponsorWriter(
          ..writer,
          record: fn(_, _, _, _) { Error(failure) },
          accept: fn(_, _, _, _, _) { panic },
        )
      // Act
      let actual = #(
        start_run(
          request(),
          RunStore(..base, sponsored: Some(unavailable)),
          by: caller(),
        ),
        start_run(
          request(),
          RunStore(..base, sponsored: Some(unaudited)),
          by: caller(),
        ),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(Error(failure), Error(failure)))
      |> or_fail_with("An error must stop the transaction")
    }),
    it(
      "reuse an authorized receipt without initiating a second sponsor check",
      fn() {
        // Arrange
        let registry = sponsored_registry(fn(_, _) { panic })
        let store = RunStore(..with_receipt(accepted()), registry:)
        // Act
        let actual = start_run(follow_up(), store, by: caller())
        // Assert
        actual
        |> should
        |> be_equal(Ok(automatic().id))
        |> or_fail_with("A redelivery is not a new start")
      },
    ),
    it(
      "start a scheduled subscriber with its own identity and no synthetic person",
      fn() {
        // Arrange
        let tick = due_tick()
        let writer = schedule_writer(agent_policy())
        let events = new_subject()
        // Act
        let actual =
          start_subscriber(
            tick,
            due_message(),
            pin(),
            active_registry(),
            events,
            writer,
          )
        // Assert
        let #(agent, source, record) = receive_forever(events)
        #(actual, agent, source, record.actor)
        |> should
        |> be_equal(#(
          Ok(Applied(StoredInput(pin(), due_message().body))),
          pin(),
          ScheduledBy(tick),
          Actor(AsItself(pin().agent, "studio", [sponsor()]), []),
        ))
        |> or_fail_with("Pin the scheduled message and authority")
      },
    ),
    it(
      "skip a disabled scheduled start without an extra refusal event per tick",
      fn() {
        // Arrange
        let writer =
          SponsorWriter(
            ..schedule_writer(rules()),
            record: fn(_, _, _, _) { panic },
            accept: fn(_, _, _, _, _) { panic },
          )
        // Act
        let actual =
          start_subscriber(
            due_tick(),
            due_message(),
            pin(),
            active_registry(),
            new_subject(),
            writer,
          )
        // Assert
        actual
        |> should
        |> be_equal(
          Ok(ControlDenied(
            "Add an allow rule for this authority and operation.",
          )),
        )
        |> or_fail_with(
          "Leave the tick skipped when the agent lacks permission",
        )
      },
    ),
    it("refuse a personal agent on an independent scheduled start", fn() {
      // Arrange
      let registry =
        subscriber_registry(
          agent(name: "worker")
          |> model(Model("example", "local", ModelOptions([]))),
        )
      let writer =
        SponsorWriter(
          ..schedule_writer(agent_policy()),
          load: fn(_, _, _) { panic },
          accept: fn(_, _, _, _, _) { panic },
        )
      let events = new_subject()
      // Act
      let actual =
        start_subscriber(
          due_tick(),
          due_message(),
          pin(),
          registry,
          events,
          writer,
        )
      // Assert
      let #(_, _, record) = receive_forever(events)
      let reason = "A schedule requires an agent acting as itself."
      #(actual, record.verdict)
      |> should
      |> be_equal(#(Ok(ControlDenied(reason)), Deny(reason)))
      |> or_fail_with("There is no authenticated person behind a tick")
    }),
    it(
      "bind the occurrence, publication and active subscriber before dispatch",
      fn() {
        // Arrange
        let registry = sponsored_registry(fn(_, _) { panic })
        let tick = due_tick()
        let swapped = Tick(..tick, organization: "other")
        let message = due_message()
        let stale = Pin(..pin(), version: DefinitionVersion("old"))
        let writer =
          SponsorWriter(..schedule_writer(agent_policy()), load: fn(_, _, _) {
            Ok(StartScope(
              ScheduledBy(swapped),
              "live",
              agent_policy(),
              StartsEnabled,
            ))
          })
        // Act
        let actual = #(
          start_subscriber(
            tick,
            Publication(..message, id: MessageId(max)),
            pin(),
            registry,
            new_subject(),
            writer,
          ),
          start_subscriber(
            tick,
            message,
            pin(),
            registry,
            new_subject(),
            writer,
          ),
          start_subscriber(
            tick,
            message,
            stale,
            registry,
            new_subject(),
            writer,
          ),
        )
        // Assert
        let mismatch = Error(problem_without_run(RuleScopeMismatch))
        actual
        |> should
        |> be_equal(#(
          mismatch,
          mismatch,
          Error(problem_without_run(DefinitionUnavailable)),
        ))
        |> or_fail_with("No mismatched input may reach sponsor lookup")
      },
    ),

    it("signal only the original run version after commit", fn() {
      // Arrange
      let run = automatic()
      let base = control_store(run, Cancel("private"), CancelRun(run.id))
      let events = new_subject()
      let driver =
        ControlDriver(
          fn(apply) {
            let result = apply(base)
            send(events, #("committed", run.id, run.version))
            result
          },
          fn(organization, id, version) {
            send(events, #(organization, id, version))
          },
        )
      // Act
      let actual =
        control_worker(run, driver, by: caller(), change: Cancel("private"))
      // Assert
      send(events, #("returned", run.id, run.version))
      let observed = #(actual, collect_signals(events))
      observed
      |> should
      |> be_equal(
        #(Ok(Applied(changed(run, Finished(Cancelled("lee", "private"))))), [
          #("committed", run.id, run.version),
          #("studio", run.id, run.version),
        ]),
      )
      |> or_fail_with(
        "Expected to signal only the original run version after commit",
      )
    }),
    it("withhold interruption when the commit acknowledgement is lost", fn() {
      // Arrange
      let run = automatic()
      let base = control_store(run, Cancel("private"), CancelRun(run.id))
      let driver =
        ControlDriver(
          fn(apply) {
            let assert Ok(Applied(_)) = apply(base)
            Error(problem(OwnershipLost))
          },
          refuse_signal,
        )
      // Act
      let actual =
        control_worker(run, driver, by: caller(), change: Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with(
        "Expected to withhold interruption when the commit acknowledgement is lost",
      )
    }),
    it("avoid signaling a resumed worker", fn() {
      // Arrange
      let run = cancelled_run()
      let base = control_store(run, Resume, ResumeRun(run.id))
      let driver = ControlDriver(fn(apply) { apply(base) }, refuse_signal)
      // Act
      let actual = control_worker(run, driver, by: caller(), change: Resume)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Applied(changed(run, Ready))))
      |> or_fail_with("Expected to avoid signaling a resumed worker")
    }),
    it("avoid signaling on stale cancellation", fn() {
      // Arrange
      let run = automatic()
      let base =
        control_store(
          changed(run, Running),
          Cancel("private"),
          CancelRun(run.id),
        )
      let driver = ControlDriver(fn(apply) { apply(base) }, refuse_signal)
      // Act
      let actual =
        control_worker(run, driver, by: caller(), change: Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with("Expected to avoid signaling on stale cancellation")
    }),
    it("avoid signaling after revoked cancellation rights", fn() {
      // Arrange
      let run = automatic()
      let store =
        protected_control(
          run,
          CancelRun(run.id),
          Inactive(Actor(ForPerson(caller()), []), "studio", None, "revoked"),
        )
      let driver = ControlDriver(fn(apply) { apply(store) }, refuse_signal)
      // Act
      let actual =
        control_worker(run, driver, by: caller(), change: Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(Ok(ControlDenied("revoked")))
      |> or_fail_with(
        "Expected to avoid signaling after revoked cancellation rights",
      )
    }),
    it("avoid signaling while cancellation awaits review", fn() {
      // Arrange
      let run = automatic()
      let review = ask(answered_by: role("reviewer"))
      let entry = permission(CancelRun(run.id)) |> add_approval(review)
      let policy = rules() |> allow(anyone(), to: entry)
      let store =
        protected_control(
          run,
          CancelRun(run.id),
          Current(Actor(ForPerson(caller()), []), "studio", None, policy),
        )
      let driver = ControlDriver(fn(apply) { apply(store) }, refuse_signal)
      // Act
      let actual =
        control_worker(run, driver, by: caller(), change: Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(Ok(ReviewRequired(review)))
      |> or_fail_with(
        "Expected to avoid signaling while cancellation awaits review",
      )
    }),

    it("cancel a running automatic worker under the exact cancel rule", fn() {
      // Arrange
      let run = automatic()
      let base = control_store(run, Cancel("private"), CancelRun(run.id))
      let store = base
      // Act
      let actual = apply_control_for(run, store, Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Applied(changed(run, Finished(Cancelled("lee", "private"))))),
      )
      |> or_fail_with(
        "Expected to cancel a running automatic worker under the exact cancel rule",
      )
    }),
    it("cancel a waiting run while preserving its manual driver", fn() {
      // Arrange
      let run = initial(Manual, Waiting([ProviderTurn]))
      let base = control_store(run, Cancel("private"), CancelRun(run.id))
      let store = base
      // Act
      let actual = apply_control_for(run, store, Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Applied(changed(run, Finished(Cancelled("lee", "private"))))),
      )
      |> or_fail_with(
        "Expected to cancel a waiting run while preserving its manual driver",
      )
    }),
    it("cancel before the first manual advance", fn() {
      // Arrange
      let run = manual()
      let base = control_store(run, Cancel("private"), CancelRun(run.id))
      let store = base
      // Act
      let actual = apply_control_for(run, store, Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Applied(changed(run, Finished(Cancelled("lee", "private"))))),
      )
      |> or_fail_with("Expected to cancel before the first manual advance")
    }),
    it(
      "resume to ready without changing the achieved goal or dispatching",
      fn() {
        // Arrange
        let run =
          Run(
            ..cancelled_run(),
            goal: Some(GoalRef(nil)),
            assessment: Assessment(Achieved, [], []),
          )
        let base = control_store(run, Resume, ResumeRun(run.id))
        let store = base
        // Act
        let actual = apply_control_for(run, store, Resume)
        // Assert
        actual
        |> should
        |> be_equal(Ok(Applied(changed(run, Ready))))
        |> or_fail_with(
          "Expected to resume to ready without changing the achieved goal or dispatching",
        )
      },
    ),
    it("reject cancellation of a completed run", fn() {
      // Arrange
      let run = initial(Automatic, finished())
      let base = control_store(run, Cancel("private"), CancelRun(run.id))
      let store = ControlStore(base.authority, refuse_write)
      // Act
      let actual = apply_control_for(run, store, Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with("Expected to reject cancellation of a completed run")
    }),
    it("reject a second cancellation without rewriting its reason", fn() {
      // Arrange
      let run = cancelled_run()
      let base = control_store(run, Cancel("private"), CancelRun(run.id))
      let store = ControlStore(base.authority, refuse_write)
      // Act
      let actual = apply_control_for(run, store, Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected to reject a second cancellation without rewriting its reason",
      )
    }),
    it("reject explicit resume of a waiting run", fn() {
      // Arrange
      let run = initial(Automatic, Waiting([ProviderTurn]))
      let base = control_store(run, Resume, ResumeRun(run.id))
      let store = ControlStore(base.authority, refuse_write)
      // Act
      let actual = apply_control_for(run, store, Resume)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with("Expected to reject explicit resume of a waiting run")
    }),
    it("reject explicit resume of an active run", fn() {
      // Arrange
      let run = automatic()
      let base = control_store(run, Resume, ResumeRun(run.id))
      let store = ControlStore(base.authority, refuse_write)
      // Act
      let actual = apply_control_for(run, store, Resume)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with("Expected to reject explicit resume of an active run")
    }),
    it("reject explicit resume of a completed run", fn() {
      // Arrange
      let run = initial(Automatic, finished())
      let base = control_store(run, Resume, ResumeRun(run.id))
      let store = ControlStore(base.authority, refuse_write)
      // Act
      let actual = apply_control_for(run, store, Resume)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with("Expected to reject explicit resume of a completed run")
    }),
    it("refuse a write against a stale snapshot", fn() {
      // Arrange
      let run = automatic()
      let base =
        control_store(
          changed(run, Running),
          Cancel("private"),
          CancelRun(run.id),
        )
      let store = ControlStore(base.authority, refuse_write)
      // Act
      let actual = apply_control_for(run, store, Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with("Expected to refuse a write against a stale snapshot")
    }),
    it("refuse a write against a substituted session", fn() {
      // Arrange
      let run = automatic()
      let base =
        control_store(
          Run(..run, session_id: SessionId(namespace_oid)),
          Cancel("private"),
          CancelRun(run.id),
        )
      let store = ControlStore(base.authority, refuse_write)
      // Act
      let actual = apply_control_for(run, store, Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected to refuse a write against a substituted session",
      )
    }),
    it("refuse a write against a foreign tenant", fn() {
      // Arrange
      let run = automatic()
      let base =
        control_store(
          Run(..run, organization: "other"),
          Cancel("private"),
          CancelRun(run.id),
        )
      let store = ControlStore(base.authority, refuse_write)
      // Act
      let actual = apply_control_for(run, store, Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with("Expected to refuse a write against a foreign tenant")
    }),
    it("refuse a write against a changed audience", fn() {
      // Arrange
      let run = automatic()
      let base =
        control_store(
          Run(..run, audience: shared()),
          Cancel("private"),
          CancelRun(run.id),
        )
      let store = ControlStore(base.authority, refuse_write)
      // Act
      let actual = apply_control_for(run, store, Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with("Expected to refuse a write against a changed audience")
    }),
    it("reject a control receipt that reused the old version", fn() {
      // Arrange
      let run = automatic()
      let base = control_store(run, Cancel("private"), CancelRun(run.id))
      let store = ControlStore(base.authority, fn(_, _, _) { Ok(run.version) })
      // Act
      let actual = apply_control_for(run, store, Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected to reject a control receipt that reused the old version",
      )
    }),
    it("preserve a lease failure from the locked writer", fn() {
      // Arrange
      let run = automatic()
      let base = control_store(run, Cancel("private"), CancelRun(run.id))
      let store =
        ControlStore(base.authority, fn(_, _, _) {
          Error(problem(OwnershipLost))
        })
      // Act
      let actual = apply_control_for(run, store, Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with(
        "Expected to preserve a lease failure from the locked writer",
      )
    }),
    it("withhold resume when the transcript cannot be reconstructed", fn() {
      // Arrange
      let run =
        Run(
          ..cancelled_run(),
          goal: Some(GoalRef(nil)),
          assessment: Assessment(Achieved, [], []),
        )
      let base = control_store(run, Resume, ResumeRun(run.id))
      let store =
        ControlStore(base.authority, fn(_, _, _) {
          Error(problem(ContentRemoved))
        })
      // Act
      let actual = apply_control_for(run, store, Resume)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ContentRemoved)))
      |> or_fail_with(
        "Expected to withhold resume when the transcript cannot be reconstructed",
      )
    }),
    it("stop before a protected read on audit failure", fn() {
      // Arrange
      let run = automatic()
      let base = control_store(run, Cancel("private"), CancelRun(run.id))
      let authority =
        ManagedStore(
          ..base.authority,
          record: fn(_, _) { Error(problem(OwnershipLost)) },
          apply: fn(_, _) { panic as "Failed audit reached read" },
        )
      let store = ControlStore(authority, refuse_write)
      // Act
      let actual = apply_control_for(run, store, Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with(
        "Expected to stop before a protected read on audit failure",
      )
    }),
    it("propagate absence from an authorized read", fn() {
      // Arrange
      let run = automatic()
      let base = control_store(run, Cancel("private"), CancelRun(run.id))
      let authority =
        ManagedStore(..base.authority, apply: fn(_, _) {
          Error(problem(RunNotFound))
        })
      let store = ControlStore(authority, refuse_write)
      // Act
      let actual = apply_control_for(run, store, Cancel("private"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunNotFound)))
      |> or_fail_with("Expected to propagate absence from an authorized read")
    }),
    it(
      "reject authority resolved for another organization before the read",
      fn() {
        // Arrange
        let run = automatic()
        let other = Principal("lee", "other", [])
        let policy =
          rules() |> allow(anyone(), to: permission(CancelRun(run.id)))
        let store =
          protected_control(
            run,
            CancelRun(run.id),
            Current(Actor(ForPerson(other), []), "other", None, policy),
          )
        // Act
        let actual = apply_control_for(run, store, Cancel("private"))
        // Assert
        actual
        |> should
        |> be_equal(Error(problem(RunChanged)))
        |> or_fail_with(
          "Expected to reject authority resolved for another organization before the read",
        )
      },
    ),
    it(
      "preserve an outstanding review without reading or writing the run",
      fn() {
        // Arrange
        let run = automatic()
        let review = ask(answered_by: role("reviewer"))
        let entry = permission(CancelRun(run.id)) |> add_approval(review)
        let policy = rules() |> allow(anyone(), to: entry)
        let store =
          protected_control(
            run,
            CancelRun(run.id),
            Current(Actor(ForPerson(caller()), []), "studio", None, policy),
          )
        // Act
        let actual = apply_control_for(run, store, Cancel("private"))
        // Assert
        actual
        |> should
        |> be_equal(Ok(ReviewRequired(review)))
        |> or_fail_with(
          "Expected to preserve an outstanding review without reading or writing the run",
        )
      },
    ),
    it("honor revoked resume authority before reading the transcript", fn() {
      // Arrange
      let run = cancelled_run()
      let store =
        protected_control(
          run,
          ResumeRun(run.id),
          Inactive(Actor(ForPerson(caller()), []), "studio", None, "revoked"),
        )
      // Act
      let actual = apply_control_for(run, store, Resume)
      // Assert
      actual
      |> should
      |> be_equal(Ok(ControlDenied("revoked")))
      |> or_fail_with(
        "Expected to honor revoked resume authority before reading the transcript",
      )
    }),

    it(
      "resolve a text input at submission under the persisted session order",
      fn() {
        // Arrange
        let request = active_request() |> set_session(SessionId(max))
        let store =
          speaker_store(Speaker(
            caller(),
            SessionId(max),
            PerSourceOrder,
            binding(),
            text_definition(pin().version),
          ))

        // Act
        let actual = create_run(request, store, by: caller())

        // Assert
        actual
        |> should
        |> be_equal(Ok(Run(..manual(), order: PerSourceOrder)))
        |> or_fail_with("Expected the current speaker and original input order")
      },
    ),
    it(
      "return the first acceptance without consulting a replacement speaker",
      fn() {
        // Arrange
        let request = active_request() |> set_source(key().source)
        let store = with_receipt(accepted())

        // Act
        let actual = start_run(request, store, by: caller())

        // Assert
        actual
        |> should
        |> be_equal(Ok(automatic().id))
        |> or_fail_with(
          "Expected the original acceptance before speaker lookup",
        )
      },
    ),
    it("require a session adapter before resolving a fresh speaker", fn() {
      // Arrange
      let request = active_request()

      // Act
      let actual = create_run(request, commands(manual()), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem_without_run(HistoryDenied("Session lookup unavailable"))),
      )
      |> or_fail_with("Expected a missing session lookup to fail closed")
    }),
    it("reject a speaker lookup supplied for a different caller", fn() {
      // Arrange
      let store =
        speaker_store(Speaker(
          recipient(),
          SessionId(max),
          PerSourceOrder,
          binding(),
          text_definition(pin().version),
        ))

      // Act
      let actual = create_run(active_request(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with("Expected an exact caller match")
    }),
    it("reject changing the order of an existing active session", fn() {
      // Arrange
      let request = active_request() |> set_session_order(SharedOrder)
      let store =
        speaker_store(Speaker(
          caller(),
          SessionId(max),
          PerSourceOrder,
          binding(),
          text_definition(pin().version),
        ))

      // Act
      let actual = create_run(request, store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with("Expected the stored session order")
    }),
    it("surface revocation before speaker selection", fn() {
      // Arrange
      let refusal = problem_without_run(HistoryDenied("revoked"))
      let store =
        RunStore(
          ..commands(manual()),
          speaker: Some(fn(_, _, _) { Error(refusal) }),
        )

      // Act
      let actual = create_run(active_request(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(refusal))
      |> or_fail_with("Expected the original access failure")
    }),
    it("reject a stale speaker definition before submitting the input", fn() {
      // Arrange
      let store =
        speaker_store(Speaker(
          caller(),
          SessionId(max),
          PerSourceOrder,
          binding(),
          text_definition(DefinitionVersion("old")),
        ))

      // Act
      let actual = create_run(active_request(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(DefinitionUnavailable)))
      |> or_fail_with("Expected a stale codec or version to prevent acceptance")
    }),
    it("refuse a changed session after the active lookup", fn() {
      // Arrange
      let store =
        speaker_store(Speaker(
          caller(),
          SessionId(max),
          PerSourceOrder,
          binding(),
          text_definition(pin().version),
        ))
      let changed =
        RunStore(..store, accept: fn(_, _) { Error(problem(RunChanged)) })

      // Act
      let actual = create_run(active_request(), changed, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected a handoff at acceptance to invalidate the selection",
      )
    }),

    it(
      "retain the original tool receipt and nested source positions across gaps",
      fn() {
        // Arrange
        let branch = history()
        let input = ForkInput(original().key.source, original().value)
        let completed = ForkFact(ToolCallStep, "refund-receipt")
        // Act
        let actual = restore(branch)
        // Assert
        actual
        |> should
        |> be_equal(
          Ok(
            ForkRecovery(original(), "hello", [
              #(initial_link(), input),
              #(write_link(), completed),
            ]),
          ),
        )
        |> or_fail_with(
          "Expected fork recovery to retain the original tool receipt and nested source positions across gaps",
        )
      },
    ),
    it(
      "admit a checked fork through its historical version after an active upgrade",
      fn() {
        // Arrange
        let store = fork_store(history())
        // Act
        let actual = automatic_run(continuation(), store, by: caller())
        // Assert
        actual
        |> should
        |> be_equal(Ok(RunId(nil)))
        |> or_fail_with(
          "Expected fork recovery to admit a checked fork through its historical version after an active upgrade",
        )
      },
    ),
    it(
      "preserve the pause before admission when a required source is revoked",
      fn() {
        // Arrange
        let step = JournalStep(..receipt(), access: AccessDenied)
        let commands = fork_store(with_receipt_step(step))
        let store =
          RunStore(..commands, accept: fn(_, _) {
            panic as "Changed an unverified fork"
          })
        // Act
        let actual = automatic_run(continuation(), store, by: caller())
        // Assert
        actual
        |> should
        |> be_equal(
          Error(problem_without_run(HistoryDenied("Fork unavailable"))),
        )
        |> or_fail_with(
          "Expected fork recovery to preserve the pause before admission when a required source is revoked",
        )
      },
    ),
    it("withhold a removed receipt before continuing", fn() {
      // Arrange
      let branch =
        with_receipt_step(
          JournalStep(..receipt(), entry: replay.Finished(Removed)),
        )
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(ContentRemoved)))
      |> or_fail_with(
        "Expected fork recovery to withhold a removed receipt before continuing",
      )
    }),
    it("refuse an unavailable recorded definition", fn() {
      // Arrange
      let branch =
        with_receipt_step(JournalStep(..receipt(), access: MissingDefinition))
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(DefinitionUnavailable)))
      |> or_fail_with(
        "Expected fork recovery to refuse an unavailable recorded definition",
      )
    }),
    it("refuse a current authorization for a different version", fn() {
      // Arrange
      let branch =
        with_receipt_step(
          JournalStep(
            ..receipt(),
            access: Authorized(AgentDefinition(
              pin().agent,
              DefinitionVersion("new"),
            )),
          ),
        )
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(DefinitionUnavailable)))
      |> or_fail_with(
        "Expected fork recovery to refuse a current authorization for a different version",
      )
    }),
    it("reject a different binding under an unchanged pin", fn() {
      // Arrange
      let branch = history()
      let registry = commands(automatic()).registry
      let replacement =
        agent(name: "other")
        |> model(Model("example", "local", ModelOptions([])))
        |> create_binding(reference: pin().agent)
      // Act
      let actual =
        recover_branch(
          branch,
          registry,
          replacement,
          original().definition,
          caller(),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(DefinitionUnavailable)))
      |> or_fail_with(
        "Expected fork recovery to reject a different binding under an unchanged pin",
      )
    }),
    it("refuse an incompatible recorded input before admission", fn() {
      // Arrange
      let stored = StoredInput(pin(), "")
      let branch =
        with_input_step(fact(
          initial_link(),
          ForkInput(original().key.source, stored),
        ))
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem_without_run(StoredInputInvalid(UnexpectedEndOfInput))),
      )
      |> or_fail_with(
        "Expected fork recovery to refuse an incompatible recorded input before admission",
      )
    }),
    it(
      "recover a replacement user input with the original version and receipt",
      fn() {
        // Arrange
        let changed = StoredInput(pin(), "\"corrected\"")
        let input = ForkInput(original().key.source, changed)
        let branch = with_input_step(fact(initial_link(), input))
        let completed = ForkFact(ToolCallStep, "refund-receipt")
        // Act
        let actual = restore(branch)
        // Assert
        actual
        |> should
        |> be_equal(
          Ok(
            ForkRecovery(
              RecordedInput(..original(), value: changed),
              "corrected",
              [#(initial_link(), input), #(write_link(), completed)],
            ),
          ),
        )
        |> or_fail_with(
          "Expected fork recovery to recover a replacement user input with the original version and receipt",
        )
      },
    ),
    it("reject a named step substituted for the same positional stage", fn() {
      // Arrange
      let stage = StageInvocation(pin().agent, pin().version, "1")
      let named = WorkflowInvocation(pin().agent, pin().version, "1")
      let link = ForkLink(..write_link(), binding: stage)
      let replacement =
        JournalStep(..receipt(), binding: named, access: Authorized(named))
      let branch =
        ForkHistory(..history(), links: [initial_link(), link], steps: [
          saved_input(),
          replacement,
        ])
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to reject a named step substituted for the same positional stage",
      )
    }),
    it("deny a fork from another organization", fn() {
      // Arrange
      let branch =
        ForkHistory(
          ..history(),
          key: InputKey(..original().key, organization: "other"),
        )
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(HistoryDenied("Fork unavailable"))))
      |> or_fail_with(
        "Expected fork recovery to deny a fork from another organization",
      )
    }),
    it("withhold a missing original source", fn() {
      // Arrange
      let branch = ForkHistory(..history(), steps: [saved_input()])
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to withhold a missing original source",
      )
    }),
    it("reject an additional unlinked receipt", fn() {
      // Arrange
      let branch =
        ForkHistory(..history(), steps: [saved_input(), receipt(), receipt()])
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to reject an additional unlinked receipt",
      )
    }),
    it("reject a changed original sequence", fn() {
      // Arrange
      let branch = with_receipt_step(JournalStep(..receipt(), sequence: 2))
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to reject a changed original sequence",
      )
    }),
    it("reject a substituted source session", fn() {
      // Arrange
      let branch =
        with_receipt_step(JournalStep(..receipt(), session: SessionId(nil)))
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to reject a substituted source session",
      )
    }),
    it("reject a different source run", fn() {
      // Arrange
      let branch = with_receipt_step(JournalStep(..receipt(), run: RunId(nil)))
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with("Expected fork recovery to reject a different source run")
    }),
    it("reject a foreign source organization", fn() {
      // Arrange
      let branch =
        with_receipt_step(JournalStep(..receipt(), organization: "other"))
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to reject a foreign source organization",
      )
    }),
    it("reject a changed original workflow key", fn() {
      // Arrange
      let branch =
        with_receipt_step(
          JournalStep(
            ..receipt(),
            binding: WorkflowInvocation(pin().agent, pin().version, "other"),
          ),
        )
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to reject a changed original workflow key",
      )
    }),
    it("reject a link that identifies the fork itself as its origin", fn() {
      // Arrange
      let branch =
        ForkHistory(
          ..history(),
          key: InputKey(..original().key, session: write_link().session),
        )
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to reject a link that identifies the fork itself as its origin",
      )
    }),
    it("reject a repeated original step at a second history position", fn() {
      // Arrange
      let branch =
        ForkHistory(
          ..history(),
          links: [
            initial_link(),
            ForkLink(..initial_link(), position: 6),
            write_link(),
          ],
          steps: [saved_input(), saved_input(), receipt()],
        )
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to reject a repeated original step at a second history position",
      )
    }),
    it("reject two links at the same history position", fn() {
      // Arrange
      let branch =
        ForkHistory(..history(), links: [
          initial_link(),
          ForkLink(..write_link(), position: 4),
        ])
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to reject two links at the same history position",
      )
    }),
    it("reject a result completed after the cut", fn() {
      // Arrange
      let branch =
        ForkHistory(..history(), links: [
          initial_link(),
          ForkLink(..write_link(), point: StartedStep(ToolCallStep)),
        ])
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to reject a result completed after the cut",
      )
    }),
    it("reject a changed recorded step kind", fn() {
      // Arrange
      let branch =
        with_receipt_step(fact(
          write_link(),
          ForkFact(UserMessageStep, "changed"),
        ))
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to reject a changed recorded step kind",
      )
    }),
    it("reject a tool result used as the input", fn() {
      // Arrange
      let branch = ForkHistory(..history(), input_position: 9)
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to reject a tool result used as the input",
      )
    }),
    it("refuse a different original delivery", fn() {
      // Arrange
      let branch =
        with_input_step(fact(
          initial_link(),
          ForkInput(key().source, original().value),
        ))
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to refuse a different original delivery",
      )
    }),
    it("reject a new version attached to old input bytes", fn() {
      // Arrange
      let branch =
        with_input_step(fact(
          initial_link(),
          ForkInput(
            original().key.source,
            StoredInput(
              Pin(pin().agent, DefinitionVersion("new")),
              original().value.body,
            ),
          ),
        ))
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to reject a new version attached to old input bytes",
      )
    }),
    it("withhold an omitted input position", fn() {
      // Arrange
      let branch = ForkHistory(..history(), input_position: 5)
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to withhold an omitted input position",
      )
    }),
    it("reject an incomplete history cut", fn() {
      // Arrange
      let branch = ForkHistory(..history(), cut: 10)
      // Act
      let actual = restore(branch)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected fork recovery to reject an incomplete history cut",
      )
    }),
    it(
      "keep later evidence for a pending action outside the recorded completion set",
      fn() {
        // Arrange
        let effect = Effect(ActionRef(nil), ActionRevision(max))
        let evidence =
          Confirmed(
            effect,
            EvidenceRef(namespace_dns),
            Available(ForkFact(ToolCallStep, "late")),
          )
        let branch =
          with_receipt_step(
            JournalStep(..receipt(), entry: PendingEffect(effect, evidence)),
          )
        // Act
        let actual = restore(branch)
        // Assert
        actual
        |> should
        |> be_equal(Error(problem_without_run(RunChanged)))
        |> or_fail_with(
          "Expected fork recovery to keep later evidence for a pending action outside the recorded completion set",
        )
      },
    ),

    it(
      "keep the starter separate from named recipients and discard stale role snapshots",
      fn() {
        // Arrange
        let original = Run(..automatic(), audience: shared())
        let store = channel_store(original)

        // Act
        let actual =
          answer_in_channel(
            binding(),
            "hello",
            [recipient()],
            store,
            by: caller(),
          )

        // Assert
        actual
        |> should
        |> be_equal(Ok(changed(original, Waiting([ProviderTurn]))))
        |> or_fail_with(
          "Expected the operation to keep the starter separate from named recipients and discard stale role snapshots",
        )
      },
    ),
    it("reject a foreign reader before any delivery lookup", fn() {
      // Arrange
      let member = Principal("sam", "elsewhere", ["reader"])
      let store =
        RunStore(..commands(automatic()), receipt: fn(_, _, _) {
          panic as "foreign receipt"
        })

      // Act
      let actual =
        automatic_run(set_readers(follow_up(), [member]), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          problem_without_run(HistoryDenied(
            "Readers belong to different organizations",
          )),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject a foreign reader before any delivery lookup",
      )
    }),
    it("reject an omitted reader in an acceptance", fn() {
      // Arrange
      let proposed = set_readers(request(), [recipient()])

      // Act
      let actual = create_run(proposed, preset(manual()), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject an omitted reader in an acceptance",
      )
    }),
    it("reject an old receipt for a different audience", fn() {
      // Arrange
      let proposed = set_readers(follow_up(), [recipient()])

      // Act
      let actual =
        automatic_run(proposed, with_receipt(accepted()), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject an old receipt for a different audience",
      )
    }),
    it("preserve the audience through a manual transition", fn() {
      // Arrange
      let before = Run(..manual(), audience: shared())
      let store =
        RunStore(..commands(before), advance: fn(_, _, _) {
          Ok(changed(manual(), Running))
        })

      // Act
      let actual = run_next_step(before, store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected the operation to preserve the audience through a manual transition",
      )
    }),
    it("continue the authorized input without replacing its source", fn() {
      // Arrange
      let stored = Run(..manual(), order: PerSourceOrder)
      let store = RunStore(..commands(stored), accept: accept_continuation)

      // Act
      let actual = create_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(stored))
      |> or_fail_with(
        "Expected the operation to continue the authorized input without replacing its source",
      )
    }),
    it("select the final target before looking up a stored input", fn() {
      // Arrange
      let stored = Run(..manual(), order: PerSourceOrder)
      let store = RunStore(..commands(stored), accept: accept_continuation)
      let selected =
        create_continuation(SessionId(nil), agent: binding())
        |> set_session(SessionId(max))
        |> set_source(key().source)
        |> set_limits(create_limits() |> set_max_turns(10))
        |> set_budget(create_budget(RequestCap(4)))

      // Act
      let actual = create_run(selected, store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(stored))
      |> or_fail_with(
        "Expected the operation to select the final target before looking up a stored input",
      )
    }),
    it(
      "use a registered historical version on a fork after a new version becomes active",
      fn() {
        // Arrange
        let assert Ok(registry) =
          registered(
            binding(),
            binding(),
            adapter(),
            current: DefinitionVersion("two"),
            prior: pin().version,
          )
        let snapshot = Run(..automatic(), order: PerSourceOrder)
        let store =
          RunStore(..commands(snapshot), registry:, accept: accept_continuation)

        // Act
        let actual = automatic_run(continuation(), store, by: caller())

        // Assert
        actual
        |> should
        |> be_equal(Ok(RunId(nil)))
        |> or_fail_with(
          "Expected the operation to use a registered historical version on a fork after a new version becomes active",
        )
      },
    ),
    it("decode a numeric continuation without a text placeholder", fn() {
      // Arrange
      let codec = Codec(json.int, decode.int)
      let saved =
        RecordedInput(
          key(),
          SharedOrder,
          StoredInput(pin(), "42"),
          Definition(pin().version, codec, codec),
        )
      let store =
        RunStore(..number_commands(), recording: fn(_, _, _) { Ok(saved) })
      let selected =
        create_continuation(SessionId(max), agent: numeric())
        |> set_limits(create_limits() |> set_max_turns(10))
        |> set_budget(create_budget(RequestCap(4)))

      // Act
      let actual = create_run(selected, store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(manual()))
      |> or_fail_with(
        "Expected the operation to decode a numeric continuation without a text placeholder",
      )
    }),
    it("check permission again before rereading an earlier input", fn() {
      // Arrange
      let store = commands(manual())

      // Act
      let actual =
        create_run(continuation(), store, by: Principal("pat", "studio", []))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(HistoryDenied("private"))))
      |> or_fail_with(
        "Expected the operation to check permission again before rereading an earlier input",
      )
    }),
    it("preserve a refusal when the recorded body is no longer available", fn() {
      // Arrange
      let store =
        RunStore(..commands(manual()), recording: fn(_, _, _) {
          Error(problem_without_run(HistoryDenied("removed")))
        })

      // Act
      let actual = create_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(HistoryDenied("removed"))))
      |> or_fail_with(
        "Expected the operation to preserve a refusal when the recorded body is no longer available",
      )
    }),
    it("reject a recorded input from another organization", fn() {
      // Arrange
      let saved =
        RecordedInput(
          ..original(),
          key: InputKey(..original().key, organization: "elsewhere"),
        )
      let store = continue_store(manual(), saved)

      // Act
      let actual = create_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a recorded input from another organization",
      )
    }),
    it("reject a recorded input from another session", fn() {
      // Arrange
      let saved =
        RecordedInput(
          ..original(),
          key: InputKey(..original().key, session: SessionId(nil)),
        )
      let store = continue_store(manual(), saved)

      // Act
      let actual = create_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a recorded input from another session",
      )
    }),
    it("refuse the wrong stored agent before interpreting its input", fn() {
      // Arrange
      let saved =
        RecordedInput(
          ..original(),
          value: StoredInput(Pin(create_agent_ref(max), pin().version), ""),
        )
      let store = continue_store(manual(), saved)

      // Act
      let actual = create_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(DefinitionUnavailable)))
      |> or_fail_with(
        "Expected the operation to refuse the wrong stored agent before interpreting its input",
      )
    }),
    it("refuse the wrong decoder even at a registered version", fn() {
      // Arrange
      let saved =
        RecordedInput(
          ..original(),
          definition: Definition(
            ..original().definition,
            input: Codec(json.string, success("false")),
          ),
        )
      let store = continue_store(manual(), saved)

      // Act
      let actual = create_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(DefinitionUnavailable)))
      |> or_fail_with(
        "Expected the operation to refuse the wrong decoder even at a registered version",
      )
    }),
    it("return the stored decoding error before admission", fn() {
      // Arrange
      let saved = RecordedInput(..original(), value: StoredInput(pin(), ""))
      let store = continue_store(manual(), saved)

      // Act
      let actual = create_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem_without_run(StoredInputInvalid(UnexpectedEndOfInput))),
      )
      |> or_fail_with(
        "Expected the operation to return the stored decoding error before admission",
      )
    }),
    it("refuse to continue an unavailable version", fn() {
      // Arrange
      let saved =
        RecordedInput(
          ..original(),
          value: StoredInput(Pin(pin().agent, DefinitionVersion("gone")), ""),
        )
      let store = continue_store(manual(), saved)

      // Act
      let actual = create_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(DefinitionUnavailable)))
      |> or_fail_with(
        "Expected the operation to refuse to continue an unavailable version",
      )
    }),
    it(
      "reject a change to a continuing session's effective order before admission",
      fn() {
        // Arrange
        let store = commands(manual())

        // Act
        let actual =
          create_run(
            set_session_order(continuation(), SharedOrder),
            store,
            by: caller(),
          )

        // Assert
        actual
        |> should
        |> be_equal(Error(problem_without_run(RunChanged)))
        |> or_fail_with(
          "Expected the operation to reject a change to a continuing session's effective order before admission",
        )
      },
    ),
    it("reject a store that changes the recorded order during acceptance", fn() {
      // Arrange
      let store = continue_store(manual(), original())

      // Act
      let actual = create_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a store that changes the recorded order during acceptance",
      )
    }),
    it("preserve a revocation at the final acceptance check", fn() {
      // Arrange
      let store =
        RunStore(..commands(manual()), accept: fn(_, _) {
          Error(problem_without_run(HistoryDenied("revoked")))
        })

      // Act
      let actual = create_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(HistoryDenied("revoked"))))
      |> or_fail_with(
        "Expected the operation to preserve a revocation at the final acceptance check",
      )
    }),
    it("recognize redelivery before reading the original input again", fn() {
      // Arrange
      let store = with_receipt(accepted())

      // Act
      let actual = automatic_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(RunId(nil)))
      |> or_fail_with(
        "Expected the operation to recognize redelivery before reading the original input again",
      )
    }),
    it("return the same acceptance for a repeated follow-up", fn() {
      // Arrange
      let store = with_receipt(accepted())

      // Act
      let actual = automatic_run(follow_up(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(RunId(nil)))
      |> or_fail_with(
        "Expected the operation to return the same acceptance for a repeated follow-up",
      )
    }),
    it("trace a repeated delivery through its original run after handoff", fn() {
      // Arrange
      let next =
        Run(
          ..changed(automatic(), finished()),
          pin: Pin(create_agent_ref(max), DefinitionVersion("two")),
        )
      let store =
        RunStore(..with_receipt(accepted()), await: fn(_, _, _, _) { Ok(next) })

      // Act
      let actual =
        observe_run(follow_up(), store, by: caller(), return_when: OnFinish)

      // Assert
      actual
      |> should
      |> be_equal(Ok(next))
      |> or_fail_with(
        "Expected the operation to trace a repeated delivery through its original run after handoff",
      )
    }),
    it("deny an earlier receipt when the caller loses access", fn() {
      // Arrange
      let store =
        RunStore(..commands(automatic()), receipt: fn(_, _, _) {
          Error(problem_without_run(HistoryDenied("revoked")))
        })

      // Act
      let actual = automatic_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(HistoryDenied("revoked"))))
      |> or_fail_with(
        "Expected the operation to deny an earlier receipt when the caller loses access",
      )
    }),
    it("reject a receipt for a different source with the same identifier", fn() {
      // Arrange
      let store =
        with_receipt(
          Acceptance(
            ..accepted(),
            key: InputKey(..key(), source: InputSource("other", "delivery")),
          ),
        )

      // Act
      let actual = automatic_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a receipt for a different source with the same identifier",
      )
    }),
    it(
      "reject a receipt for a second intentional input from the same source",
      fn() {
        // Arrange
        let store =
          with_receipt(
            Acceptance(
              ..accepted(),
              key: InputKey(..key(), source: InputSource("topic", "second")),
            ),
          )

        // Act
        let actual = automatic_run(continuation(), store, by: caller())

        // Assert
        actual
        |> should
        |> be_equal(Error(problem_without_run(RunChanged)))
        |> or_fail_with(
          "Expected the operation to reject a receipt for a second intentional input from the same source",
        )
      },
    ),
    it("refuse a receipt issued to a different agent", fn() {
      // Arrange
      let store =
        with_receipt(
          Acceptance(
            ..accepted(),
            initial: Run(
              ..automatic(),
              pin: Pin(create_agent_ref(max), pin().version),
            ),
          ),
        )

      // Act
      let actual = automatic_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to refuse a receipt issued to a different agent",
      )
    }),
    it("refuse a receipt for a different goal", fn() {
      // Arrange
      let store =
        with_receipt(
          Acceptance(
            ..accepted(),
            initial: Run(..automatic(), goal: Some(GoalRef(max))),
          ),
        )

      // Act
      let actual = automatic_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to refuse a receipt for a different goal",
      )
    }),
    it("refuse a receipt that names different actions", fn() {
      // Arrange
      let store =
        with_receipt(
          Acceptance(
            ..accepted(),
            initial: Run(..automatic(), actions: actions()),
          ),
        )

      // Act
      let actual = automatic_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to refuse a receipt that names different actions",
      )
    }),
    it("reject a receipt for another principal", fn() {
      // Arrange
      let store = with_receipt(Acceptance(..accepted(), person: "pat"))

      // Act
      let actual = automatic_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a receipt for another principal",
      )
    }),
    it("reject a receipt from a different tenant", fn() {
      // Arrange
      let store =
        with_receipt(
          Acceptance(
            ..accepted(),
            initial: Run(..automatic(), organization: "other"),
          ),
        )

      // Act
      let actual = automatic_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a receipt from a different tenant",
      )
    }),
    it("reject a receipt from a different session", fn() {
      // Arrange
      let store =
        with_receipt(
          Acceptance(
            ..accepted(),
            initial: Run(..automatic(), session_id: SessionId(nil)),
          ),
        )

      // Act
      let actual = automatic_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a receipt from a different session",
      )
    }),
    it("preserve the original driver's identity on redelivery", fn() {
      // Arrange
      let store = with_receipt(Acceptance(..accepted(), initial: manual()))

      // Act
      let actual = automatic_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to preserve the original driver's identity on redelivery",
      )
    }),
    it("require an acceptance snapshot that fits its driver", fn() {
      // Arrange
      let store =
        with_receipt(
          Acceptance(..accepted(), initial: Run(..automatic(), status: Ready)),
        )

      // Act
      let actual = automatic_run(continuation(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to require an acceptance snapshot that fits its driver",
      )
    }),
    it("verify the expected order before replaying an acceptance", fn() {
      // Arrange
      let store = with_receipt(accepted())

      // Act
      let actual =
        automatic_run(
          set_session_order(follow_up(), PerSourceOrder),
          store,
          by: caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to verify the expected order before replaying an acceptance",
      )
    }),
    it("trace a new follow-up to its session and authenticated principal", fn() {
      // Arrange
      let store =
        RunStore(
          ..commands(automatic()),
          receipt: fn(_, incoming, person) { check_source(incoming, person) },
          accept: accept_follow_up,
        )

      // Act
      let actual = automatic_run(follow_up(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(RunId(nil)))
      |> or_fail_with(
        "Expected the operation to trace a new follow-up to its session and authenticated principal",
      )
    }),
    it("preserve the intended action order in a matching acceptance", fn() {
      // Arrange
      let store =
        with_receipt(
          Acceptance(
            ..accepted(),
            initial: Run(..automatic(), actions: actions()),
          ),
        )
      let selected =
        follow_up()
        |> add_action(ActionRef(namespace_dns), tool: echo_tool())
        |> add_action(ActionRef(namespace_oid), tool: echo_tool())

      // Act
      let actual = automatic_run(selected, store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(RunId(nil)))
      |> or_fail_with(
        "Expected the operation to preserve the intended action order in a matching acceptance",
      )
    }),
    it(
      "preserve the transcript and append one attributed follow-up across redelivery",
      fn() {
        // Arrange
        let expected =
          Transcript(
            [
              #(key().source, "hello", RunId(nil)),
              #(original().key.source, "earlier", RunId(max)),
            ],
            Some(accepted()),
          )
        let after =
          Run(
            ..changed(automatic(), finished()),
            pin: Pin(create_agent_ref(max), DefinitionVersion("two")),
          )

        // Act
        let actual = trace_delivery()

        // Assert
        actual
        |> should
        |> be_equal(#(Ok(RunId(nil)), Ok(after), expected))
        |> or_fail_with(
          "Expected the operation to preserve the transcript and append one attributed follow-up across redelivery",
        )
      },
    ),
    it("return a completed run with no goal and no assessment", fn() {
      // Arrange
      let store = commands(automatic())

      // Act
      let actual =
        observe_run(request(), store, by: caller(), return_when: OnFinish)
        |> result.map(read_assessment)

      // Assert
      actual
      |> should
      |> be_equal(Ok(#(finished(), None, Assessment(NotAssessed, [], []))))
      |> or_fail_with("Finishing a run cannot supply a goal or a judgment")
    }),
    it("return a paused run with no goal and no assessment", fn() {
      // Arrange
      let store = commands(automatic())

      // Act
      let actual =
        pause_run(request(), store, by: caller()) |> result.map(read_assessment)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(#(Waiting([ProviderTurn]), None, Assessment(NotAssessed, [], []))),
      )
      |> or_fail_with("Pausing a run cannot supply a goal or a judgment")
    }),
    it("distinguish a bound goal awaiting review from an absent goal", fn() {
      // Arrange
      let stored = Run(..manual(), goal: Some(GoalRef(max)))

      // Act
      let actual =
        read_run(RunId(nil), commands(stored), by: caller())
        |> result.map(map(_, read_assessment))

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Some(#(Ready, Some(GoalRef(max)), Assessment(NotAssessed, [], [])))),
      )
      |> or_fail_with(
        "Expected the goal reference to survive before evaluation",
      )
    }),
    it("preserve an unmet goal after normal completion", fn() {
      // Arrange
      let finding =
        RequirementResult(RequirementRef(nil), Unmet, [
          EvidenceRef(namespace_dns),
        ])
      let stored =
        Run(
          ..initial(Automatic, finished()),
          goal: Some(GoalRef(max)),
          assessment: Assessment(Unmet, [finding], []),
        )

      // Act
      let actual =
        read_run(RunId(nil), commands(stored), by: caller())
        |> result.map(map(_, read_assessment))

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          Some(#(
            finished(),
            Some(GoalRef(max)),
            Assessment(Unmet, [finding], []),
          )),
        ),
      )
      |> or_fail_with(
        "A completed response cannot establish that the intended effect happened",
      )
    }),
    it("preserve an achieved goal after execution fails", fn() {
      // Arrange
      let receipt = EvidenceRef(namespace_url)
      let stored =
        Run(
          ..initial(Automatic, Finished(Failed(OwnershipLost))),
          goal: Some(GoalRef(max)),
          assessment: Assessment(Achieved, [], [receipt]),
        )

      // Act
      let actual =
        read_run(RunId(nil), commands(stored), by: caller())
        |> result.map(map(_, read_assessment))

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          Some(#(
            Finished(Failed(OwnershipLost)),
            Some(GoalRef(max)),
            Assessment(Achieved, [], [receipt]),
          )),
        ),
      )
      |> or_fail_with("Execution failure cannot erase confirmed success")
    }),
    it(
      "keep an inconclusive check distinct from an unchecked requirement",
      fn() {
        // Arrange
        let checked = RequirementResult(RequirementRef(nil), Unknown, [])
        let pending = RequirementResult(RequirementRef(max), NotAssessed, [])
        let stored =
          Run(
            ..initial(Automatic, finished()),
            goal: Some(GoalRef(max)),
            assessment: Assessment(Unknown, [checked, pending], []),
          )

        // Act
        let actual =
          read_run(RunId(nil), commands(stored), by: caller())
          |> result.map(map(_, read_assessment))

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(
            Some(#(
              finished(),
              Some(GoalRef(max)),
              Assessment(Unknown, [checked, pending], []),
            )),
          ),
        )
        |> or_fail_with(
          "Missing evidence alone cannot distinguish an unchecked goal from an inconclusive check",
        )
      },
    ),
    it(
      "return the refund and email findings separately from the overall judgment",
      fn() {
        // Arrange
        let refund =
          RequirementResult(RequirementRef(nil), Achieved, [
            EvidenceRef(namespace_dns),
          ])
        let email =
          RequirementResult(RequirementRef(max), Unmet, [
            EvidenceRef(namespace_oid),
          ])
        let finding =
          Assessment(PartiallyAchieved, [refund, email], [
            EvidenceRef(namespace_url),
          ])
        let start = Run(..automatic(), goal: Some(GoalRef(max)))
        let store =
          RunStore(..preset(start), await: fn(current, _, _, _) {
            Ok(Run(..changed(current, finished()), assessment: finding))
          })
        let ready = set_goal(request(), GoalRef(max))

        // Act
        let actual =
          observe_run(ready, store, by: caller(), return_when: OnFinish)
          |> result.map(read_assessment)

        // Assert
        actual
        |> should
        |> be_equal(Ok(#(finished(), Some(GoalRef(max)), finding)))
        |> or_fail_with(
          "Expected separate evidence for the refund, failed email and overall partial result",
        )
      },
    ),
    it(
      "keep a pending overall judgment even after a requirement is assessed",
      fn() {
        // Arrange
        let checked =
          RequirementResult(RequirementRef(max), Achieved, [
            EvidenceRef(namespace_oid),
          ])
        let stored =
          Run(
            ..initial(Automatic, Waiting([ProviderTurn])),
            goal: Some(GoalRef(max)),
            assessment: Assessment(NotAssessed, [checked], []),
          )

        // Act
        let actual =
          read_run(RunId(nil), commands(stored), by: caller())
          |> result.map(map(_, read_assessment))

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(
            Some(#(
              Waiting([ProviderTurn]),
              Some(GoalRef(max)),
              Assessment(NotAssessed, [checked], []),
            )),
          ),
        )
        |> or_fail_with(
          "Checking one requirement must not assess the entire goal",
        )
      },
    ),
    it("refuse to advance a manual snapshot whose assessment has changed", fn() {
      // Arrange
      let earlier = Run(..manual(), goal: Some(GoalRef(max)))
      let latest = Run(..earlier, assessment: Assessment(Unknown, [], []))

      // Act
      let actual = run_next_step(earlier, commands(latest), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected stale assessment data to fail the versioned snapshot check",
      )
    }),
    it("preserve separate findings on runs sharing the same goal", fn() {
      // Arrange
      let first =
        Run(
          ..initial(Automatic, finished()),
          goal: Some(GoalRef(max)),
          assessment: Assessment(Achieved, [], [EvidenceRef(nil)]),
        )
      let second =
        Run(
          ..first,
          id: RunId(max),
          session_id: SessionId(nil),
          status: Running,
          assessment: Assessment(NotAssessed, [], []),
        )

      // Act
      let actual =
        read_run(RunId(max), commands(second), by: caller())
        |> result.map(map(_, read_assessment))

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          Some(#(Running, Some(GoalRef(max)), Assessment(NotAssessed, [], []))),
        ),
      )
      |> or_fail_with("A shared goal cannot imply a shared assessment")
    }),
    it(
      "create a manual run with the resolved settings and a shared session",
      fn() {
        // Act
        let actual = create_run(request(), commands(manual()), by: caller())

        // Assert
        actual
        |> should
        |> be_equal(Ok(manual()))
        |> or_fail_with(
          "Expected the operation to create a manual run with the resolved settings and a shared session",
        )
      },
    ),
    it("advance exactly one unit from the accepted manual snapshot", fn() {
      // Act
      let actual = manual_run(request(), commands(manual()), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(changed(manual(), Running)))
      |> or_fail_with(
        "Expected the operation to advance exactly one unit from the accepted manual snapshot",
      )
    }),
    it("accept a manual unit after a wait has been resolved", fn() {
      // Arrange
      let available = initial(Manual, Running)

      // Act
      let actual = run_next_step(available, commands(available), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(changed(available, Running)))
      |> or_fail_with(
        "Expected the operation to accept a manual unit after a wait has been resolved",
      )
    }),
    it("return the automatic ID after acceptance", fn() {
      // Act
      let actual = automatic_run(request(), commands(automatic()), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(RunId(nil)))
      |> or_fail_with(
        "Expected the operation to return the automatic ID after acceptance",
      )
    }),
    it("preserve the same committed pause across both public drivers", fn() {
      // Arrange
      let store =
        RunStore(..commands(manual()), advance: fn(snapshot, expected, person) {
          observe(snapshot, expected, OnPauseOrFinish, person)
        })
      // Act
      let assert Ok(explicit) = manual_run(request(), store, by: caller())
      let assert Ok(driven) =
        pause_run(request(), commands(automatic()), by: caller())
      let actual = #(
        explicit.driver,
        driven.driver,
        Run(..explicit, driver: driven.driver),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(Manual, Automatic, driven))
      |> or_fail_with(
        "The caller keeps the selected driver across the same committed transition",
      )
    }),
    it("observe the first pause through the convenience call", fn() {
      // Act
      let actual = pause_run(request(), commands(automatic()), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(changed(automatic(), Waiting([ProviderTurn]))))
      |> or_fail_with(
        "Expected the operation to observe the first pause through the convenience call",
      )
    }),
    it("honor an explicit pause choice", fn() {
      // Act
      let actual =
        observe_run(
          request(),
          commands(automatic()),
          by: caller(),
          return_when: OnPauseOrFinish,
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(changed(automatic(), Waiting([ProviderTurn]))))
      |> or_fail_with(
        "Expected the operation to honor an explicit pause choice",
      )
    }),
    it("honor an explicit finish choice", fn() {
      // Act
      let actual =
        observe_run(
          request(),
          commands(automatic()),
          by: caller(),
          return_when: OnFinish,
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(changed(automatic(), finished())))
      |> or_fail_with(
        "Expected the operation to honor an explicit finish choice",
      )
    }),
    it("observe a finish across an already committed pause", fn() {
      // Arrange
      let first = initial(Automatic, Waiting([ProviderTurn]))

      // Act
      let actual =
        observe_run(
          request(),
          commands(first),
          by: caller(),
          return_when: OnFinish,
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(changed(first, finished())))
      |> or_fail_with(
        "Expected the operation to observe a finish across an already committed pause",
      )
    }),
    it("return an existing pause without losing it to a later finish", fn() {
      // Arrange
      let first = initial(Automatic, Waiting([ProviderTurn]))

      // Act
      let actual = pause_run(request(), commands(first), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(first))
      |> or_fail_with(
        "Expected the operation to return an existing pause without losing it to a later finish",
      )
    }),
    it(
      "return an already committed cancellation through the finish command",
      fn() {
        // Arrange
        let first = initial(Automatic, Finished(Cancelled("editor", "stop")))

        // Act
        let actual =
          observe_run(
            request(),
            commands(first),
            by: caller(),
            return_when: OnFinish,
          )

        // Assert
        actual
        |> should
        |> be_equal(Ok(first))
        |> or_fail_with(
          "Expected the operation to return an already committed cancellation through the finish command",
        )
      },
    ),
    it("load a snapshot for an authorized caller", fn() {
      // Act
      let actual = read_run(RunId(nil), commands(manual()), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(manual())))
      |> or_fail_with(
        "Expected the operation to load a snapshot for an authorized caller",
      )
    }),
    it("return an ordinary absence on a missing lookup", fn() {
      // Act
      let actual = read_run(RunId(nil), unavailable(), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(None))
      |> or_fail_with(
        "Expected the operation to return an ordinary absence on a missing lookup",
      )
    }),
    it("preserve a failed scoped read", fn() {
      // Act
      let actual =
        read_run(
          RunId(nil),
          commands(manual()),
          by: Principal("outsider", "studio", []),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(HistoryDenied("private"))))
      |> or_fail_with("Expected the operation to preserve a failed scoped read")
    }),
    it(
      "preserve authorized goal and action bindings in declaration order",
      fn() {
        // Arrange
        let first =
          request()
          |> add_parts([UserText("first")])
          |> add_action(ActionRef(namespace_dns), tool: echo_tool())
        let value =
          bound_request(
            first,
            SessionId(max),
            PerSourceOrder,
            GoalRef(max),
            ActionRef(namespace_oid),
            echo_tool(),
            [UserText("second"), UserText("last")],
            string("private"),
          )
        let store = RunStore(..commands(bound()), accept: accept_bound)

        // Act
        let actual = create_run(value, store, by: caller())

        // Assert
        actual
        |> should
        |> be_equal(Ok(bound()))
        |> or_fail_with(
          "Expected the operation to preserve authorized goal and action bindings in declaration order",
        )
      },
    ),
    it(
      "preserve the existing order when a session is selected without a preference",
      fn() {
        // Arrange
        let stored = Run(..manual(), order: PerSourceOrder)

        // Act
        let actual =
          create_run(
            set_session(request(), SessionId(max)),
            preset(stored),
            by: caller(),
          )

        // Assert
        actual
        |> should
        |> be_equal(Ok(stored))
        |> or_fail_with(
          "Expected the operation to preserve the existing order when a session is selected without a preference",
        )
      },
    ),
    it("support per-source order on new work", fn() {
      // Arrange
      let stored = Run(..manual(), order: PerSourceOrder)
      let store =
        RunStore(
          ..commands(stored),
          accept: fn(current, submission: Submission(String, String, String)) {
            case submission.target {
              NewSession(PerSourceOrder) -> Ok(current)
              _ -> Error(problem(OwnershipLost))
            }
          },
        )

      // Act
      let actual =
        create_run(
          set_session_order(request(), PerSourceOrder),
          store,
          by: caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(stored))
      |> or_fail_with(
        "Expected the operation to support per-source order on new work",
      )
    }),
    it("refuse a response that changes the existing order", fn() {
      // Act
      let actual =
        create_run(
          request()
            |> set_session(SessionId(max))
            |> set_session_order(PerSourceOrder),
          preset(manual()),
          by: caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to refuse a response that changes the existing order",
      )
    }),
    it("refuse a response for another session", fn() {
      // Act
      let actual =
        create_run(
          set_session(request(), SessionId(nil)),
          preset(manual()),
          by: caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to refuse a response for another session",
      )
    }),
    it("refuse a changed goal on acceptance", fn() {
      // Act
      let actual =
        create_run(
          set_goal(request(), GoalRef(nil)),
          preset(manual()),
          by: caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to refuse a changed goal on acceptance",
      )
    }),
    it("reject an action whose tool is outside the pinned registration", fn() {
      // Act
      let actual =
        create_run(
          add_action(
            request(),
            ActionRef(nil),
            tool: set_strict_input(echo_tool()),
          ),
          commands(manual()),
          by: caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(ToolBindingMismatch)))
      |> or_fail_with(
        "Expected the operation to reject an action whose tool is outside the pinned registration",
      )
    }),
    it("reject an unregistered agent before acceptance", fn() {
      // Arrange
      let other =
        create_binding(agent(name: "missing"), reference: create_agent_ref(max))

      // Act
      let actual =
        create_run(
          create_request(agent: other) |> set_input("hello"),
          commands(manual()),
          by: caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem_without_run(UnknownAgent(create_agent_ref(max)))),
      )
      |> or_fail_with(
        "Expected the operation to reject an unregistered agent before acceptance",
      )
    }),
    it("reject a start with only an inherited budget", fn() {
      // Act
      let actual =
        create_run(
          create_request(agent: binding()) |> set_input("hello"),
          commands(manual()),
          by: caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(BudgetNotSet)))
      |> or_fail_with(
        "Expected the operation to reject a start with only an inherited budget",
      )
    }),
    it("retain the cause when loading inherited controls fails", fn() {
      // Arrange
      let store =
        RunStore(..commands(manual()), inherited: fn(_, _, _) {
          Error(problem(OwnershipLost))
        })

      // Act
      let actual = create_run(request(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with(
        "Expected the operation to retain the cause when loading inherited controls fails",
      )
    }),
    it("retain the original write failure", fn() {
      // Arrange
      let store =
        RunStore(..commands(manual()), accept: fn(_, _) {
          Error(problem(OwnershipLost))
        })

      // Act
      let actual = create_run(request(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with(
        "Expected the operation to retain the original write failure",
      )
    }),
    it("refuse an automatic ID from a manual acceptance", fn() {
      // Act
      let actual = automatic_run(request(), preset(manual()), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to refuse an automatic ID from a manual acceptance",
      )
    }),
    it("reject ready state for an automatic driver", fn() {
      // Act
      let actual =
        automatic_run(
          request(),
          preset(initial(Automatic, Ready)),
          by: caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject ready state for an automatic driver",
      )
    }),
    it("refuse a manual acceptance that already started", fn() {
      // Act
      let actual =
        create_run(request(), preset(initial(Manual, Running)), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to refuse a manual acceptance that already started",
      )
    }),
    it("reject a snapshot under a different definition version", fn() {
      // Arrange
      let other =
        Run(
          ..manual(),
          pin: Pin(create_agent_ref(nil), DefinitionVersion("other")),
        )

      // Act
      let actual = create_run(request(), preset(other), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a snapshot under a different definition version",
      )
    }),
    it("distinguish absence on a command from a missing lookup", fn() {
      // Act
      let actual = run_next_step(manual(), unavailable(), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunNotFound)))
      |> or_fail_with(
        "Expected the operation to distinguish absence on a command from a missing lookup",
      )
    }),
    it("reject an old manual version before asking for a new step", fn() {
      // Arrange
      let store =
        RunStore(..commands(changed(manual(), Running)), advance: fn(_, _, _) {
          panic as "Claimed a stale snapshot"
        })

      // Act
      let actual = run_next_step(manual(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject an old manual version before asking for a new step",
      )
    }),
    it("reject a different snapshot with the same version", fn() {
      // Act
      let actual =
        run_next_step(
          manual(),
          commands(initial(Manual, Running)),
          by: caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a different snapshot with the same version",
      )
    }),
    it("reject a manual step for automatic work", fn() {
      // Act
      let actual =
        run_next_step(automatic(), commands(automatic()), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a manual step for automatic work",
      )
    }),
    it("reject a manual step during a wait", fn() {
      // Arrange
      let current = initial(Manual, Waiting([ProviderTurn]))

      // Act
      let actual = run_next_step(current, commands(current), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a manual step during a wait",
      )
    }),
    it("preserve the outcome when a run already finished", fn() {
      // Arrange
      let current = initial(Manual, finished())

      // Act
      let actual = run_next_step(current, commands(current), by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunFinished(Completed(TextOutput("done"))))))
      |> or_fail_with(
        "Expected the operation to preserve the outcome when a run already finished",
      )
    }),
    it("retain an atomic conflict reported after the preliminary read", fn() {
      // Arrange
      let store =
        RunStore(..commands(manual()), advance: fn(_, _, _) {
          Error(problem(RunChanged))
        })

      // Act
      let actual = run_next_step(manual(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected the operation to retain an atomic conflict reported after the preliminary read",
      )
    }),
    it("retain ownership loss during a manual advance", fn() {
      // Arrange
      let store =
        RunStore(..commands(manual()), advance: fn(_, _, _) {
          Error(problem(OwnershipLost))
        })

      // Act
      let actual = run_next_step(manual(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with(
        "Expected the operation to retain ownership loss during a manual advance",
      )
    }),
    it("require the next snapshot to have a new version", fn() {
      // Arrange
      let store =
        RunStore(..commands(manual()), advance: fn(current, _, _) {
          Ok(Run(..current, status: Running))
        })

      // Act
      let actual = run_next_step(manual(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected the operation to require the next snapshot to have a new version",
      )
    }),
    it("reject a returned ready state after a claimed step", fn() {
      // Arrange
      let store =
        RunStore(..commands(manual()), advance: fn(current, _, _) {
          Ok(changed(current, Ready))
        })

      // Act
      let actual = run_next_step(manual(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a returned ready state after a claimed step",
      )
    }),
    it("refuse a cross-organization read result", fn() {
      // Act
      let actual =
        read_run(
          RunId(nil),
          commands(Run(..manual(), organization: "other")),
          by: caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected the operation to refuse a cross-organization read result",
      )
    }),
    it("reject a different run returned by storage", fn() {
      // Arrange
      let store =
        RunStore(..commands(manual()), read: fn(_, _, _) {
          Ok(Some(Run(..manual(), id: RunId(max))))
        })

      // Act
      let actual = read_run(RunId(nil), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a different run returned by storage",
      )
    }),
    it("retain the cause of a failed wait", fn() {
      // Arrange
      let store =
        RunStore(..commands(automatic()), await: fn(_, _, _, _) {
          Error(problem(OwnershipLost))
        })

      // Act
      let actual =
        observe_run(request(), store, by: caller(), return_when: OnFinish)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with(
        "Expected the operation to retain the cause of a failed wait",
      )
    }),
    it("never return a pause to a finish-only caller", fn() {
      // Arrange
      let store =
        RunStore(..commands(automatic()), await: fn(current, _, _, _) {
          Ok(changed(current, Waiting([ProviderTurn])))
        })

      // Act
      let actual =
        observe_run(request(), store, by: caller(), return_when: OnFinish)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected the operation to never return a pause to a finish-only caller",
      )
    }),
    it("require the order to survive a handoff", fn() {
      // Arrange
      let store =
        RunStore(..commands(automatic()), await: fn(current, _, _, _) {
          Ok(Run(..changed(current, finished()), order: PerSourceOrder))
        })

      // Act
      let actual =
        observe_run(request(), store, by: caller(), return_when: OnFinish)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected the operation to require the order to survive a handoff",
      )
    }),
    it("allow an authorized handoff that preserves the session and goal", fn() {
      // Arrange
      let next =
        Run(
          ..changed(automatic(), finished()),
          pin: Pin(create_agent_ref(max), DefinitionVersion("new")),
        )
      let store =
        RunStore(..commands(automatic()), await: fn(_, _, _, _) { Ok(next) })

      // Act
      let actual =
        observe_run(request(), store, by: caller(), return_when: OnFinish)

      // Assert
      actual
      |> should
      |> be_equal(Ok(next))
      |> or_fail_with(
        "Expected the operation to allow an authorized handoff that preserves the session and goal",
      )
    }),
    it(
      "omit a foreign run ID when a writer returns the wrong organization",
      fn() {
        // Arrange
        let other = Run(..manual(), id: RunId(max), organization: "another")

        // Act
        let actual = create_run(request(), preset(other), by: caller())

        // Assert
        actual
        |> should
        |> be_equal(Error(problem_without_run(RunChanged)))
        |> or_fail_with(
          "Expected the operation to omit a foreign run ID when a writer returns the wrong organization",
        )
      },
    ),
    it("send a structured input through its own binding and codec", fn() {
      // Act
      let actual =
        create_run(
          ready_request(
            numeric(),
            42,
            create_limits(),
            create_budget(RequestCap(4)),
          ),
          number_commands(),
          by: caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(manual()))
      |> or_fail_with(
        "Expected the operation to send a structured input through its own binding and codec",
      )
    }),
    it("deny a changed role before invoking the manual writer", fn() {
      // Arrange
      let person = Principal("lee", "studio", [])
      let store =
        RunStore(..commands(manual()), advance: fn(_, _, _) {
          panic as "Claimed a denied step"
        })

      // Act
      let actual = run_next_step(manual(), store, by: person)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(HistoryDenied("private"))))
      |> or_fail_with(
        "Expected the operation to deny a changed role before invoking the manual writer",
      )
    }),
    it("return an accepted ID without registering a wait", fn() {
      // Arrange
      let store =
        RunStore(..commands(automatic()), await: fn(_, _, _, _) {
          panic as "Unexpected wait"
        })

      // Act
      let actual = automatic_run(request(), store, by: caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(RunId(nil)))
      |> or_fail_with(
        "Expected the operation to return an accepted ID without registering a wait",
      )
    }),
  ])
}

fn key() -> InputKey {
  InputKey("studio", SessionId(max), InputSource("topic", "delivery"))
}

fn continuation() -> RunRequest(String, String, String) {
  continued_session(SessionId(max), agent: binding(), source: key().source)
  |> set_limits(create_limits() |> set_max_turns(10))
  |> set_budget(create_budget(RequestCap(4)))
}

fn original() -> RecordedInput(String, String) {
  RecordedInput(
    InputKey("studio", SessionId(max), InputSource("chat", "original")),
    PerSourceOrder,
    StoredInput(pin(), "\"hello\""),
    text_definition(pin().version),
  )
}

fn recording(
  _snapshot: Run,
  session: SessionId,
  person: Principal,
) -> Result(RecordedInput(String, String), Error(AgentError)) {
  case #(session, person) == #(SessionId(max), caller()) {
    True -> Ok(original())
    False -> Error(problem_without_run(HistoryDenied("private")))
  }
}

fn continue_store(
  snapshot: Run,
  record: RecordedInput(String, String),
) -> RunStore(Run, String, String, String) {
  RunStore(
    ..commands(snapshot),
    recording: fn(_, _, _) { Ok(record) },
    accept: accept_continuation,
  )
}

fn accept_continuation(
  snapshot: Run,
  submission: Submission(String, String, String),
) -> Result(Run, Error(AgentError)) {
  let expected = #(
    StartCommand(binding(), "hello", caller()),
    snapshot.pin.version,
    ExistingSession(SessionId(max), Some(PerSourceOrder)),
    Some(key().source),
    Some(original().key.source),
  )
  let actual = #(
    submission.command,
    submission.version,
    submission.target,
    submission.source,
    submission.previous,
  )
  case actual == expected {
    True -> Ok(snapshot)
    False -> Error(problem(OwnershipLost))
  }
}

fn accepted() -> Acceptance {
  Acceptance(key(), "lee", automatic())
}

fn with_receipt(record: Acceptance) -> RunStore(Run, String, String, String) {
  RunStore(
    ..commands(record.initial),
    recording: fn(_, _, _) { panic as "Reopened an accepted input" },
    receipt: fn(_, _, _) { Ok(Some(record)) },
    accept: fn(_, _) { panic as "Repeated an accepted input" },
  )
}

fn follow_up() -> RunRequest(String, String, String) {
  request()
  |> set_session(SessionId(max))
  |> set_source(key().source)
}

fn check_source(
  incoming: InputKey,
  person: Principal,
) -> Result(Option(Acceptance), Error(AgentError)) {
  case #(incoming, person) == #(key(), caller()) {
    True -> Ok(None)
    False -> Error(problem(OwnershipLost))
  }
}

fn accept_follow_up(
  snapshot: Run,
  submission: Submission(String, String, String),
) -> Result(Run, Error(AgentError)) {
  let expected = #(
    StartCommand(binding(), "hello", caller()),
    ExistingSession(SessionId(max), None),
    Some(key().source),
    None,
  )
  case
    #(
      submission.command,
      submission.target,
      submission.source,
      submission.previous,
    )
    == expected
  {
    True -> Ok(snapshot)
    False -> Error(problem(OwnershipLost))
  }
}

fn trace_delivery() -> #(
  Result(RunId, Error(AgentError)),
  Result(Run, Error(AgentError)),
  Transcript,
) {
  let journal = new_subject()
  send(
    journal,
    Transcript([#(original().key.source, "earlier", RunId(max))], None),
  )
  let next =
    Run(
      ..changed(automatic(), finished()),
      pin: Pin(create_agent_ref(max), DefinitionVersion("two")),
    )
  let store =
    RunStore(
      ..commands(automatic()),
      receipt: fn(_, incoming, person) {
        read_delivery(journal, incoming, person)
      },
      accept: fn(snapshot, submission) {
        save_delivery(journal, snapshot, submission)
      },
      await: fn(_, first, _, _) { finish_delivery(first, next) },
    )
  let initial = automatic_run(follow_up(), store, by: caller())
  let repeated =
    observe_run(follow_up(), store, by: caller(), return_when: OnFinish)
  #(initial, repeated, receive_forever(journal))
}

fn read_delivery(
  journal: Subject(Transcript),
  incoming: InputKey,
  person: Principal,
) -> Result(Option(Acceptance), Error(AgentError)) {
  use _ <- try(check_source(incoming, person))
  let log = receive_forever(journal)
  send(journal, log)
  Ok(log.receipt)
}

fn save_delivery(
  journal: Subject(Transcript),
  snapshot: Run,
  submission: Submission(String, String, String),
) -> Result(Run, Error(AgentError)) {
  use run <- try(accept_follow_up(snapshot, submission))
  let log = receive_forever(journal)
  let assert Some(source) = submission.source
  let record =
    Acceptance(
      InputKey(run.organization, run.session_id, source),
      submission.command.by.id,
      run,
    )
  let row = #(source, submission.command.input, run.id)
  send(journal, Transcript([row, ..log.history], Some(record)))
  Ok(run)
}

fn finish_delivery(first: Run, next: Run) -> Result(Run, Error(AgentError)) {
  case first == accepted().initial {
    True -> Ok(next)
    False -> Error(problem(OwnershipLost))
  }
}

fn caller() -> Principal {
  Principal("lee", "studio", ["reader"])
}

fn binding() -> AgentBinding(String, String, String) {
  agent(name: "worker")
  |> model(Model("example", "local", ModelOptions([])))
  |> add_tool(echo_tool())
  |> create_binding(reference: create_agent_ref(nil))
}

fn pin() -> Pin {
  Pin(create_agent_ref(nil), DefinitionVersion("one"))
}

fn request() -> RunRequest(String, String, String) {
  ready_request(
    binding(),
    "hello",
    create_limits() |> set_max_turns(10),
    create_budget(RequestCap(4)),
  )
}

fn initial(driver: Driver, status: RunStatus) -> Run {
  Run(
    RunId(nil),
    RunVersion(nil),
    driver,
    SessionId(max),
    SharedOrder,
    pin(),
    "studio",
    status,
    None,
    Assessment(NotAssessed, [], []),
    [],
    RunAudience(ReaderId("studio", "lee"), []),
  )
}

fn manual() -> Run {
  initial(Manual, Ready)
}

fn automatic() -> Run {
  initial(Automatic, Running)
}

fn changed(current: Run, status: RunStatus) -> Run {
  Run(..current, version: RunVersion(namespace_url), status:)
}

fn finished() -> RunStatus {
  Finished(Completed(TextOutput("done")))
}

fn problem(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(Some(RunId(nil)), None, reason))
}

fn problem_without_run(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, reason))
}

fn commands(snapshot: Run) -> RunStore(Run, String, String, String) {
  let assert Ok(registry) =
    create_config()
    |> add_provider(adapter())
    |> add_agent(
      binding(),
      definition: text_definition(DefinitionVersion("one")),
    )
    |> validate_config
  RunStore(
    store: snapshot,
    registry:,
    sponsored: None,
    speaker: None,
    recording: recording,
    receipt: fn(_, _, _) { Ok(None) },
    inherited: fn(_, _, _) {
      Ok([HelperBudget(max, create_budget(RequestCap(3)))])
    },
    accept: accept,
    read: read,
    advance: advance,
    await: observe,
  )
}

fn accept(
  snapshot: Run,
  submission: Submission(String, String, String),
) -> Result(Run, Error(AgentError)) {
  let expected =
    Submission(
      StartCommand(binding(), "hello", caller()),
      DefinitionVersion("one"),
      snapshot.driver,
      NewSession(SharedOrder),
      ResolvedControls(
        Shape(depth(3), capacity(20), 10, CountUnfinished),
        create_budget(RequestCap(4)),
        [
          HelperBudget(max, create_budget(RequestCap(3))),
        ],
      ),
      None,
      [],
      [],
      None,
      None,
      None,
      [],
    )
  case submission == expected {
    True -> Ok(snapshot)
    False -> Error(problem(OwnershipLost))
  }
}

fn read(
  snapshot: Run,
  id: RunId,
  person: Principal,
) -> Result(Option(Run), Error(AgentError)) {
  case #(snapshot.id, caller()) == #(id, person) {
    True -> Ok(Some(snapshot))
    False -> Error(problem(HistoryDenied("private")))
  }
}

fn advance(
  snapshot: Run,
  expected: Run,
  person: Principal,
) -> Result(Run, Error(AgentError)) {
  case #(snapshot, caller()) == #(expected, person) {
    True -> Ok(changed(snapshot, Running))
    False -> Error(problem(OwnershipLost))
  }
}

fn observe(
  snapshot: Run,
  first: Run,
  choice: ReturnWhen,
  person: Principal,
) -> Result(Run, Error(AgentError)) {
  case #(snapshot, caller()) == #(first, person), choice {
    True, OnPauseOrFinish -> Ok(changed(first, Waiting([ProviderTurn])))
    True, OnFinish -> Ok(changed(first, finished()))
    False, _ -> Error(problem(OwnershipLost))
  }
}

fn actions() -> List(ActionBinding) {
  let assert Ok(definition) = get_definition(echo_tool())
  [
    ActionBinding(ActionRef(namespace_dns), definition),
    ActionBinding(ActionRef(namespace_oid), definition),
  ]
}

fn bound() -> Run {
  Run(
    ..manual(),
    actions: actions(),
    goal: Some(GoalRef(max)),
    order: PerSourceOrder,
  )
}

fn accept_bound(
  snapshot: Run,
  submission: Submission(String, String, String),
) -> Result(Run, Error(AgentError)) {
  let expected =
    Submission(
      StartCommand(binding(), "hello", caller()),
      DefinitionVersion("one"),
      Manual,
      ExistingSession(SessionId(max), Some(PerSourceOrder)),
      ResolvedControls(
        Shape(depth(3), capacity(20), 10, CountUnfinished),
        create_budget(RequestCap(4)),
        [
          HelperBudget(max, create_budget(RequestCap(3))),
        ],
      ),
      Some(GoalRef(max)),
      actions(),
      [UserText("first"), UserText("second"), UserText("last")],
      Some(string("private")),
      None,
      None,
      [],
    )
  case submission == expected {
    True -> Ok(snapshot)
    False -> Error(problem(OwnershipLost))
  }
}

fn preset(snapshot: Run) -> RunStore(Run, String, String, String) {
  RunStore(..commands(snapshot), accept: fn(stored, _) { Ok(stored) })
}

fn unavailable() -> RunStore(Run, String, String, String) {
  RunStore(..commands(manual()), read: fn(_, _, _) { Ok(None) })
}

fn numeric() -> AgentBinding(Nil, Int, Int) {
  calculator(Model("example", "local", ModelOptions([])))
  |> create_binding(reference: create_agent_ref(nil))
}

fn number_commands() -> RunStore(Run, Nil, Int, Int) {
  let codec = Codec(json.int, decode.int)
  let assert Ok(registry) =
    create_config()
    |> add_provider(adapter())
    |> add_agent(
      numeric(),
      definition: Definition(DefinitionVersion("one"), codec, codec),
    )
    |> validate_config
  RunStore(
    store: manual(),
    registry:,
    sponsored: None,
    speaker: None,
    recording: fn(_, _, _) { panic as "Unexpected stored input" },
    receipt: fn(_, _, _) { panic as "Unexpected redelivery" },
    inherited: fn(_, _, _) { Ok([]) },
    accept: fn(snapshot, submission: Submission(Nil, Int, Int)) {
      case submission.command.input {
        42 -> Ok(snapshot)
        _ -> Error(problem(OwnershipLost))
      }
    },
    read: read,
    advance: advance,
    await: observe,
  )
}

fn recipient() -> Principal {
  Principal("sam", "studio", ["old role"])
}

fn shared() -> RunAudience {
  RunAudience(ReaderId("studio", "lee"), [ReaderId("studio", "sam")])
}

fn channel_store(original: Run) -> RunStore(Run, String, String, String) {
  let inherited =
    create_controls()
    |> config.set_limits(create_limits() |> set_max_turns(10))
    |> config.set_budget(create_budget(RequestCap(4)))
  let assert Ok(registry) =
    create_config()
    |> add_provider(adapter())
    |> add_agent(binding(), definition: text_definition(pin().version))
    |> set_defaults(inherited)
    |> validate_config
  RunStore(..commands(original), registry:, accept: accept_shared)
}

fn accept_shared(
  snapshot: Run,
  submission: Submission(String, String, String),
) -> Result(Run, Error(AgentError)) {
  case
    #(submission.command.by, submission.readers)
    == #(caller(), shared().readers)
  {
    True -> Ok(snapshot)
    False -> Error(problem(OwnershipLost))
  }
}

fn recorded_binding() -> Binding {
  AgentDefinition(pin().agent, pin().version)
}

fn initial_link() -> ForkLink {
  ForkLink(
    4,
    SessionId(namespace_dns),
    RunId(namespace_oid),
    2,
    recorded_binding(),
    FinishedStep(UserMessageStep),
  )
}

fn write_link() -> ForkLink {
  ForkLink(
    9,
    SessionId(namespace_url),
    RunId(namespace_dns),
    1,
    recorded_binding(),
    FinishedStep(ToolCallStep),
  )
}

fn fact(
  link: ForkLink,
  body: ForkBody(String),
) -> JournalStep(ForkBody(String)) {
  JournalStep(
    "studio",
    link.session,
    link.run,
    link.sequence,
    link.binding,
    Authorized(link.binding),
    replay.Finished(Available(body)),
  )
}

fn saved_input() -> JournalStep(ForkBody(String)) {
  fact(initial_link(), ForkInput(original().key.source, original().value))
}

fn receipt() -> JournalStep(ForkBody(String)) {
  fact(write_link(), ForkFact(ToolCallStep, "refund-receipt"))
}

fn history() -> ForkHistory(String) {
  ForkHistory(
    original().key,
    PerSourceOrder,
    9,
    4,
    [initial_link(), write_link()],
    [saved_input(), receipt()],
  )
}

fn restore(
  history: ForkHistory(String),
) -> Result(ForkRecovery(String, String, String), Error(AgentError)) {
  recover_branch(
    history,
    commands(automatic()).registry,
    binding(),
    original().definition,
    caller(),
  )
}

fn with_receipt_step(
  step: JournalStep(ForkBody(String)),
) -> ForkHistory(String) {
  ForkHistory(..history(), steps: [saved_input(), step])
}

fn with_input_step(step: JournalStep(ForkBody(String))) -> ForkHistory(String) {
  ForkHistory(..history(), steps: [step, receipt()])
}

fn fork_store(
  history: ForkHistory(String),
) -> RunStore(Run, String, String, String) {
  let snapshot = Run(..automatic(), order: PerSourceOrder)
  let assert Ok(registry) =
    registered(
      binding(),
      binding(),
      adapter(),
      current: DefinitionVersion("two"),
      prior: pin().version,
    )
  RunStore(
    ..commands(snapshot),
    registry:,
    speaker: None,
    recording: fn(_, _, person) {
      use plan <- try(recover_branch(
        history,
        registry,
        binding(),
        original().definition,
        person,
      ))
      Ok(plan.recording)
    },
    accept: accept_continuation,
  )
}

fn active_request() -> RunRequest(String, String, String) {
  session_input(SessionId(max), "hello")
  |> set_limits(create_limits() |> set_max_turns(10))
  |> set_budget(create_budget(RequestCap(4)))
}

fn speaker_store(
  speaker: Speaker(String, String, String),
) -> RunStore(Run, String, String, String) {
  RunStore(
    ..commands(Run(..manual(), order: PerSourceOrder)),
    speaker: Some(fn(_, _, _) { Ok(speaker) }),
    accept: accept_speaker,
  )
}

fn accept_speaker(
  snapshot: Run,
  submission: Submission(String, String, String),
) -> Result(Run, Error(AgentError)) {
  let actual = #(submission.target, submission.command, submission.version)
  let expected = #(
    ActiveSession(SessionId(max), PerSourceOrder),
    StartCommand(binding(), "hello", caller()),
    pin().version,
  )
  case actual == expected {
    True -> Ok(snapshot)
    False -> Error(problem(OwnershipLost))
  }
}

fn control_store(run: Run, change: RunControl, operation: Operation) {
  let policy = rules() |> allow(anyone(), to: permission(operation))
  let events = new_subject()
  let authority =
    ManagedStore(
      events,
      fn(_, actual, person) {
        let assert True = #(actual, person) == #(operation, caller())
        Ok(Current(
          Actor(ForPerson(caller()), []),
          "studio",
          Some("lee"),
          policy,
        ))
      },
      fn(trace, record) {
        send(trace, record)
        Ok(Nil)
      },
      fn(trace, record) {
        let assert True = record == receive_forever(trace)
        let assert True = record.action.operation == operation
        Ok(ControlScope(run, "lee"))
      },
    )
  ControlStore(authority, fn(trace, scope, actual) {
    let assert True =
      #(trace, scope, actual) == #(events, ControlScope(run, "lee"), change)
    Ok(RunVersion(namespace_url))
  })
}

fn refuse_write(_, _, _) {
  panic as "A rejected control cannot reach the writer"
}

fn protected_control(
  run: Run,
  operation: Operation,
  decision: ManagedAuthority,
) {
  let store = control_store(run, Cancel("private"), operation)
  let authority =
    ManagedStore(
      ..store.authority,
      load: fn(_, _, _) { Ok(decision) },
      apply: fn(_, _) { panic as "Unauthorized run lookup" },
    )
  ControlStore(authority, refuse_write)
}

fn cancelled_run() -> Run {
  initial(Automatic, Finished(Cancelled("lee", "paused")))
}

fn apply_control_for(run, store, change) {
  control_snapshot(run, store, by: caller(), change:)
}

fn collect_signals(events) {
  case receive_forever(events) {
    #("returned", _, _) -> []
    event -> [event, ..collect_signals(events)]
  }
}

fn refuse_signal(_, _, _) {
  panic as "Only a committed cancellation can signal a worker"
}

fn sponsor() {
  Principal("dev", "studio", ["admin"])
}

fn agent_policy() {
  rules() |> allow(itself(pin().agent), to: permission(Start(pin().agent)))
}

fn due_message() {
  Publication(
    "due",
    DefinitionVersion("wire"),
    MessageId(nil),
    "key",
    None,
    "\"notice\"",
  )
}

fn due_tick() {
  Tick("digest", "studio", max, from_unix_seconds(0), MessageId(nil))
}

fn active_registry() {
  sponsored_registry(fn(_, _) { Ok([sponsor()]) })
}

fn sponsored_registry(load) {
  agent(name: "worker")
  |> model(Model("example", "local", ModelOptions([])))
  |> independent_agent(load)
  |> subscriber_registry
}

fn subscriber_registry(definition) {
  let registered =
    definition
    |> create_binding(reference: pin().agent)
    |> add_subscription(to: create_text_topic(
      name: "due",
      version: DefinitionVersion("wire"),
    ))
  let assert Ok(registry) =
    create_config()
    |> add_provider(adapter())
    |> add_agent(registered, definition: text_definition(pin().version))
    |> validate_config
  registry
}

fn sponsored_commands(snapshot, registry, events) {
  let writer =
    SponsorWriter(
      load: fn(_, _, source) {
        Ok(StartScope(source, "live", agent_policy(), StartsEnabled))
      },
      record: fn(_, pin, source, record) {
        send(events, #(pin, source, record))
        Ok(Nil)
      },
      accept: fn(run, _, _, _, record) {
        let assert Allow = record.verdict
        Ok(run)
      },
    )
  RunStore(
    ..commands(snapshot),
    registry:,
    sponsored: Some(writer),
    accept: fn(_, _) { panic },
  )
}

fn with_start_policy(base: RunStore(Run, String, String, String), policy) {
  let assert Some(writer) = base.sponsored
  RunStore(
    ..base,
    sponsored: Some(
      SponsorWriter(
        ..writer,
        load: fn(_, _, source) {
          Ok(StartScope(source, "live", policy, StartsEnabled))
        },
        accept: fn(_, _, _, _, _) { panic },
      ),
    ),
  )
}

fn with_start_source(base: RunStore(Run, String, String, String), source) {
  let assert Some(writer) = base.sponsored
  RunStore(
    ..base,
    sponsored: Some(
      SponsorWriter(..writer, load: fn(_, _, _) {
        Ok(StartScope(source, "live", agent_policy(), StartsEnabled))
      }),
    ),
  )
}

fn schedule_writer(policy) {
  SponsorWriter(
    load: fn(_, _, source) {
      Ok(StartScope(source, "live", policy, StartsEnabled))
    },
    record: fn(events, pin, source, record) {
      send(events, #(pin, source, record))
      Ok(Nil)
    },
    accept: fn(_, _, _, payload, record) {
      let assert Allow = record.verdict
      Ok(payload)
    },
  )
}

fn change_writer(registry, events) {
  SponsorChangeWriter(
    transaction: events,
    registry: registry,
    load: fn(_, target, _) {
      let assert True = target == pin()
      Ok(SponsorScope(sponsor(), "live"))
    },
    record: fn(events, record) {
      send(events, record)
      Ok(Nil)
    },
    apply: fn(_, record) {
      let assert Allow = record.verdict
      case record.change {
        SuspendAgent -> Ok(StartsSuspended)
        RestoreAgent -> Ok(StartsEnabled)
      }
    },
  )
}

fn with_gate(base, status) {
  with_gate_and_rules(base, status, agent_policy())
}

fn with_gate_and_rules(
  base: RunStore(Run, String, String, String),
  status,
  policy,
) {
  let assert Some(writer) = base.sponsored
  RunStore(
    ..base,
    sponsored: Some(
      SponsorWriter(..writer, load: fn(_, _, source) {
        Ok(StartScope(source, "live", policy, status))
      }),
    ),
  )
}
