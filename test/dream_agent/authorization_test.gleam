//// Exercise the rule and hook sequence through the public authorization API.

import dream_access.{
  type Permission, type Rules, Action, Actor, Allow, Ask, AuditRecord, Deny,
  ForPerson, MatchedRule, Outstanding, Principal, add_approval, allow, anyone,
  ask, deny, permission, role, rules,
}
import dream_agent/access.{
  type Operation, CallTool, create_tool_binding, create_tool_ref,
}
import dream_agent/action.{type ActionRevision, ActionRevision}
import dream_agent/authorization.{
  type ToolDecision, ArgumentsRevised, HookAllowed, HookDenied, HookRequested,
  RevisionReused, RulesChecked, ToolDecision, ToolPolicy,
}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/failure.{SchemaFault, WrongType}
import dream_agent/hook.{
  type BeforeTool, type ToolRequest, AllowCall, DenyCall, RequireApproval,
  RewriteCall, ToolRequest,
}
import dream_agent/outcome.{AnswerInvalid, OwnershipLost}
import dream_agent/tool.{type ToolCall, ReadOnly, ToolCall}
import dream_agent/tool_test.{original_call}
import dream_errors.{type Error, Conflict, Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_url, nil}
import gleam/dynamic/decode.{DecodeError}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/json.{type Json, int, string, to_string}
import gleam/list.{last}
import gleam/option.{None}
import snippets/authorize_input.{authorize_input}
import snippets/echo_tool.{echo_tool}

