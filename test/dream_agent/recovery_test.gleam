//// Recover from committed facts with no callbacks or effects.

import dream_access.{create_agent_ref}
import dream_agent/action.{ActionRef, ActionRevision, AttemptId, Inconclusive}
import dream_agent/config.{Pin}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{type Run, ReaderId, Run, RunAudience, SharedOrder}
import dream_agent/failure.{InvalidCrashThreshold}
import dream_agent/goal.{Assessment, EvidenceRef, NotAssessed}
import dream_agent/identity.{
  DecisionId, DefinitionVersion, RunId, RunVersion, SessionId,
}
import dream_agent/limit.{MemoryLimit}
import dream_agent/outcome.{
  Automatic, Cancelled, ConfigInvalid, CrashThresholdReached, Failed, Manual,
  Ready, RunChanged, Running, StoppedAtLimit, Waiting, WaitingForDecision,
}
import dream_agent/recovery.{
  type EligibleWork, type JournalStep, type Snapshot, AwaitAdvance,
  CheckAdmission, EligibleWork, FinishFailure, JournalStep, PlannedStep,
  Recovery, Snapshot, StayClosed, StayParked, create_crash_threshold,
}
import dream_agent/replay.{
  type Binding, type Effect, type Entry, AccessDenied, AgentDefinition,
  AnswerReady, Authorized, Available, CheckStatus, Checked, Confirmed,
  ContentUnavailable, Effect, Finished, KeepClosed, MissingDefinition,
  PendingChild, PendingDecision, PendingEffect, PendingModel, ReconcileAnswer,
  ReconcileChild, ReconcileModel, Removed, RequireDefinition, RestoreDecision,
  Unchecked, Unresolved, UseReceipt, UseRecorded, Withhold,
}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_dns, namespace_oid, namespace_url, nil}
import gleam/option.{None, Some}
import snippets/recover_journal.{recover_journal}
import snippets/recovery_policy.{recovery_policy}

