//// Vary the actor, route, resource, fallback and rule shape independently.
//// Preserve enough evidence to reproduce each counterexample.

import dream_access.{
  type Action, type Actor, type AgentDefault, type AgentRef, type Approval,
  type AuditRecord, type Principal, type Rules, type Verdict, Action, Actor,
  Allow, AsItself, Ask, AsksFirst, Deny, ForPerson, GrantId, Inherits, NeedsRule,
  Outstanding, Principal, ReviewPolicyRef, StandingInFor, add_approval, allow,
  anyone, ask, authorize_action, create_agent_ref, create_any_agent_matcher,
  create_review_requirement, deny, directly, itself, owner, permission, role,
  rules, set_agent_default, through, when,
}
import dream_agent/access.{type Operation, Operate}
import dream_agent/access_test.{operations}
import dream_agent/authorization.{
  type ManagedAuthority, type ManagedResult, AccessDenied, Applied, Current,
  ManagedStore, ReviewRequired, run_authorized,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_url, nil}
import gleam/list.{append, flat_map, map}
import gleam/option.{None, Some}

type Scenario {
  Scenario(label: String, policy: Rules(Operation), action: Action(Operation))
}

type Violation {
  Violation(
    label: String,
    action: Action(Operation),
    actor: Actor,
    previous: Verdict,
    observed: Verdict,
  )
}

pub fn tests() -> TestSuite {
  describe("Delegated managed operations", [
    it(
      "keep each agent within the person's current rights under explicit rules",
      fn() {
        // Act
        let actual = violations(NeedsRule)

        // Assert
        actual
        |> should
        |> be_equal([])
        |> or_fail_with(
          "A specific downstream grant expanded a principal's rights",
        )
      },
    ),
    it(
      "keep the personal ceiling when ordinary permissions are inherited",
      fn() {
        // Act
        let actual = violations(Inherits)

        // Assert
        actual
        |> should
        |> be_equal([])
        |> or_fail_with("Inherited permission widened an earlier decision")
      },
    ),
    it("preserve outstanding review under an agent review fallback", fn() {
      // Arrange
      let fallback = AsksFirst(role("reviewer"))

      // Act
      let actual = violations(fallback)

      // Assert
      actual
      |> should
      |> be_equal([])
      |> or_fail_with("A review fallback erased a refusal or a prior reviewer")
    }),
    it("allow a valid chain with matching permission at every link", fn() {
      // Arrange
      let entry = permission(Operate)
      let policy =
        rules()
        |> allow(role("member"), to: entry)
        |> allow(through(anyone(), lead()), to: entry)
        |> allow(through(anyone(), helper()), to: entry)
      let scenario = Scenario("allowed", policy, Action(Operate, "red", None))
      let actor = Actor(ForPerson(member()), [lead(), helper()])

      // Act
      let actual = evaluate(actor, scenario)

      // Assert
      actual
      |> should
      |> be_equal(Allow)
      |> or_fail_with("The property must exercise successful delegation too")
    }),
    it(
      "keep the sponsor's permission separate from independent authority",
      fn() {
        // Arrange
        let policy = rules() |> allow(role("member"), to: permission(Operate))
        let scenario =
          Scenario("independent", policy, Action(Operate, "red", None))
        let actor = Actor(AsItself(lead(), "red", [member()]), [])

        // Act
        let actual = evaluate(actor, scenario)

        // Assert
        actual
        |> should
        |> be_equal(Deny("Add an allow rule for this authority and operation."))
        |> or_fail_with("An independent agent cannot borrow its sponsor's role")
      },
    ),
  ])
}

fn lead() -> AgentRef {
  create_agent_ref(nil)
}

fn helper() -> AgentRef {
  create_agent_ref(max)
}

fn member() -> Principal {
  Principal("lee", "red", ["member"])
}

fn violations(mode: AgentDefault) -> List(Violation) {
  use operation <- flat_map(operations())
  use holder <- flat_map([None, Some("lee"), Some("sam")])
  let action = Action(operation, "red", holder)
  use scenario <- flat_map(scenarios(action, mode))
  use person <- flat_map([
    member(),
    Principal("sam", "red", []),
    Principal("lee", "blue", ["member"]),
  ])
  let direct = Actor(ForPerson(person), [])
  let baseline = authorize_action(scenario.policy, direct, action)
  let delegated = StandingInFor(person, GrantId("active"))
  let peer = create_agent_ref(namespace_url)
  let paths = [
    [lead(), helper(), peer],
    [peer, helper(), lead()],
    [helper(), lead(), helper()],
  ]
  use authority <- flat_map([ForPerson(person), delegated])
  use path <- flat_map(paths)
  check_links(scenario, Actor(authority, []), baseline, path)
}