pub fn tests() -> TestSuite {
  describe("Tool authorization", [
    it("record the exact actor, stable tool, action and decisive rule", fn() {
      // Arrange
      let call = direct()
      let tool = create_tool_ref(nil)
      let action = Action(CallTool(tool), "company", None)
      let record =
        AuditRecord(call.actor, action, Allow, MatchedRule(0, anyone(), []))
      let expected =
        ToolDecision(
          ToolRequest(tool, call, string("initial")),
          ReadOnly,
          [RulesChecked(call.revision, record)],
          Ok(Allow),
        )

      // Act
      let actual = propose("initial", [])

      // Assert
      actual
      |> should
      |> be_equal(expected)
      |> or_fail_with(
        "A decision must carry the basis of its own rule evaluation",
      )
    }),
    it("stop before the first hook when the original action is denied", fn() {
      // Act
      let actual = propose("blocked", [crash]).result

      // Assert
      actual
      |> should
      |> be_equal(Ok(Deny("An explicit deny rule applies.")))
      |> or_fail_with("A hook must never receive an already denied call")
    }),
    it("check a rewritten proposal before allowing the next hook", fn() {
      // Arrange
      let call = direct()
      let tool = create_tool_ref(nil)
      let action = Action(CallTool(tool), "company", None)
      let revision = ActionRevision(nil)
      let refusal = Deny("An explicit deny rule applies.")
      let basis = MatchedRule(0, anyone(), [])
      let expected =
        ToolDecision(
          ToolRequest(tool, ToolCall(..call, revision:), string("blocked")),
          ReadOnly,
          [
            RulesChecked(
              call.revision,
              AuditRecord(call.actor, action, Allow, basis),
            ),
            ArgumentsRevised(revision),
            RulesChecked(
              revision,
              AuditRecord(call.actor, action, refusal, basis),
            ),
          ],
          Ok(refusal),
        )

      // Act
      let actual = propose("initial", [block, crash])

      // Assert
      actual
      |> should
      |> be_equal(expected)
      |> or_fail_with(
        "The denial must be tied to the rewritten arguments and their revision",
      )
    }),
    it("retain review when rewritten input would otherwise be allowed", fn() {
      // Act
      let actual = propose("review", [change, proceed]).result

      // Assert
      actual
      |> should
      |> be_equal(Ok(Ask(ask(answered_by: role("editor")))))
      |> or_fail_with("A rewrite cannot release a required review")
    }),
    it("retain both a hook review and a rule on rewritten input", fn() {
      // Arrange
      let required =
        Outstanding(
          ask(answered_by: role("owner")),
          ask(answered_by: role("editor")),
        )

      // Act
      let actual =
        propose("initial", [request_review, raise_review, proceed]).result

      // Assert
      actual
      |> should
      |> be_equal(Ok(Ask(required)))
      |> or_fail_with(
        "Rechecking a rule must not duplicate it or erase a different requirement",
      )
    }),
    it("attribute a hook denial after an outstanding approval", fn() {
      // Arrange
      let call = direct()
      let action = Action(CallTool(create_tool_ref(nil)), "company", None)
      let record =
        AuditRecord(call.actor, action, Allow, MatchedRule(0, anyone(), []))
      let rule = RulesChecked(call.revision, record)
      let expected = [
        rule,
        HookRequested(ask(answered_by: role("owner"))),
        rule,
        HookAllowed,
        rule,
        HookDenied,
      ]

      // Act
      let actual =
        propose("initial", [request_review, proceed, refuse, crash]).checks

      // Assert
      actual
      |> should
      |> be_equal(expected)
      |> or_fail_with(
        "The audit must stop where the hook refused the operation",
      )
    }),
    it("refuse a hook denial even with an explicit allow rule", fn() {
      // Act
      let actual = propose("initial", [refuse]).result

      // Assert
      actual
      |> should
      |> be_equal(Ok(Deny("Closed")))
      |> or_fail_with("A positive rule cannot override a refusal")
    }),
    it("fail closed when an application hook crashes", fn() {
      // Act
      let actual = propose("initial", [crash, proceed]).result

      // Assert
      actual
      |> should
      |> be_equal(Ok(Deny("Tool check failed.")))
      |> or_fail_with(
        "Never publish a hook crash or let another hook override it",
      )
    }),
    it("report the original schema error on a malformed rewrite", fn() {
      // Arrange
      let fault = SchemaFault([], WrongType([DecodeError("String", "Int", [])]))
      let expected =
        Error(Invalid(
          "Invalid schema input",
          AgentError(None, None, AnswerInvalid(fault)),
        ))

      // Act
      let actual = propose("initial", [malformed, crash]).result

      // Assert
      actual
      |> should
      |> be_equal(expected)
      |> or_fail_with("Invalid input must fail before any subsequent hook")
    }),
    it("reject a rewrite that returns to the first revision", fn() {
      // Arrange
      let revision = ActionRevision(max)

      // Act
      let decision = propose("initial", [change, reuse, proceed])
      let actual = #(decision.result, last(decision.checks))

      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Deny("Tool rewrite reused an action revision.")),
        Ok(RevisionReused(revision)),
      ))
      |> or_fail_with("A revision cannot stand for two different inputs")
    }),
    it("carry a current authority read failure after a rewrite", fn() {
      // Arrange
      let expected =
        Error(Conflict("Owner changed", AgentError(None, None, OwnershipLost)))

      // Act
      let actual = propose("initial", [lose_authority, proceed]).result

      // Assert
      actual
      |> should
      |> be_equal(expected)
      |> or_fail_with(
        "An earlier grant cannot outlive a failed authority check",
      )
    }),
    it("allow the effective input under its new action revision", fn() {
      // Arrange
      let original = direct()
      let next = ToolCall(..original, revision: ActionRevision(nil))
      let expected = ToolRequest(create_tool_ref(nil), next, string("changed"))

      // Act
      let actual = propose("initial", [change, proceed]).request

      // Assert
      actual
      |> should
      |> be_equal(expected)
      |> or_fail_with(
        "The intended action, actor and attempt must survive a new revision",
      )
    }),
    it("stop when the harness cannot bind a new revision", fn() {
      // Arrange
      let expected =
        Error(Conflict(
          "Revision unavailable",
          AgentError(None, None, OwnershipLost),
        ))
      let previous = direct()

      // Act
      let decision = propose("initial", [unbound, crash])
      let actual = #(decision.result, decision.request.call)

      // Assert
      actual
      |> should
      |> be_equal(#(expected, previous))
      |> or_fail_with("Never attach changed arguments to the previous revision")
    }),
    it("bind each changed input to the previous authorized request", fn() {
      // Arrange
      let expected = ActionRevision(namespace_url)

      // Act
      let actual =
        propose("initial", [change, second_change]).request.call.revision

      // Assert
      actual
      |> should
      |> be_equal(expected)
      |> or_fail_with(
        "Revision allocation must observe the preceding effective input",
      )
    }),
    it("honor a revocation during an unchanged hook", fn() {
      // Arrange
      let key = permission(CallTool(create_tool_ref(nil)))
      let changes = new_subject()
      send(changes, rules() |> allow(anyone(), to: key))
      send(changes, rules() |> deny(anyone(), to: key))
      let binding =
        create_tool_binding(echo_tool(), reference: create_tool_ref(nil))
      let policy = ToolPolicy("company", None, next_rules, revise, [proceed])

      // Act
      let actual =
        authorize_input(binding, policy, changes, direct(), string("initial")).result

      // Assert
      actual
      |> should
      |> be_equal(Ok(Deny("An explicit deny rule applies.")))
      |> or_fail_with("Unchanged input cannot preserve revoked authority")
    }),
  ])
}

