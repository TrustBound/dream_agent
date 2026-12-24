//// Exercise permission modes through the same authorized tool proposals.

import dream_access.{
  type Approval, type AuditRecord, type Permission, type Rules, type Verdict,
  Action, Actor, Allow, Ask, AuditRecord, Deny, ForPerson, InvalidScope,
  Principal, add_approval, allow, anyone, ask, deny, permission, role, rules,
}
import dream_agent/access.{
  type Operation, CallTool, Dispatch, create_tool_binding, create_tool_ref,
}
import dream_agent/action.{type ActionRevision, ActionRevision}
import dream_agent/authorization.{
  type Classification, type ManagedAuthority, type ManagedResult,
  type ManagedStore, type ModelReview, type ToolDecision, AccessDenied,
  Classified, Cleared, Evaluated, Inactive, ManagedStore, ModeApplied, Refer,
  ReviewWithModel, ToolDecision, ToolPolicy, run_authorized,
}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/hook.{
  type BeforeTool, type ToolRequest, RequireApproval, RewriteCall,
}
import dream_agent/outcome.{OwnershipLost}
import dream_agent/permission.{
  type Mode, DenyInsteadOfAsking, ModelReviewed, PlanApproved, PlanDenied,
  PlanOnly, Standard,
}
import dream_agent/provider.{type Model, Model, ModelOptions}
import dream_agent/schema.{string_schema}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolFailure, type ToolOutput,
  AwaitingPlanApproval, PlanPresentation, Returned, ToolCall, run_tool,
  set_read_only, tool,
}
import dream_agent/tool_test.{original_call}
import dream_errors.{type Error, Conflict}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/json.{type Json, int, string}
import gleam/list.{append}
import gleam/option.{None, Some}
import snippets/authorize_input.{authorize_input}
import snippets/check_mode.{check_mode}
import snippets/classify_tool.{classify_tool}
import snippets/echo_tool.{echo_tool}
import snippets/plan_answer.{apply_plan_answer}
import snippets/plan_tool.{inspect_tool, plan_tool}

type Evidence =
  Subject(AuditRecord(Operation))

type Reply =
  Result(Classification, Error(AgentError))

type Source =
  #(Model, ToolRequest, Reply)

