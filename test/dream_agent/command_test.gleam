//// Exercise managed commands with an independently supplied transactional adapter.

import dream_access.{type Principal, Principal, create_agent_ref}
import dream_agent/action.{ActionRef}
import dream_agent/agent.{
  type AgentBinding, add_tool, agent, create_binding, model,
}
import dream_agent/config.{
  type Pin, Codec, Definition, Pin, add_agent, add_provider, create_config,
  validate_config,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{
  type ActionBinding, type ReturnWhen, type Run, type RunRequest, type RunStore,
  type Submission, ActionBinding, ExistingSession, NewSession, OnFinish,
  OnPauseOrFinish, PerSourceOrder, Run, RunStore, SharedOrder, StartCommand,
  Submission, add_action, add_parts, create_request, create_run, run_next_step,
  set_goal, set_input, set_session, set_session_order,
}
import dream_agent/goal.{
  Achieved, Assessment, EvidenceRef, GoalRef, NotAssessed, PartiallyAchieved,
  RequirementRef, RequirementResult, Unknown, Unmet,
}
import dream_agent/identity.{
  type RunId, DefinitionVersion, RunId, RunVersion, SessionId,
}
import dream_agent/limit.{
  CountUnfinished, HelperBudget, RequestCap, ResolvedControls, Shape,
  create_budget, create_limits, set_max_turns,
}
import dream_agent/message.{UserText}
import dream_agent/outcome.{
  type Driver, type Reason, type RunStatus, Automatic, BudgetNotSet, Cancelled,
  Completed, Failed, Finished, HistoryDenied, Manual, OwnershipLost,
  ProviderTurn, Ready, RunChanged, RunFinished, RunNotFound, Running, TextOutput,
  ToolBindingMismatch, UnknownAgent, Waiting,
}
import dream_agent/provider.{Model, ModelOptions}
import dream_agent/tool.{get_definition, set_strict_input}
import dream_errors.{type Error}
import dream_uuid.{max, namespace_dns, namespace_oid, namespace_url, nil}
import gleam/dynamic/decode
import gleam/json.{string}
import gleam/option.{type Option, None, Some}
import gleam/result
import snippets/adapter.{adapter}
import snippets/automatic_run.{automatic_run}
import snippets/bound_request.{bound_request}
import snippets/calculator.{calculator}
import snippets/echo_tool.{echo_tool}
import snippets/manual_run.{manual_run}
import snippets/observe_run.{observe_run}
import snippets/pause_run.{pause_run}
import snippets/read_assessment.{read_assessment}
import snippets/read_run.{read_run}
import snippets/ready_request.{ready_request}
import snippets/registered.{text_definition}

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}

pub fn tests() -> TestSuite {
  describe("Managed run commands", [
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
        |> result.map(option.map(_, read_assessment))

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
        |> result.map(option.map(_, read_assessment))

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
        |> result.map(option.map(_, read_assessment))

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
          |> result.map(option.map(_, read_assessment))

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
          |> result.map(option.map(_, read_assessment))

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
        |> result.map(option.map(_, read_assessment))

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
        Shape(3, 20, 10, CountUnfinished),
        create_budget(RequestCap(4)),
        [
          HelperBudget(max, create_budget(RequestCap(3))),
        ],
      ),
      None,
      [],
      [],
      None,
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
        Shape(3, 20, 10, CountUnfinished),
        create_budget(RequestCap(4)),
        [
          HelperBudget(max, create_budget(RequestCap(3))),
        ],
      ),
      Some(GoalRef(max)),
      actions(),
      [UserText("first"), UserText("second"), UserText("last")],
      Some(string("private")),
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
