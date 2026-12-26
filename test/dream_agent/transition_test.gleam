import dream_access.{create_agent_ref}
import dream_agent/access.{create_tool_ref}
import dream_agent/action.{ActionRef, ActionRevision, AttemptId}
import dream_agent/config.{Pin}
import dream_agent/goal.{EvidenceRef}
import dream_agent/identity.{DecisionId, DefinitionVersion, RunId, SessionId}
import dream_agent/replay.{
  AccessDenied, Authorized, Available, Confirmed, Effect, PendingEffect,
  RequireDefinition, UseReceipt, Withhold, WorkflowInvocation, build_replay,
}
import dream_agent/transition.{
  Ambiguous, AwaitDecision, Child, CodecRef, Compatible, Completed, DifferentRun,
  History, InFlight, Incompatible, Invocation, Join, Mapping, Missing, Named,
  NeedsResolution, Pending, Rejected, Timer, Unresolved, Write, WrongScope,
}
import dream_agent/workflow.{StepKey}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_oid, namespace_url, nil}
import gleam/time/timestamp.{from_unix_seconds}
import snippets/workflow_mapping.{check_transition}

pub fn tests() -> TestSuite {
  describe("Check a paused workflow migration", [
    it(
      "reuse a migrated receipt only with current access to the original binding",
      fn() {
        // Arrange
        let original = old_pin()
        let target = new_pin()
        let before =
          WorkflowInvocation(
            original.agent,
            original.version,
            key(original).key,
          )
        let after =
          WorkflowInvocation(target.agent, target.version, key(target).key)
        let assert Write(_, effect) = first(original).operation
        let entry =
          PendingEffect(
            effect,
            Confirmed(effect, EvidenceRef(namespace_url), Available("receipt")),
          )
        // Act
        let actual = #(
          check_transition(old(), next(), links()),
          build_replay(entry, before, Authorized(before)),
          build_replay(entry, before, AccessDenied),
          build_replay(entry, before, Authorized(after)),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Compatible,
          UseReceipt(effect, EvidenceRef(namespace_url), "receipt"),
          Withhold,
          RequireDefinition,
        ))
        |> or_fail_with(
          "Expected only the authorized source to restore the existing receipt",
        )
      },
    ),
    it(
      "reject inserting a review into the ordered prerequisites of a scheduled join",
      fn() {
        // Arrange
        let pin = new_pin()
        let review =
          Invocation(
            ..joined(pin),
            step: StepKey("red", RunId(nil), pin, "review"),
            operation: AwaitDecision(DecisionId(max)),
          )
        let rerouted = Invocation(..joined(pin), dependencies: [review.step])
        let target =
          History("red", RunId(nil), pin, [first(pin), review, rerouted])
        let extra =
          History("red", RunId(nil), pin, [first(pin), review, joined(pin)])
        // Act
        let actual = #(
          check_transition(old(), target, links()),
          check_transition(old(), extra, links()),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Rejected(join_key(old_pin()), Incompatible),
          Rejected(review.step, Missing),
        ))
        |> or_fail_with(
          "Expected an inserted review to have no inherited history",
        )
      },
    ),
    it(
      "reject a new decision in place of the outstanding review after a route change",
      fn() {
        // Arrange
        let source =
          Invocation(
            ..joined(old_pin()),
            operation: AwaitDecision(DecisionId(nil)),
          )
        let target =
          Invocation(
            ..joined(new_pin()),
            operation: AwaitDecision(DecisionId(max)),
          )
        let before =
          History("red", RunId(nil), old_pin(), [first(old_pin()), source])
        let after =
          History("red", RunId(nil), new_pin(), [first(new_pin()), target])
        // Act
        let actual = check_transition(before, after, links())
        // Assert
        actual
        |> should
        |> be_equal(Rejected(source.step, Incompatible))
        |> or_fail_with(
          "Expected the original pending decision identity to survive migration",
        )
      },
    ),
    it("reject a join which reverses the original dependencies", fn() {
      // Arrange
      let source =
        pair_history(old_pin(), [key(old_pin()), other_key(old_pin())])
      let target =
        pair_history(new_pin(), [other_key(new_pin()), key(new_pin())])
      let mapping = [
        Mapping(other_key(old_pin()), other_key(new_pin())),
        ..links()
      ]
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(join_key(old_pin()), Incompatible))
      |> or_fail_with("Expected ordered join dependencies")
    }),
    it("preserve facts and join order through a rename", fn() {
      // Arrange
      let source = old()
      let target = next()
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Compatible)
      |> or_fail_with(
        "Expected to preserve facts and join order through a rename",
      )
    }),
    it("refuse another run", fn() {
      // Arrange
      let source = old()
      let target = History(..next(), run: RunId(max))
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(DifferentRun)
      |> or_fail_with("Expected to refuse another run")
    }),
    it("refuse another tenant", fn() {
      // Arrange
      let source = old()
      let target = History(..next(), organization: "blue")
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(DifferentRun)
      |> or_fail_with("Expected to refuse another tenant")
    }),
    it("identify a foreign pin", fn() {
      // Arrange
      let source = old()
      let target = History(..next(), steps: [first(old_pin())])
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(old_pin()), WrongScope))
      |> or_fail_with("Expected to identify a foreign pin")
    }),
    it("identify duplicate journal keys", fn() {
      // Arrange
      let source = History(..old(), steps: [first(old_pin()), first(old_pin())])
      let target = next()
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(old_pin()), Ambiguous))
      |> or_fail_with("Expected to identify duplicate journal keys")
    }),
    it("refuse a repeated source", fn() {
      // Arrange
      let source = old()
      let target = next()
      let mapping = [pair(), pair()]
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(old_pin()), Ambiguous))
      |> or_fail_with("Expected to refuse a repeated source")
    }),
    it("refuse a repeated destination", fn() {
      // Arrange
      let source = old()
      let target = next()
      let mapping = [pair(), Mapping(join_key(old_pin()), key(new_pin()))]
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(new_pin()), Ambiguous))
      |> or_fail_with("Expected to refuse a repeated destination")
    }),
    it("report an unknown target", fn() {
      // Arrange
      let source = old()
      let target = History(..next(), steps: [])
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(new_pin()), Missing))
      |> or_fail_with("Expected to report an unknown target")
    }),
    it("report an unknown source", fn() {
      // Arrange
      let source = History(..old(), steps: [])
      let target = next()
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(old_pin()), Missing))
      |> or_fail_with("Expected to report an unknown source")
    }),
    it("report a missing join mapping", fn() {
      // Arrange
      let source = old()
      let target = next()
      let mapping = [pair()]
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(join_key(old_pin()), Missing))
      |> or_fail_with("Expected to report a missing join mapping")
    }),
    it("refuse an orphan carryover", fn() {
      // Arrange
      let source = History(..old(), steps: [first(old_pin())])
      let target = next()
      let mapping = [pair()]
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(join_key(new_pin()), Missing))
      |> or_fail_with("Expected to refuse an orphan carryover")
    }),
    it("refuse an unmapped dependency", fn() {
      // Arrange
      let source = History(..old(), steps: [joined(old_pin())])
      let target = next()
      let mapping = [Mapping(join_key(old_pin()), join_key(new_pin()))]
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(old_pin()), Missing))
      |> or_fail_with("Expected to refuse an unmapped dependency")
    }),
    it("reject a lost join input", fn() {
      // Arrange
      let source = old()
      let target =
        History(..next(), steps: [
          first(new_pin()),
          Invocation(..joined(new_pin()), dependencies: []),
        ])
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(join_key(old_pin()), Incompatible))
      |> or_fail_with("Expected to reject a lost join input")
    }),
    it("refuse a changed input codec", fn() {
      // Arrange
      let source = old()
      let target =
        proposed(Invocation(..first(new_pin()), input: CodecRef(max)))
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(old_pin()), Incompatible))
      |> or_fail_with("Expected to refuse a changed input codec")
    }),
    it("refuse a changed output codec", fn() {
      // Arrange
      let source = old()
      let target =
        proposed(Invocation(..first(new_pin()), output: CodecRef(nil)))
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(old_pin()), Incompatible))
      |> or_fail_with("Expected to refuse a changed output codec")
    }),
    it("refuse a changed receipt", fn() {
      // Arrange
      let source = old()
      let target =
        proposed(
          Invocation(..first(new_pin()), progress: Completed(SessionId(max), 1)),
        )
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(old_pin()), Incompatible))
      |> or_fail_with("Expected to refuse a changed receipt")
    }),
    it("refuse a new attempt", fn() {
      // Arrange
      let source = old()
      let target =
        proposed(
          Invocation(..first(new_pin()), progress: InFlight(AttemptId(nil))),
        )
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(old_pin()), Incompatible))
      |> or_fail_with("Expected to refuse a new attempt")
    }),
    it("refuse a different revision", fn() {
      // Arrange
      let source = old()
      let target =
        proposed(Invocation(..first(new_pin()), operation: write(max)))
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(old_pin()), Incompatible))
      |> or_fail_with("Expected to refuse a different revision")
    }),
    it("refuse a new handler", fn() {
      // Arrange
      let source = old()
      let target =
        proposed(Invocation(..first(new_pin()), operation: Named(max)))
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(old_pin()), Incompatible))
      |> or_fail_with("Expected to refuse a new handler")
    }),
    it("reject a changed child version", fn() {
      // Arrange
      let source =
        recorded(
          Invocation(
            ..first(old_pin()),
            operation: Child(old_pin()),
            progress: Pending,
          ),
        )
      let target =
        proposed(
          Invocation(
            ..first(new_pin()),
            operation: Child(new_pin()),
            progress: Pending,
          ),
        )
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(old_pin()), Incompatible))
      |> or_fail_with("Expected to reject a changed child version")
    }),
    it("reject a different wait", fn() {
      // Arrange
      let source =
        recorded(
          Invocation(
            ..first(old_pin()),
            operation: AwaitDecision(DecisionId(max)),
            progress: Pending,
          ),
        )
      let target =
        proposed(
          Invocation(
            ..first(new_pin()),
            operation: AwaitDecision(DecisionId(nil)),
            progress: Pending,
          ),
        )
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(old_pin()), Incompatible))
      |> or_fail_with("Expected to reject a different wait")
    }),
    it("reject a shifted timer", fn() {
      // Arrange
      let source =
        recorded(
          Invocation(
            ..first(old_pin()),
            operation: Timer(max, from_unix_seconds(1)),
            progress: Pending,
          ),
        )
      let target =
        proposed(
          Invocation(
            ..first(new_pin()),
            operation: Timer(max, from_unix_seconds(2)),
            progress: Pending,
          ),
        )
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(old_pin()), Incompatible))
      |> or_fail_with("Expected to reject a shifted timer")
    }),
    it("retain the original in-flight attempt", fn() {
      // Arrange
      let source =
        recorded(
          Invocation(..first(old_pin()), progress: InFlight(AttemptId(nil))),
        )
      let target =
        proposed(
          Invocation(..first(new_pin()), progress: InFlight(AttemptId(nil))),
        )
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Compatible)
      |> or_fail_with("Expected to retain the original in-flight attempt")
    }),
    it("refuse a new in-flight attempt", fn() {
      // Arrange
      let source =
        recorded(
          Invocation(..first(old_pin()), progress: InFlight(AttemptId(nil))),
        )
      let target =
        proposed(
          Invocation(..first(new_pin()), progress: InFlight(AttemptId(max))),
        )
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(old_pin()), Incompatible))
      |> or_fail_with("Expected to refuse a new in-flight attempt")
    }),
    it("require resolution of an uncertain effect", fn() {
      // Arrange
      let source =
        recorded(Invocation(..first(old_pin()), progress: Unresolved))
      let target =
        proposed(Invocation(..first(new_pin()), progress: Unresolved))
      let mapping = links()
      // Act
      let actual = check_transition(source, target, mapping)
      // Assert
      actual
      |> should
      |> be_equal(Rejected(key(old_pin()), NeedsResolution))
      |> or_fail_with("Expected to require resolution of an uncertain effect")
    }),
  ])
}