pub fn tests() -> TestSuite {
  describe("Recover one durable run", [
    it("accept the maximum PostgreSQL integer crash threshold", fn() {
      // Act
      let actual = recovery_policy(2_147_483_647)

      // Assert
      actual
      |> should
      |> be_equal(Ok(2_147_483_647))
      |> or_fail_with("Expected to accept the upper endpoint")
    }),
    it("reject a threshold beyond the durable counter before startup", fn() {
      // Arrange
      let reason =
        AgentError(
          None,
          None,
          ConfigInvalid(InvalidCrashThreshold(2_147_483_648)),
        )

      // Act
      let actual = recovery_policy(2_147_483_648)

      // Assert
      actual
      |> should
      |> be_equal(Error(agent_error_to_dream_error(reason)))
      |> or_fail_with("Expected a typed range error before the first crash")
    }),
    it("reject a zero threshold before recovery", fn() {
      // Arrange
      let reason =
        AgentError(None, None, ConfigInvalid(InvalidCrashThreshold(0)))

      // Act
      let actual = recovery_policy(0)

      // Assert
      actual
      |> should
      |> be_equal(Error(agent_error_to_dream_error(reason)))
      |> or_fail_with("Zero cannot name a crash")
    }),
    it("reject a negative threshold before recovery", fn() {
      // Arrange
      let reason =
        AgentError(None, None, ConfigInvalid(InvalidCrashThreshold(-1)))

      // Act
      let actual = recovery_policy(-1)

      // Assert
      actual
      |> should
      |> be_equal(Error(agent_error_to_dream_error(reason)))
      |> or_fail_with("Expected to preserve the invalid threshold")
    }),
    it("preserve the first crash as an explicit threshold", fn() {
      // Act
      let actual = recovery_policy(1)

      // Assert
      actual
      |> should
      |> be_equal(Ok(1))
      |> or_fail_with("A caller can stop recovery on the first crash")
    }),
    it("return a typed terminal error for an exhausted run", fn() {
      // Arrange
      let reason =
        AgentError(Some(current().id), None, CrashThresholdReached(1))

      // Act
      let actual = agent_error_to_dream_error(reason)

      // Assert
      actual
      |> should
      |> be_equal(dream_errors.Failed("Run crash threshold reached", reason))
      |> or_fail_with(
        "Expected the shared failed category and original run identity",
      )
    }),
    it(
      "finish a run at its explicit threshold before considering ready work",
      fn() {
        // Arrange
        let run = current()
        let recorded = Snapshot(..snapshot(run, [], [work()]), crash_count: 1)

        // Act
        let actual = recover_journal(recorded)

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(Recovery(
            run,
            RunId(max),
            [],
            [work()],
            FinishFailure(Failed(CrashThresholdReached(1))),
          )),
        )
        |> or_fail_with(
          "Expected to finish a run at its explicit threshold before considering ready work",
        )
      },
    ),
    it("leave a confirmed run memory stop closed without a crash", fn() {
      // Arrange
      let run =
        Run(
          ..current(),
          status: outcome.Finished(StoppedAtLimit(MemoryLimit(100_000))),
        )
      let recorded = Snapshot(..snapshot(run, [], []), crash_count: 0)

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Recovery(run, RunId(max), [], [], StayClosed)))
      |> or_fail_with(
        "Expected to leave a confirmed run memory stop closed without a crash",
      )
    }),
    it("keep the original cancellation even at the crash threshold", fn() {
      // Arrange
      let run =
        Run(..current(), status: outcome.Finished(Cancelled("lee", "stop")))
      let recorded = Snapshot(..snapshot(run, [], []), crash_count: 1)

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Recovery(run, RunId(max), [], [], StayClosed)))
      |> or_fail_with(
        "Expected to keep the original cancellation even at the crash threshold",
      )
    }),
    it("preserve original session positions when another run used a gap", fn() {
      // Arrange
      let run = current()
      let recorded =
        snapshot(
          run,
          [
            step(1, Finished(Available("one"))),
            step(3, Finished(Available("three"))),
          ],
          [],
        )

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Recovery(
          run,
          RunId(max),
          [
            PlannedStep(1, UseRecorded("one")),
            PlannedStep(3, UseRecorded("three")),
          ],
          [],
          CheckAdmission,
        )),
      )
      |> or_fail_with(
        "Expected to preserve original session positions when another run used a gap",
      )
    }),
    it("keep an open decision parked without an eligible trigger", fn() {
      // Arrange
      let run = parked()
      let decision = DecisionId(namespace_oid)
      let recorded = snapshot(run, [step(1, PendingDecision(decision))], [])

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Recovery(
          run,
          RunId(max),
          [PlannedStep(1, RestoreDecision(decision))],
          [],
          StayParked,
        )),
      )
      |> or_fail_with(
        "Expected to keep an open decision parked without an eligible trigger",
      )
    }),
    it("keep every eligible target when one decision is ready", fn() {
      // Arrange
      let run = parked()
      let decision = DecisionId(namespace_oid)
      let work = [work(), EligibleWork(..work(), trigger: nil)]
      let recorded = snapshot(run, [step(1, AnswerReady(decision))], work)

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Recovery(
          run,
          RunId(max),
          [PlannedStep(1, ReconcileAnswer(decision))],
          work,
          CheckAdmission,
        )),
      )
      |> or_fail_with(
        "Expected to keep every eligible target when one decision is ready",
      )
    }),
    it(
      "require explicit advancement for a manual run with a ready answer",
      fn() {
        // Arrange
        let run = Run(..parked(), driver: Manual)
        let recorded = snapshot(run, [], [work()])

        // Act
        let actual = recover_journal(recorded)

        // Assert
        actual
        |> should
        |> be_equal(Ok(Recovery(run, RunId(max), [], [work()], AwaitAdvance)))
        |> or_fail_with(
          "Expected to require explicit advancement for a manual run with a ready answer",
        )
      },
    ),
    it("leave a manual wait parked without an answer", fn() {
      // Arrange
      let run = Run(..parked(), driver: Manual)
      let recorded = snapshot(run, [], [])

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Recovery(run, RunId(max), [], [], StayParked)))
      |> or_fail_with(
        "Expected to leave a manual wait parked without an answer",
      )
    }),
    it("preserve a manual run before its first advance", fn() {
      // Arrange
      let run = Run(..current(), status: Ready, driver: Manual)
      let recorded = snapshot(run, [], [])

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Recovery(run, RunId(max), [], [], AwaitAdvance)))
      |> or_fail_with(
        "Expected to preserve a manual run before its first advance",
      )
    }),
    it("keep a cancelled run closed even with pending work", fn() {
      // Arrange
      let run =
        Run(..current(), status: outcome.Finished(Cancelled("lee", "ended")))
      let recorded =
        snapshot(run, [step(1, PendingEffect(effect(), Unchecked))], [work()])

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Recovery(
          run,
          RunId(max),
          [PlannedStep(1, KeepClosed)],
          [work()],
          StayClosed,
        )),
      )
      |> or_fail_with(
        "Expected to keep a cancelled run closed even with pending work",
      )
    }),
    it(
      "recover a confirmed refund and preserve an uncertain email without dispatch",
      fn() {
        // Arrange
        let run = current()
        let receipt = EvidenceRef(namespace_url)
        let email =
          Effect(ActionRef(namespace_oid), ActionRevision(namespace_dns))
        let billing = [AttemptId(nil), AttemptId(max)]
        let child = RunId(namespace_oid)
        let recorded =
          snapshot(
            run,
            [
              step(
                2,
                PendingEffect(
                  effect(),
                  Confirmed(effect(), receipt, Available("refunded")),
                ),
              ),
              step(3, PendingEffect(email, Checked(Inconclusive([receipt])))),
              step(4, PendingModel(billing)),
              step(5, PendingChild(child)),
            ],
            [],
          )

        // Act
        let actual = recover_journal(recorded)

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(Recovery(
            run,
            RunId(max),
            [
              PlannedStep(2, UseReceipt(effect(), receipt, "refunded")),
              PlannedStep(3, Unresolved(email, Inconclusive([receipt]))),
              PlannedStep(4, ReconcileModel(billing)),
              PlannedStep(5, ReconcileChild(child)),
            ],
            [],
            CheckAdmission,
          )),
        )
        |> or_fail_with(
          "Expected to recover a confirmed refund and preserve an uncertain email without dispatch",
        )
      },
    ),
    it("seek status for an unconfirmed write without repeating it", fn() {
      // Arrange
      let run = current()
      let recorded =
        snapshot(run, [step(1, PendingEffect(effect(), Unchecked))], [])

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Recovery(
          run,
          RunId(max),
          [PlannedStep(1, CheckStatus(effect()))],
          [],
          CheckAdmission,
        )),
      )
      |> or_fail_with(
        "Expected to seek status for an unconfirmed write without repeating it",
      )
    }),
    it(
      "withhold denied output and preserve deleted items alongside permitted history",
      fn() {
        // Arrange
        let run = current()
        let private = step(1, Finished(Available("sensitive")))
        let recorded =
          snapshot(
            run,
            [
              JournalStep(..private, access: AccessDenied),
              step(2, Finished(Removed)),
              step(3, Finished(Available("visible"))),
            ],
            [],
          )

        // Act
        let actual = recover_journal(recorded)

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(Recovery(
            run,
            RunId(max),
            [
              PlannedStep(1, Withhold),
              PlannedStep(2, ContentUnavailable),
              PlannedStep(3, UseRecorded("visible")),
            ],
            [],
            CheckAdmission,
          )),
        )
        |> or_fail_with(
          "Expected to withhold denied output and preserve deleted items alongside permitted history",
        )
      },
    ),
    it(
      "surface an unavailable definition without interpreting its result",
      fn() {
        // Arrange
        let run = current()
        let saved = step(1, Finished(Available("original")))
        let recorded =
          snapshot(run, [JournalStep(..saved, access: MissingDefinition)], [])

        // Act
        let actual = recover_journal(recorded)

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(Recovery(
            run,
            RunId(max),
            [PlannedStep(1, RequireDefinition)],
            [],
            CheckAdmission,
          )),
        )
        |> or_fail_with(
          "Expected to surface an unavailable definition without interpreting its result",
        )
      },
    ),
    it("reject history from a foreign organization", fn() {
      // Arrange
      let saved = step(1, Finished(Available("private")))
      let recorded =
        snapshot(current(), [JournalStep(..saved, organization: "other")], [])

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with("Expected to reject history from a foreign organization")
    }),
    it("reject history from a sibling run", fn() {
      // Arrange
      let saved = step(1, Finished(Available("private")))
      let recorded =
        snapshot(current(), [JournalStep(..saved, run: RunId(max))], [])

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with("Expected to reject history from a sibling run")
    }),
    it("reject history from a different session", fn() {
      // Arrange
      let saved = step(1, Finished(Available("private")))
      let recorded =
        snapshot(current(), [JournalStep(..saved, session: SessionId(max))], [])

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with("Expected to reject history from a different session")
    }),
    it("refuse a trigger for another organization", fn() {
      // Arrange
      let current = parked()
      let recorded =
        snapshot(current, [], [
          work(),
          EligibleWork(..work(), organization: "other"),
        ])

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with("Expected to refuse a trigger for another organization")
    }),
    it("refuse a trigger for another tree", fn() {
      // Arrange
      let current = parked()
      let recorded =
        snapshot(current, [], [work(), EligibleWork(..work(), root: RunId(nil))])

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with("Expected to refuse a trigger for another tree")
    }),
    it("refuse a trigger for a sibling", fn() {
      // Arrange
      let current = parked()
      let recorded =
        snapshot(current, [], [
          work(),
          EligibleWork(..work(), target: RunId(namespace_oid)),
        ])

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with("Expected to refuse a trigger for a sibling")
    }),
    it("reject a duplicate journal position", fn() {
      // Arrange
      let first = step(2, Finished(Removed))
      let recorded =
        snapshot(current(), [first, step(2, Finished(Removed))], [])

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with("Expected to reject a duplicate journal position")
    }),
    it("reject a reversed journal position", fn() {
      // Arrange
      let first = step(2, Finished(Removed))
      let recorded =
        snapshot(current(), [first, step(1, Finished(Removed))], [])

      // Act
      let actual = recover_journal(recorded)

      // Assert
      actual
      |> should
      |> be_equal(Error(changed()))
      |> or_fail_with("Expected to reject a reversed journal position")
    }),
  ])
}

