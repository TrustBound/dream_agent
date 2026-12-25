import dream_access.{type Principal, Allow, Deny, Principal}
import dream_agent/access.{create_tool_ref}
import dream_agent/action.{ActionRef, ActionRevision}
import dream_agent/authorization.{type ToolDecision, ToolDecision}
import dream_agent/decision.{
  type ApprovalReceipt, type ApprovalRequest, type ArgumentPattern,
  type AssignmentReceipt, type Decision, type DecisionStore, type Reassignment,
  type StandingRule, type StandingRuleId, ApprovalReceipt, ApprovalRequest,
  ApprovalWriter, ArgumentPattern, AssignmentReceipt, AssignmentWriter, Decision,
  DecisionStore, DecisionVersion, Person, Reassignment, ReviewedAction,
  StandingCheck, StandingRule, StandingRuleId, ThisRun, WholeOrganization,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/hook.{type ToolRequest, ToolRequest}
import dream_agent/identity.{type DecisionId, DecisionId}
import dream_agent/outcome.{DecisionChanged, DecisionNotFound}
import dream_agent/tool.{Effectful}
import dream_agent/tool_test.{original_call}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_dns, namespace_url, nil}
import gleam/json.{type Json, string, to_string}
import gleam/option.{type Option, None, Some}
import snippets/approval.{approve_once, approve_run}
import snippets/reassignment.{transfer}
import snippets/reviewed_decision.{recipient, review}
import snippets/standing_match.{check_grant}

type Lookup =
  Result(Option(Decision(String)), Error(AgentError))

type Saved =
  Result(AssignmentReceipt, Error(AgentError))

type Commit =
  Result(ApprovalReceipt, Error(AgentError))

type Candidate =
  Result(Option(StandingRule), Error(AgentError))

type Facts {
  Facts(candidate: Candidate, current: Result(Bool, Error(AgentError)))
}