pub fn tests() -> TestSuite {
  describe("Tool permission modes", [
    it("switch to the mode selected in an approved plan", fn() {
      // Arrange
      let chosen = ModelReviewed(model())

      // Act
      let actual = apply_plan_answer(PlanApproved(chosen))

      // Assert
      actual
      |> should
      |> be_equal(#(chosen, None))
      |> or_fail_with("Use the selected mode for the next proposal")
    }),
    it("keep planning and return the person's message after denial", fn() {
      // Act
      let actual = apply_plan_answer(PlanDenied("Revise the delivery date"))

      // Assert
      actual
      |> should
      |> be_equal(#(PlanOnly, Some("Revise the delivery date")))
      |> or_fail_with("A refusal cannot switch the run to execution")
    }),
    it("retain the original allowance and evidence in standard mode", fn() {
      // Arrange
      let proposed = write(Allow)
      let expected =
        ToolDecision(
          ..proposed,
          checks: append(proposed.checks, [ModeApplied(Standard)]),
        )

      // Act
      let actual = check_mode(proposed, Standard)

      // Assert
      actual
      |> should
      |> be_equal(Evaluated(expected))
      |> or_fail_with("Keep the exact proposal and its checks")
    }),
    it("refuse an outstanding approval when asking is disabled", fn() {
      // Arrange
      let proposed = write(Ask(reviewer()))

      // Act
      let actual = evaluate(proposed, DenyInsteadOfAsking)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Deny("This operation requires approval and asking is disabled.")),
      )
      |> or_fail_with("Headless work must not open an approval")
    }),
    it("leave an allowed operation alone when asking is disabled", fn() {
      // Arrange
      let proposed = write(Allow)

      // Act
      let actual = evaluate(proposed, DenyInsteadOfAsking)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Allow))
      |> or_fail_with("An allowed proposal has no outstanding ask")
    }),
    it("refuse a write named present_plan during planning", fn() {
      // Arrange
      let proposed = write(Allow)

      // Act
      let actual = evaluate(proposed, PlanOnly)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Deny("Plan mode cannot run a write.")))
      |> or_fail_with("A display name grants no planning exception")
    }),
    it("refuse a write even when its rule would ask during planning", fn() {
      // Arrange
      let proposed = write(Ask(reviewer()))

      // Act
      let actual = evaluate(proposed, PlanOnly)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Deny("Plan mode cannot run a write.")))
      |> or_fail_with("Plan mode still disallows protected writes")
    }),
    it("allow a permitted read during planning", fn() {
      // Arrange
      let proposed = propose(echo_tool(), Allow, [], string("draft"))

      // Act
      let actual = evaluate(proposed, PlanOnly)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Allow))
      |> or_fail_with("A read can proceed to the usual dispatch checks")
    }),
    it("preserve the original denial during planning", fn() {
      // Arrange
      let proposed = write(Deny("rejected"))

      // Act
      let actual = evaluate(proposed, PlanOnly)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Deny("An explicit deny rule applies.")))
      |> or_fail_with("Keep the original refusal")
    }),
    it("keep a plan submission bound to the trusted reviewer", fn() {
      // Arrange
      let operation = plan_tool(reviewer())
      let proposed = propose(operation, Allow, [], string("draft"))
      let assert Ok(Allow) = evaluate(proposed, PlanOnly)

      // Act
      let actual =
        run_tool(operation, proposed.request.call, Nil, arguments: "\"draft\"")

      // Assert
      actual
      |> should
      |> be_equal(Ok(Returned(AwaitingPlanApproval("draft", reviewer()))))
      |> or_fail_with("The only result is a plan that requires review")
    }),
    it("keep the plan pause when marked read-only", fn() {
      // Arrange
      let operation = plan_tool(reviewer()) |> set_read_only

      // Act
      let actual = inspect_tool(operation)

      // Assert
      actual
      |> should
      |> be_equal(PlanPresentation)
      |> or_fail_with("Plan presentation must remain distinct from a read")
    }),
    it("refuse a plan submission when asking is disabled", fn() {
      // Arrange
      let proposed = propose(plan_tool(reviewer()), Allow, [], string("draft"))

      // Act
      let actual = evaluate(proposed, DenyInsteadOfAsking)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(Deny("This operation requires approval and asking is disabled.")),
      )
      |> or_fail_with("Plan submission itself requires review")
    }),
    it("return invalid input without consulting a classifier", fn() {
      // Arrange
      let proposed = propose(plan_tool(reviewer()), Allow, [], int(1))
      let assert Error(reason) = proposed.result

      // Act
      let actual = evaluate(proposed, ModelReviewed(model()))

      // Assert
      actual
      |> should
      |> be_equal(Error(reason))
      |> or_fail_with("Keep the original input error")
    }),
    it("keep a denial out of model review", fn() {
      // Arrange
      let proposed = write(Deny("refused"))

      // Act
      let actual = evaluate(proposed, ModelReviewed(model()))

      // Assert
      actual
      |> should
      |> be_equal(Ok(Deny("An explicit deny rule applies.")))
      |> or_fail_with("A model cannot clear a refusal")
    }),
    it("keep a required hook review out of model review", fn() {
      // Arrange
      let proposed =
        propose(operation(), Allow, [require_review], string("draft"))

      // Act
      let actual = evaluate(proposed, ModelReviewed(model()))

      // Assert
      actual
      |> should
      |> be_equal(Ok(Ask(reviewer())))
      |> or_fail_with("The hook's reviewer must remain in charge")
    }),
    it("classify the effective revision and preserve all evidence", fn() {
      // Arrange
      let proposed = propose(operation(), Allow, [rewrite], string("draft"))
      let ActionRevision(revision) = proposed.request.call.revision
      let assert True = revision == nil
      let review = pending(proposed)
      let expected =
        ToolDecision(
          ..proposed,
          checks: append(proposed.checks, [
            ModeApplied(ModelReviewed(model())),
            Classified(Cleared),
          ]),
        )

      // Act
      let actual =
        classify_tool(
          review,
          #(model(), proposed.request, Ok(Cleared)),
          classify,
        )

      // Assert
      actual
      |> should
      |> be_equal(expected)
      |> or_fail_with("Classify the exact rewritten proposal once")
    }),
    it("let model review add a requirement for a person", fn() {
      // Arrange
      let proposed = write(Allow)
      let review = pending(proposed)
      let referral = Refer(reviewer())

      // Act
      let actual =
        classify_tool(
          review,
          #(model(), proposed.request, Ok(referral)),
          classify,
        )

      // Assert
      actual
      |> should
      |> be_equal(
        ToolDecision(
          ..proposed,
          checks: append(proposed.checks, [
            ModeApplied(ModelReviewed(model())),
            Classified(referral),
          ]),
          result: Ok(Ask(reviewer())),
        ),
      )
      |> or_fail_with("An escalation must preserve the exact approval")
    }),
    it("stop on a classifier failure", fn() {
      // Arrange
      let proposed = write(Allow)
      let review = pending(proposed)
      let failure =
        Conflict("Owner changed", AgentError(None, None, OwnershipLost))

      // Act
      let actual =
        classify_tool(
          review,
          #(model(), proposed.request, Error(failure)),
          classify,
        ).result

      // Assert
      actual
      |> should
      |> be_equal(Error(failure))
      |> or_fail_with("Classification errors must not authorize a write")
    }),
    it("record a revocation at dispatch even after model clearance", fn() {
      // Arrange
      let proposed = write(Allow)
      let approved =
        classify_tool(
          pending(proposed),
          #(model(), proposed.request, Ok(Cleared)),
          classify,
        )
      let assert Ok(Allow) = approved.result
      let call = approved.request.call
      let action = Dispatch(call.action_ref, call.revision)
      let evidence = new_subject()
      let store = ManagedStore(evidence, revoked, record, forbidden)
      let expected =
        AuditRecord(
          call.actor,
          Action(action, "company", None),
          Deny("Revoked"),
          InvalidScope,
        )

      // Act
      let actual = dispatch(action, store, call)

      // Assert
      actual
      |> should
      |> be_equal(#(Ok(AccessDenied("Revoked")), expected))
      |> or_fail_with("Dispatch must record current authority before any write")
    }),
  ])
}