fn current() -> Run {
  Run(
    RunId(namespace_dns),
    RunVersion(nil),
    Automatic,
    SessionId(namespace_url),
    SharedOrder,
    Pin(create_agent_ref(nil), DefinitionVersion("original")),
    "studio",
    Running,
    None,
    Assessment(NotAssessed, [], []),
    [],
    RunAudience(ReaderId("studio", "lee"), []),
  )
}

fn parked() -> Run {
  Run(
    ..current(),
    status: Waiting([WaitingForDecision(DecisionId(namespace_oid))]),
  )
}

fn binding() -> Binding {
  AgentDefinition(current().pin.agent, current().pin.version)
}

fn effect() -> Effect {
  Effect(ActionRef(nil), ActionRevision(max))
}

fn step(position: Int, entry: Entry(String)) -> JournalStep(String) {
  JournalStep(
    current().organization,
    current().session_id,
    current().id,
    position,
    binding(),
    Authorized(binding()),
    entry,
  )
}

fn work() -> EligibleWork {
  EligibleWork("studio", RunId(max), current().id, namespace_oid)
}

fn snapshot(
  run: Run,
  steps: List(JournalStep(String)),
  work: List(EligibleWork),
) -> Snapshot(String) {
  let assert Ok(threshold) = create_crash_threshold(1)
  Snapshot(run, RunId(max), 0, threshold, steps, work)
}

fn changed() -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(Some(current().id), None, RunChanged))
}