fn scenarios(action: Action(Operation), mode: AgentDefault) -> List(Scenario) {
  let entry = permission(action.operation)
  let broad = create_any_agent_matcher(anyone())
  let human = ask(answered_by: role("reviewer"))
  let policy = create_review_requirement(policy: ReviewPolicyRef("check", "v2"))
  let initial = rules() |> set_agent_default(mode)
  let ordinary = initial |> allow(anyone(), to: entry)
  let delegated = initial |> allow(broad, to: entry)
  let expanded = ordinary |> allow(broad, to: entry)
  let cases = [
    #("no grants", initial),
    #("no personal grant", delegated),
    #("personal fallback", ordinary),
    #("owner", delegated |> allow(owner(), to: entry)),
    #("role", delegated |> allow(role("member"), to: entry)),
    #("direct refusal", expanded |> deny(directly(anyone()), to: entry)),
    #(
      "deny before allow",
      initial
        |> deny(anyone(), to: entry)
        |> allow(anyone(), to: entry)
        |> allow(broad, to: entry),
    ),
    #("conditional", delegated |> allow(anyone(), to: when(entry, owned))),
    #("review", delegated |> allow(anyone(), to: add_approval(entry, human))),
    #(
      "combined",
      delegated
        |> allow(
          anyone(),
          to: entry |> add_approval(human) |> add_approval(policy),
        ),
    ),
    #(
      "named grant",
      ordinary |> allow(through(role("member"), helper()), to: entry),
    ),
    #(
      "middle refusal",
      expanded |> deny(through(anyone(), helper()), to: entry),
    ),
    #(
      "middle review",
      expanded
        |> allow(through(anyone(), lead()), to: add_approval(entry, policy)),
    ),
    #("independent only", delegated |> allow(itself(lead()), to: entry)),
  ]
  map(cases, fn(pair) { Scenario(pair.0, pair.1, action) })
}

fn owned(_: Actor, action: Action(Operation)) -> Bool {
  action.owner == Some("lee")
}

fn check_links(
  scenario: Scenario,
  actor: Actor,
  previous: Verdict,
  path: List(AgentRef),
) -> List(Violation) {
  case path {
    [] -> []
    [next, ..rest] ->
      check_link(
        scenario,
        Actor(..actor, through: append(actor.through, [next])),
        previous,
        rest,
      )
  }
}

fn check_link(
  scenario: Scenario,
  actor: Actor,
  previous: Verdict,
  rest: List(AgentRef),
) -> List(Violation) {
  let observed = evaluate(actor, scenario)
  case preserves(previous, observed) {
    True -> check_links(scenario, actor, observed, rest)
    False -> [
      Violation(scenario.label, scenario.action, actor, previous, observed),
    ]
  }
}

fn preserves(previous: Verdict, observed: Verdict) -> Bool {
  case previous, observed {
    _, Deny(_) | Allow, _ -> True
    Ask(required), Ask(pending) -> has_requirement(pending, required)
    _, _ -> False
  }
}

// Check the whole subtree, including repeated requirements and their
// composition. Membership in a flattened list would lose both facts.
fn has_requirement(pending: Approval, required: Approval) -> Bool {
  case pending {
    Outstanding(left, right) ->
      pending == required
      || has_requirement(left, required)
      || has_requirement(right, required)
    _ -> pending == required
  }
}

fn evaluate(actor: Actor, scenario: Scenario) -> Verdict {
  let store = ManagedStore(scenario, load, record, apply)
  let assert Ok(result) =
    run_authorized(scenario.action.operation, store, by: actor)
  get_verdict(result)
}

fn get_verdict(result: ManagedResult(Verdict)) -> Verdict {
  case result {
    Applied(verdict) -> verdict
    ReviewRequired(approval) -> Ask(approval)
    AccessDenied(reason) -> Deny(reason)
  }
}

fn load(
  scenario: Scenario,
  _: Operation,
  actor: Actor,
) -> Result(ManagedAuthority, Error(AgentError)) {
  Ok(Current(
    actor,
    scenario.action.organization,
    scenario.action.owner,
    scenario.policy,
  ))
}

fn record(
  scenario: Scenario,
  record: AuditRecord(Operation),
) -> Result(Nil, Error(AgentError)) {
  let assert True = record.action == scenario.action
  Ok(Nil)
}

fn apply(
  _: Scenario,
  record: AuditRecord(Operation),
) -> Result(Verdict, Error(AgentError)) {
  let assert Allow = record.verdict
  Ok(Allow)
}