fn reviewer() -> Approval {
  ask(answered_by: role("editor"))
}

fn model() -> Model {
  Model("classifier", "review", ModelOptions([]))
}

fn write(verdict: Verdict) -> ToolDecision {
  propose(operation(), verdict, [], string("draft"))
}

fn operation() -> Tool(Nil) {
  tool(
    name: "present_plan",
    description: "Write a record",
    input: string_schema(),
    run: never_run,
  )
}

fn never_run(
  _: String,
  _: ToolCall,
  _: Nil,
) -> Result(ToolOutput, ToolFailure) {
  panic as "A mode check cannot run a handler"
}

fn propose(
  operation: Tool(services),
  verdict: Verdict,
  before: List(fn(ToolRequest, Verdict) -> BeforeTool),
  input: Json,
) -> ToolDecision {
  let binding = create_tool_binding(operation, reference: create_tool_ref(nil))
  let policy = ToolPolicy("company", None, load, revise, before)
  let actor = Actor(ForPerson(Principal("lee", "company", [])), [])
  authorize_input(
    binding,
    policy,
    verdict,
    ToolCall(..original_call(), actor:),
    input,
  )
}

fn load(
  request: ToolRequest,
  verdict: Verdict,
) -> Result(Rules(Operation), Error(AgentError)) {
  load_rules(permission(CallTool(request.tool)), verdict)
}

fn load_rules(
  entry: Permission(Operation),
  verdict: Verdict,
) -> Result(Rules(Operation), Error(AgentError)) {
  case verdict {
    Allow -> Ok(rules() |> allow(anyone(), to: entry))
    Ask(approval) ->
      Ok(rules() |> allow(anyone(), to: add_approval(entry, approval)))
    Deny(_) -> Ok(rules() |> deny(anyone(), to: entry))
  }
}

fn revise(
  _: ToolRequest,
  _: Json,
  _: Verdict,
) -> Result(ActionRevision, Error(AgentError)) {
  Ok(ActionRevision(nil))
}

fn rewrite(_: ToolRequest, _: Verdict) -> BeforeTool {
  RewriteCall(string("changed"))
}

fn require_review(_: ToolRequest, _: Verdict) -> BeforeTool {
  RequireApproval(reviewer())
}

fn evaluate(
  proposed: ToolDecision,
  mode: Mode,
) -> Result(Verdict, Error(AgentError)) {
  let assert Evaluated(decision) = check_mode(proposed, mode)
  decision.result
}

fn pending(proposed: ToolDecision) -> ModelReview {
  let assert ReviewWithModel(review) =
    check_mode(proposed, ModelReviewed(model()))
  review
}

fn classify(selected: Model, request: ToolRequest, source: Source) -> Reply {
  let assert True = selected == source.0 && request == source.1
  source.2
}

fn revoked(
  _: Evidence,
  _: Operation,
  caller: ToolCall,
) -> Result(ManagedAuthority, Error(AgentError)) {
  Ok(Inactive(caller.actor, "company", None, "Revoked"))
}

fn record(
  evidence: Evidence,
  proof: AuditRecord(Operation),
) -> Result(Nil, Error(AgentError)) {
  send(evidence, proof)
  Ok(Nil)
}

fn forbidden(
  _: Evidence,
  _: AuditRecord(Operation),
) -> Result(Nil, Error(AgentError)) {
  panic as "Dispatch may not run after revocation"
}

fn dispatch(
  action: Operation,
  store: ManagedStore(Evidence, ToolCall, Nil),
  call: ToolCall,
) -> #(Result(ManagedResult(Nil), Error(AgentError)), AuditRecord(Operation)) {
  let result = run_authorized(action, store, by: call)
  #(result, receive_forever(store.transaction))
}