fn old_pin() {
  Pin(create_agent_ref(namespace_oid), DefinitionVersion("old"))
}

fn new_pin() {
  Pin(create_agent_ref(namespace_oid), DefinitionVersion("new"))
}

fn key(pin) {
  StepKey("red", RunId(nil), pin, case pin == old_pin() {
    True -> "before"
    False -> "after"
  })
}

fn join_key(pin) {
  StepKey("red", RunId(nil), pin, "join")
}

fn write(id) {
  Write(
    create_tool_ref(namespace_url),
    Effect(ActionRef(max), ActionRevision(id)),
  )
}

fn first(pin) {
  Invocation(
    key(pin),
    CodecRef(nil),
    CodecRef(max),
    write(nil),
    Completed(SessionId(nil), 1),
    [],
  )
}

fn joined(pin) {
  Invocation(join_key(pin), CodecRef(max), CodecRef(max), Join(max), Pending, [
    key(pin),
  ])
}

fn pair() {
  Mapping(key(old_pin()), key(new_pin()))
}

fn links() {
  [pair(), Mapping(join_key(old_pin()), join_key(new_pin()))]
}

fn recorded(item) {
  History("red", RunId(nil), old_pin(), [item, joined(old_pin())])
}

fn proposed(item) {
  History("red", RunId(nil), new_pin(), [joined(new_pin()), item])
}

fn old() {
  recorded(first(old_pin()))
}

fn next() {
  proposed(first(new_pin()))
}

fn other_key(pin) {
  StepKey("red", RunId(nil), pin, "timer")
}

fn pair_history(pin, dependencies) {
  let timer =
    Invocation(
      ..first(pin),
      step: other_key(pin),
      operation: Timer(max, from_unix_seconds(1)),
      progress: Pending,
    )
  History("red", RunId(nil), pin, [
    first(pin),
    timer,
    Invocation(..joined(pin), dependencies:),
  ])
}
