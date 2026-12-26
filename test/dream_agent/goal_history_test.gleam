import dream_access.{type Principal, Principal, create_agent_ref}
import dream_agent/config.{type Pin, Pin}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/event.{ContentRef}
import dream_agent/execution.{type Run, ReaderId, Run, RunAudience, SharedOrder}
import dream_agent/goal.{
  Achieved, Assessment, EvidenceRef, GoalRef, NotAssessed, PartiallyAchieved,
  RequirementRef, RequirementResult, Unknown, Unmet,
}
import dream_agent/goal_history.{
  Entry, Judgment, Reader, RunHistory, SharedHistory,
}
import dream_agent/identity.{DefinitionVersion, RunId, RunVersion, SessionId}
import dream_agent/outcome.{
  type Driver, type Reason, type RunStatus, Automatic, Completed, Failed,
  Finished, HistoryDenied, OwnershipLost, Running, TextOutput,
}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_dns, namespace_url, nil}
import gleam/list.{map}
import gleam/option.{None, Some}
import gleam/time/timestamp.{from_unix_seconds}
import snippets/read_goal_history.{read_goal_history}

pub fn tests() -> TestSuite {
  describe("Goal histories", [
    it("retain separate executions and shared evidence for a goal", fn() {
      // Arrange
      let goal = GoalRef(max)
      let pending = Run(..automatic(), goal: Some(goal))
      let receipt = EvidenceRef(namespace_url)
      let refund = RequirementResult(RequirementRef(nil), Achieved, [receipt])
      let email =
        RequirementResult(RequirementRef(max), Unmet, [
          EvidenceRef(namespace_dns),
        ])
      let first =
        Run(
          ..changed(pending, finished()),
          assessment: Assessment(PartiallyAchieved, [refund, email], [receipt]),
        )
      let second =
        Run(
          ..initial(Automatic, Finished(Failed(OwnershipLost))),
          id: RunId(max),
          session_id: SessionId(nil),
          goal: Some(goal),
          assessment: Assessment(Achieved, [refund], [receipt]),
        )
      let judgment =
        Judgment(
          nil,
          namespace_dns,
          from_unix_seconds(1),
          ContentRef("studio", max),
          [first.id],
        )
      let later =
        Judgment(
          max,
          namespace_url,
          from_unix_seconds(2),
          ContentRef("studio", nil),
          [first.id, second.id],
        )
      let entries = [
        Entry(pending, nil, None),
        Entry(first, nil, Some(judgment)),
        Entry(second, max, Some(later)),
      ]
      let reader = Reader(fn(_, person) { history_for(person, entries) })
      // Act
      let actual = read_goal_history(SharedHistory(goal), reader, caller())
      // Assert
      actual
      |> should
      |> be_equal(Ok(entries))
      |> or_fail_with("Keep each execution, version, requirement and basis")
    }),
    it("reject a different run even when the goal is shared", fn() {
      // Arrange
      let goal = GoalRef(nil)
      let run = Run(..automatic(), goal: Some(goal))
      let reader = Reader(fn(_, _) { Ok([Entry(run, nil, None)]) })
      // Act
      let actual =
        read_goal_history(RunHistory(goal, RunId(max)), reader, caller())
      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem_without_run(HistoryDenied("Goal history mismatch"))),
      )
      |> or_fail_with("Preserve the requested run scope")
    }),
    it(
      "check the goal, organization, basis and contribution before returning any rows",
      fn() {
        // Arrange
        let goal = GoalRef(nil)
        let run = Run(..automatic(), goal: Some(goal))
        let valid = Entry(run, nil, None)
        let assessed = Run(..run, assessment: Assessment(Unknown, [], []))
        let foreign =
          Judgment(nil, nil, from_unix_seconds(1), ContentRef("other", max), [
            run.id,
          ])
        let unrelated =
          Judgment(..foreign, basis: ContentRef("studio", max), contributors: [
            RunId(max),
          ])
        let rows = [
          Entry(Run(..run, organization: "other"), nil, None),
          Entry(Run(..run, goal: None), nil, None),
          Entry(assessed, nil, None),
          Entry(assessed, nil, Some(foreign)),
          Entry(assessed, nil, Some(unrelated)),
        ]
        let failure =
          Error(problem_without_run(HistoryDenied("Goal history mismatch")))
        // Act
        let actual =
          map(rows, fn(row) {
            read_goal_history(
              RunHistory(goal, run.id),
              Reader(fn(_, _) { Ok([valid, row]) }),
              caller(),
            )
          })
        // Assert
        actual
        |> should
        |> be_equal(map(rows, fn(_) { failure }))
        |> or_fail_with("Fail closed without returning the first permitted row")
      },
    ),
    it("propagate a current goal history refusal", fn() {
      // Arrange
      let person = Principal("other", "studio", [])
      let reader = Reader(fn(_, principal) { history_for(principal, []) })
      // Act
      let actual =
        read_goal_history(SharedHistory(GoalRef(max)), reader, person)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem_without_run(HistoryDenied("Revoked"))))
      |> or_fail_with("Do not reuse earlier access")
    }),
  ])
}

fn caller() -> Principal {
  Principal("lee", "studio", ["reader"])
}

fn pin() -> Pin {
  Pin(create_agent_ref(nil), DefinitionVersion("one"))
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

fn automatic() -> Run {
  initial(Automatic, Running)
}

fn changed(current: Run, status: RunStatus) -> Run {
  Run(..current, version: RunVersion(namespace_url), status:)
}

fn finished() -> RunStatus {
  Finished(Completed(TextOutput("done")))
}

fn problem_without_run(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, reason))
}

fn history_for(person, entries) {
  case person == caller() {
    True -> Ok(entries)
    False -> Error(problem_without_run(HistoryDenied("Revoked")))
  }
}