fn direct() -> ToolCall {
  let actor = Actor(ForPerson(Principal("lee", "company", [])), [])
  ToolCall(..original_call(), actor:)
}

fn propose(
  value: String,
  before: List(fn(ToolRequest, Nil) -> BeforeTool),
) -> ToolDecision {
  let binding =
    create_tool_binding(echo_tool(), reference: create_tool_ref(nil))
  let policy = ToolPolicy("company", None, load, revise, before)
  authorize_input(binding, policy, Nil, direct(), string(value))
}

fn load(
  request: ToolRequest,
  _: Nil,
) -> Result(Rules(Operation), Error(AgentError)) {
  load_rules(
    permission(CallTool(create_tool_ref(nil))),
    to_string(request.arguments),
  )
}

fn load_rules(
  entry: Permission(Operation),
  input: String,
) -> Result(Rules(Operation), Error(AgentError)) {
  case input {
    "\"blocked\"" -> Ok(rules() |> deny(anyone(), to: entry))
    "\"review\"" ->
      Ok(
        rules()
        |> allow(
          anyone(),
          to: add_approval(entry, ask(answered_by: role("editor"))),
        ),
      )
    "\"lost\"" ->
      Error(Conflict("Owner changed", AgentError(None, None, OwnershipLost)))
    _ -> Ok(rules() |> allow(anyone(), to: entry))
  }
}

fn change(_: ToolRequest, _: Nil) -> BeforeTool {
  RewriteCall(string("changed"))
}

fn raise_review(_: ToolRequest, _: Nil) -> BeforeTool {
  RewriteCall(string("review"))
}

fn block(_: ToolRequest, _: Nil) -> BeforeTool {
  RewriteCall(string("blocked"))
}

fn malformed(_: ToolRequest, _: Nil) -> BeforeTool {
  RewriteCall(int(3))
}

fn lose_authority(_: ToolRequest, _: Nil) -> BeforeTool {
  RewriteCall(string("lost"))
}

fn reuse(_: ToolRequest, _: Nil) -> BeforeTool {
  RewriteCall(string("reused"))
}

fn request_review(_: ToolRequest, _: Nil) -> BeforeTool {
  RequireApproval(ask(answered_by: role("owner")))
}

fn proceed(_: ToolRequest, _: context) -> BeforeTool {
  AllowCall
}

fn refuse(_: ToolRequest, _: Nil) -> BeforeTool {
  DenyCall("Closed")
}

fn crash(_: ToolRequest, _: Nil) -> BeforeTool {
  panic as "Private application failure"
}

fn revise(
  request: ToolRequest,
  arguments: Json,
  _: context,
) -> Result(ActionRevision, Error(AgentError)) {
  case to_string(request.arguments), to_string(arguments) {
    _, "\"reused\"" -> Ok(ActionRevision(max))
    _, "\"unbound\"" ->
      Error(Conflict(
        "Revision unavailable",
        AgentError(None, None, OwnershipLost),
      ))
    "\"changed\"", "\"second\"" -> Ok(ActionRevision(namespace_url))
    _, _ -> Ok(ActionRevision(nil))
  }
}

fn unbound(_: ToolRequest, _: Nil) -> BeforeTool {
  RewriteCall(string("unbound"))
}

fn second_change(_: ToolRequest, _: Nil) -> BeforeTool {
  RewriteCall(string("second"))
}

fn next_rules(
  _: ToolRequest,
  changes: Subject(Rules(Operation)),
) -> Result(Rules(Operation), Error(AgentError)) {
  Ok(receive_forever(changes))
}