pub fn tests() -> TestSuite {
  describe("Reviewed decision snapshots", [
    it("commit the reviewed action and explicit run scope", fn() {
      // Arrange
      let result = Ok(receipt())

      // Act
      let actual =
        approve_run(
          snapshot(),
          ApprovalWriter(result, commit_approval),
          caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(receipt()))
      |> or_fail_with(
        "Expected to commit the reviewed action and explicit run scope",
      )
    }),
    it("omit a grant when the caller omits the scope", fn() {
      // Arrange
      let saved = receipt()
      let once =
        ApprovalReceipt(
          ApprovalRequest(..saved.request, scope: None),
          max,
          None,
        )

      // Act
      let actual =
        approve_once(
          snapshot(),
          ApprovalWriter(Ok(once), commit_once),
          caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(once))
      |> or_fail_with(
        "Expected to omit a grant when the caller omits the scope",
      )
    }),
    it("reject a wider committed grant", fn() {
      // Arrange
      let result =
        Ok(ApprovalReceipt(..receipt(), granted: Some(WholeOrganization)))

      // Act
      let actual =
        approve_run(
          snapshot(),
          ApprovalWriter(result, commit_approval),
          caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(stale()))
      |> or_fail_with("Expected to reject a wider committed grant")
    }),
    it("reject a substituted grantor", fn() {
      // Arrange
      let result =
        Ok(
          ApprovalReceipt(
            ..receipt(),
            request: ApprovalRequest(..receipt().request, actor: "other"),
          ),
        )

      // Act
      let actual =
        approve_run(
          snapshot(),
          ApprovalWriter(result, commit_approval),
          caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(stale()))
      |> or_fail_with("Expected to reject a substituted grantor")
    }),
    it("preserve the store refusal", fn() {
      // Arrange
      let result = Error(denied())

      // Act
      let actual =
        approve_run(
          snapshot(),
          ApprovalWriter(result, commit_approval),
          caller(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(denied()))
      |> or_fail_with("Expected to preserve the store refusal")
    }),
    it("reject foreign organizations", fn() {
      // Arrange
      let view = Decision(..snapshot(), organization: "blue")
      let result = Error(denied())

      // Act
      let actual =
        approve_run(view, ApprovalWriter(result, commit_approval), caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(stale()))
      |> or_fail_with("Expected to reject foreign organizations")
    }),
    it("reject standing grants without actions", fn() {
      // Arrange
      let view = Decision(..snapshot(), action: None)
      let result = Error(denied())

      // Act
      let actual =
        approve_run(view, ApprovalWriter(result, commit_approval), caller())

      // Assert
      actual
      |> should
      |> be_equal(Error(stale()))
      |> or_fail_with("Expected to reject standing grants without actions")
    }),
    it("match the authorized effective arguments", fn() {
      // Arrange
      let current = proposal("paid")
      let check =
        StandingCheck(
          Facts(Ok(Some(rule())), Ok(True)),
          load_rule,
          authorized,
          matches,
        )

      // Act
      let actual = check_grant(current, StandingRuleId(max), check)

      // Assert
      actual
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with("Expected to match the authorized effective arguments")
    }),
    it("exclude changed arguments", fn() {
      // Arrange
      let current = proposal("other")
      let check =
        StandingCheck(
          Facts(Ok(Some(rule())), Ok(True)),
          load_rule,
          authorized,
          matches,
        )

      // Act
      let actual = check_grant(current, StandingRuleId(max), check)

      // Assert
      actual
      |> should
      |> be_equal(Ok(False))
      |> or_fail_with("Expected to exclude changed arguments")
    }),
    it("respect a current denial before lookup", fn() {
      // Arrange
      let current =
        ToolDecision(..proposal("paid"), result: Ok(Deny("blocked")))
      let check =
        StandingCheck(
          Facts(Error(denied()), Ok(True)),
          load_rule,
          authorized,
          matches,
        )

      // Act
      let actual = check_grant(current, StandingRuleId(max), check)

      // Assert
      actual
      |> should
      |> be_equal(Ok(False))
      |> or_fail_with("Expected to respect a current denial before lookup")
    }),
    it("preserve a current policy error", fn() {
      // Arrange
      let current = ToolDecision(..proposal("paid"), result: Error(stale()))
      let check =
        StandingCheck(
          Facts(Error(denied()), Ok(True)),
          load_rule,
          authorized,
          matches,
        )

      // Act
      let actual = check_grant(current, StandingRuleId(max), check)

      // Assert
      actual
      |> should
      |> be_equal(Error(stale()))
      |> or_fail_with("Expected to preserve a current policy error")
    }),
    it("exclude revoked grants", fn() {
      // Arrange
      let current = proposal("paid")
      let check =
        StandingCheck(Facts(Ok(None), Ok(True)), load_rule, authorized, matches)

      // Act
      let actual = check_grant(current, StandingRuleId(max), check)

      // Assert
      actual
      |> should
      |> be_equal(Ok(False))
      |> or_fail_with("Expected to exclude revoked grants")
    }),
    it("exclude substituted grants", fn() {
      // Arrange
      let current = proposal("paid")
      let check =
        StandingCheck(
          Facts(
            Ok(Some(StandingRule(..rule(), id: StandingRuleId(nil)))),
            Ok(True),
          ),
          load_rule,
          authorized,
          matches,
        )

      // Act
      let actual = check_grant(current, StandingRuleId(max), check)

      // Assert
      actual
      |> should
      |> be_equal(Ok(False))
      |> or_fail_with("Expected to exclude substituted grants")
    }),
    it("exclude other tools", fn() {
      // Arrange
      let current = proposal("paid")
      let check =
        StandingCheck(
          Facts(
            Ok(Some(StandingRule(..rule(), tool: create_tool_ref(max)))),
            Ok(True),
          ),
          load_rule,
          authorized,
          matches,
        )

      // Act
      let actual = check_grant(current, StandingRuleId(max), check)

      // Assert
      actual
      |> should
      |> be_equal(Ok(False))
      |> or_fail_with("Expected to exclude other tools")
    }),
    it("check current grantor authority", fn() {
      // Arrange
      let current = proposal("paid")
      let check =
        StandingCheck(
          Facts(Ok(Some(rule())), Ok(False)),
          load_rule,
          authorized,
          matches,
        )

      // Act
      let actual = check_grant(current, StandingRuleId(max), check)

      // Assert
      actual
      |> should
      |> be_equal(Ok(False))
      |> or_fail_with("Expected to check current grantor authority")
    }),
    it("preserve storage errors", fn() {
      // Arrange
      let current = proposal("paid")
      let check =
        StandingCheck(
          Facts(Error(denied()), Ok(True)),
          load_rule,
          authorized,
          matches,
        )

      // Act
      let actual = check_grant(current, StandingRuleId(max), check)

      // Assert
      actual
      |> should
      |> be_equal(Error(denied()))
      |> or_fail_with("Expected to preserve storage errors")
    }),
    it("preserve grantor verification errors", fn() {
      // Arrange
      let current = proposal("paid")
      let check =
        StandingCheck(
          Facts(Ok(Some(rule())), Error(denied())),
          load_rule,
          authorized,
          matches,
        )

      // Act
      let actual = check_grant(current, StandingRuleId(max), check)

      // Assert
      actual
      |> should
      |> be_equal(Error(denied()))
      |> or_fail_with("Expected to preserve grantor verification errors")
    }),
    it("preserve the displayed version, action and authorized details", fn() {
      // Arrange
      let view = snapshot()

      // Act
      let actual = review(view.id, store(Ok(Some(view))), caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(view)))
      |> or_fail_with("Expected the displayed version and exact action")
    }),
    it("retain a person identifier independently of display names", fn() {
      // Act
      let actual = recipient("user-88")

      // Assert
      actual
      |> should
      |> be_equal(Person("user-88"))
      |> or_fail_with("Expected a typed assignment target")
    }),
    it("return no decision for an ordinary miss", fn() {
      // Act
      let actual = review(DecisionId(nil), store(Ok(None)), caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(None))
      |> or_fail_with("Expected an empty authorized lookup")
    }),
    it("keep a refusal from the scoped store", fn() {
      // Arrange
      let viewer = Principal("other", "red", [])
      let denied =
        agent_error_to_dream_error(AgentError(None, None, DecisionNotFound))

      // Act
      let actual = review(DecisionId(nil), store(Ok(Some(snapshot()))), viewer)

      // Assert
      actual
      |> should
      |> be_equal(Error(denied))
      |> or_fail_with("Expected the reader to see the authenticated caller")
    }),
    it("reject an adapter result belonging to another decision", fn() {
      // Arrange
      let wrong = Decision(..snapshot(), id: DecisionId(max))

      // Act
      let actual = review(DecisionId(nil), store(Ok(Some(wrong))), caller())

      // Assert
      actual
      |> should
      |> be_equal(changed())
      |> or_fail_with("Expected the mismatched decision to stay private")
    }),
    it("reject an adapter result from another organization", fn() {
      // Arrange
      let foreign = Decision(..snapshot(), organization: "blue")

      // Act
      let actual = review(DecisionId(nil), store(Ok(Some(foreign))), caller())

      // Assert
      actual
      |> should
      |> be_equal(changed())
      |> or_fail_with("Expected the foreign decision to stay private")
    }),
    it("return the new version after an exact transfer", fn() {
      // Arrange
      let saved = Ok(AssignmentReceipt(request(), DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(Ok(DecisionVersion(max)))
      |> or_fail_with(
        "Expected the writer to return the new version after an exact transfer",
      )
    }),
    it("reject a foreign organization before saving", fn() {
      // Arrange
      let saved = Ok(AssignmentReceipt(request(), DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(
          Decision(..snapshot(), organization: "other"),
          writer,
          caller(),
          recipient("user-99"),
          "on leave",
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject a foreign organization before saving",
      )
    }),
    it("preserve the refusal when authority is lost", fn() {
      // Arrange
      let refusal =
        agent_error_to_dream_error(AgentError(None, None, DecisionNotFound))
      let saved = Error(refusal)
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(Error(refusal))
      |> or_fail_with(
        "Expected the writer to preserve the refusal when authority is lost",
      )
    }),
    it("reject an unchanged effective version", fn() {
      // Arrange
      let saved =
        Ok(AssignmentReceipt(request(), DecisionVersion(namespace_dns)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject an unchanged effective version",
      )
    }),
    it("reject a receipt with a different organization", fn() {
      // Arrange
      let wrong = Reassignment(..request(), organization: "other")
      let saved = Ok(AssignmentReceipt(wrong, DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject a receipt with a different organization",
      )
    }),
    it("reject a receipt with a different decision", fn() {
      // Arrange
      let wrong = Reassignment(..request(), decision: DecisionId(max))
      let saved = Ok(AssignmentReceipt(wrong, DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject a receipt with a different decision",
      )
    }),
    it("reject a receipt with a different reviewed version", fn() {
      // Arrange
      let wrong = Reassignment(..request(), reviewed: DecisionVersion(nil))
      let saved = Ok(AssignmentReceipt(wrong, DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject a receipt with a different reviewed version",
      )
    }),
    it("reject a receipt with a different action revision", fn() {
      // Arrange
      let wrong =
        Reassignment(
          ..request(),
          action: Some(ReviewedAction(ActionRef(max), ActionRevision(nil))),
        )
      let saved = Ok(AssignmentReceipt(wrong, DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject a receipt with a different action revision",
      )
    }),
    it("reject a receipt with a different original assignee", fn() {
      // Arrange
      let wrong = Reassignment(..request(), previous: None)
      let saved = Ok(AssignmentReceipt(wrong, DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject a receipt with a different original assignee",
      )
    }),
    it("reject a receipt with a different actor", fn() {
      // Arrange
      let wrong = Reassignment(..request(), actor: "other")
      let saved = Ok(AssignmentReceipt(wrong, DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject a receipt with a different actor",
      )
    }),
    it("reject a receipt with a different recipient", fn() {
      // Arrange
      let wrong = Reassignment(..request(), recipient: Person("other"))
      let saved = Ok(AssignmentReceipt(wrong, DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject a receipt with a different recipient",
      )
    }),
  ])
}

fn snapshot() -> Decision(String) {
  Decision(
    DecisionId(nil),
    DecisionVersion(namespace_dns),
    "red",
    Some(Person("user-88")),
    Some(ReviewedAction(ActionRef(max), ActionRevision(namespace_url))),
    "proposed details",
  )
}

fn changed() -> Lookup {
  Error(agent_error_to_dream_error(AgentError(None, None, DecisionChanged)))
}

fn caller() -> Principal {
  Principal("user-88", "red", ["reviewer"])
}

fn store(result: Lookup) -> DecisionStore(Lookup, String) {
  DecisionStore(result, read)
}

fn read(result: Lookup, id: DecisionId, person: Principal) -> Lookup {
  case #(id, person) == #(DecisionId(nil), caller()) {
    True -> result
    False ->
      Error(
        agent_error_to_dream_error(AgentError(None, None, DecisionNotFound)),
      )
  }
}

fn request() -> Reassignment {
  Reassignment(
    "red",
    DecisionId(nil),
    DecisionVersion(namespace_dns),
    Some(ReviewedAction(ActionRef(max), ActionRevision(namespace_url))),
    Some(Person("user-88")),
    "user-88",
    Person("user-99"),
  )
}

fn save(
  result: Saved,
  actor: Principal,
  proposed: Reassignment,
  reason: String,
) -> Saved {
  case #(actor, proposed, reason) == #(caller(), request(), "on leave") {
    True -> result
    False ->
      Error(
        agent_error_to_dream_error(AgentError(None, None, DecisionNotFound)),
      )
  }
}

fn receipt() -> ApprovalReceipt {
  let view = snapshot()
  ApprovalReceipt(
    ApprovalRequest(
      Decision(
        view.id,
        view.version,
        view.organization,
        view.assigned_to,
        view.action,
        Nil,
      ),
      "user-88",
      Some(ThisRun),
    ),
    max,
    Some(ThisRun),
  )
}

fn denied() -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, DecisionNotFound))
}

fn stale() -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, DecisionChanged))
}

fn commit_approval(
  result: Commit,
  actor: Principal,
  request: ApprovalRequest,
) -> Commit {
  case #(actor, request) == #(caller(), receipt().request) {
    True -> result
    False -> Error(denied())
  }
}

fn commit_once(
  result: Commit,
  actor: Principal,
  request: ApprovalRequest,
) -> Commit {
  case
    #(actor, request)
    == #(caller(), ApprovalRequest(..receipt().request, scope: None))
  {
    True -> result
    False -> Error(denied())
  }
}

fn rule() -> StandingRule {
  StandingRule(
    StandingRuleId(max),
    create_tool_ref(nil),
    "user-88",
    ArgumentPattern(namespace_dns),
  )
}

fn proposal(value: String) -> ToolDecision {
  ToolDecision(
    ToolRequest(create_tool_ref(nil), original_call(), string(value)),
    Effectful,
    [],
    Ok(Allow),
  )
}

fn load_rule(
  facts: Facts,
  id: StandingRuleId,
  request: ToolRequest,
) -> Candidate {
  case #(id, request.call.run_id) == #(rule().id, original_call().run_id) {
    True -> facts.candidate
    False -> Error(denied())
  }
}

fn authorized(
  facts: Facts,
  grant: StandingRule,
  request: ToolRequest,
) -> Result(Bool, Error(AgentError)) {
  case #(grant.grantor, request.tool) == #("user-88", rule().tool) {
    True -> facts.current
    False -> Error(denied())
  }
}

fn matches(
  _facts: Facts,
  pattern: ArgumentPattern,
  arguments: Json,
) -> Result(Bool, Error(AgentError)) {
  Ok(
    #(pattern, to_string(arguments))
    == #(rule().pattern, to_string(string("paid"))),
  )
}
