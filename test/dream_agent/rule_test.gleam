//// Check the current policy, attempted edit, verdict and exact write together.

import dream_access.{
  type Rules, Action, Actor, Allow, Ask, AuditRecord, CodeOnlyCondition, Deny,
  ForPerson, InvalidScope, MatchedRule, MatcherName, OperationName, Principal,
  UnknownReference, UnregisteredValue, add_approval, allow, ask,
  create_agent_ref, create_rule_names, deny, permission, role, rules,
  serialize_rules, when,
}
import dream_agent/access.{type Operation, ChangeRules, Operate, Start}
import dream_agent/authorization.{
  type ManagedResult, AccessDenied, Applied, Current, Inactive, ReviewRequired,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/identity.{RuleId}
import dream_agent/outcome.{
  type Reason, InvalidRule, RuleBindingChanged, RuleNotFound, RuleScopeMismatch,
}
import dream_agent/rule.{
  type RuleStore, type StoredRule, DeleteEntries, DeleteRule, Rule, RuleCatalog,
  RuleStore, SaveEntries, SaveRule, StoredRule, organization_rules, save_rule,
}
import dream_errors.{type Error, Conflict, Failed, Invalid, NotFound}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_url, nil}
import gleam/erlang/process.{type Subject, receive_forever, send}
import gleam/list.{reverse}
import gleam/option.{None}
import rule_fixture.{
  type Fact, type Transaction, Changed, Finished, Recorded, adapter, catalog,
  current, decision, editor, identifier, policy,
}
import snippets/current_rules.{current_rules}
import snippets/delete_denial.{delete_denial}
import snippets/save_denial.{save_denial}

pub fn tests() -> TestSuite {
  describe("Organization rules", [
    it(
      "save the exact registered entries after recording the authorized editor",
      fn() {
        // Arrange
        let store = adapter(current(policy()), [])
        let source = organization_rules(catalog(), stored_in: store)
        let actor = Actor(ForPerson(editor()), [])
        let proof =
          AuditRecord(
            actor,
            Action(ChangeRules, "red", None),
            Allow,
            MatchedRule(1, role("admin"), []),
          )
        let change = SaveRule(identifier(), catalog().id, denial().body)

        // Act
        let actual =
          observe(save_denial(identifier(), source, by: editor()), store)

        // Assert
        actual
        |> should
        |> be_equal(
          #(Ok(Applied(Nil)), [
            Recorded(SaveEntries(identifier()), proof),
            Changed(change, proof),
          ]),
        )
        |> or_fail_with(
          "Expected the operation to save the exact registered entries after recording the authorized editor",
        )
      },
    ),
    it("delete only the requested record with current audit evidence", fn() {
      // Arrange
      let store = adapter(current(policy()), [denial()])
      let source = organization_rules(catalog(), stored_in: store)
      let actor = Actor(ForPerson(editor()), [])
      let proof =
        AuditRecord(
          actor,
          Action(ChangeRules, "red", None),
          Allow,
          MatchedRule(2, role("admin"), []),
        )

      // Act
      let actual =
        observe(delete_denial(identifier(), source, by: editor()), store)

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(Applied(Nil)), [
          Recorded(DeleteEntries(identifier()), proof),
          Changed(DeleteRule(identifier()), proof),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to delete only the requested record with current audit evidence",
      )
    }),
    it(
      "record a revoked editor without reading or applying stale entries",
      fn() {
        // Arrange
        let actor = Actor(ForPerson(editor()), [])
        let original = adapter(Inactive(actor, "red", None, "Revoked"), [])
        let store =
          RuleStore(..original, read: fn(_, _) { panic as "unnecessary read" })
        let source = organization_rules(catalog(), stored_in: store)
        let proof =
          AuditRecord(
            actor,
            Action(ChangeRules, "red", None),
            Deny("Revoked"),
            InvalidScope,
          )

        // Act
        let actual =
          observe(save_denial(identifier(), source, by: editor()), store)

        // Assert
        actual
        |> should
        |> be_equal(
          #(Ok(AccessDenied("Revoked")), [
            Recorded(SaveEntries(identifier()), proof),
          ]),
        )
        |> or_fail_with(
          "Expected the operation to record a revoked editor without reading or applying stale entries",
        )
      },
    ),
    it(
      "keep a saved restriction in force while checking its own deletion",
      fn() {
        // Arrange
        let restriction =
          saved(rules() |> deny(role("admin"), to: permission(ChangeRules)))
        let store = adapter(current(policy()), [restriction])
        let source = organization_rules(catalog(), stored_in: store)
        let actor = Actor(ForPerson(editor()), [])
        let proof =
          AuditRecord(
            actor,
            Action(ChangeRules, "red", None),
            Deny("An explicit deny rule applies."),
            MatchedRule(0, role("admin"), []),
          )

        // Act
        let actual =
          observe(delete_denial(identifier(), source, by: editor()), store)

        // Assert
        actual
        |> should
        |> be_equal(
          #(Ok(AccessDenied("An explicit deny rule applies.")), [
            Recorded(DeleteEntries(identifier()), proof),
          ]),
        )
        |> or_fail_with(
          "Expected the operation to keep a saved restriction in force while checking its own deletion",
        )
      },
    ),
    it("record pending review without applying a deletion", fn() {
      // Arrange
      let review = ask(answered_by: role("admin"))
      let base =
        rules()
        |> allow(
          role("admin"),
          to: permission(ChangeRules) |> add_approval(review),
        )
      let store = adapter(current(base), [denial()])
      let source = organization_rules(catalog(), stored_in: store)
      let actor = Actor(ForPerson(editor()), [])
      let proof =
        AuditRecord(
          actor,
          Action(ChangeRules, "red", None),
          Ask(review),
          MatchedRule(1, role("admin"), []),
        )

      // Act
      let actual =
        observe(delete_denial(identifier(), source, by: editor()), store)

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(ReviewRequired(review)), [
          Recorded(DeleteEntries(identifier()), proof),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to record pending review without applying a deletion",
      )
    }),
    it("keep a failed audit from reaching the write adapter", fn() {
      // Arrange
      let failure = Failed("Rule scope mismatch", reason(RuleScopeMismatch))
      let store =
        RuleStore(..adapter(current(policy()), []), record: fn(_, _, _) {
          Error(failure)
        })
      let source = organization_rules(catalog(), stored_in: store)

      // Act
      let actual =
        observe(save_denial(identifier(), source, by: editor()), store)

      // Assert
      actual
      |> should
      |> be_equal(#(Error(failure), []))
      |> or_fail_with(
        "Expected the operation to keep a failed audit from reaching the write adapter",
      )
    }),
    it("preserve a missing rule error from the authorized delete", fn() {
      // Arrange
      let failure =
        agent_error_to_dream_error(reason(RuleNotFound(identifier())))
      let store =
        RuleStore(..adapter(current(policy()), []), apply: fn(_, _, _) {
          Error(failure)
        })
      let source = organization_rules(catalog(), stored_in: store)

      // Act
      let actual = delete_denial(identifier(), source, by: editor())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(NotFound(
          "Organization rule not found",
          reason(RuleNotFound(identifier())),
        )),
      )
      |> or_fail_with(
        "Expected the operation to preserve a missing rule error from the authorized delete",
      )
    }),
    it("reject another editor returned for the authenticated caller", fn() {
      // Arrange
      let actual_editor = Principal("sam", "red", ["admin"])
      let store =
        adapter(
          Current(Actor(ForPerson(actual_editor), []), "red", None, policy()),
          [],
        )
      let source = organization_rules(catalog(), stored_in: store)

      // Act
      let actual =
        observe(save_denial(identifier(), source, by: editor()), store)

      // Assert
      actual
      |> should
      |> be_equal(
        #(Error(Failed("Rule scope mismatch", reason(RuleScopeMismatch))), []),
      )
      |> or_fail_with(
        "Expected the operation to reject another editor returned for the authenticated caller",
      )
    }),
    it(
      "reject another organization returned for the authenticated caller",
      fn() {
        // Arrange
        let actual_editor = editor()
        let store =
          adapter(
            Current(Actor(ForPerson(actual_editor), []), "blue", None, policy()),
            [],
          )
        let source = organization_rules(catalog(), stored_in: store)

        // Act
        let actual =
          observe(save_denial(identifier(), source, by: editor()), store)

        // Assert
        actual
        |> should
        |> be_equal(
          #(Error(Failed("Rule scope mismatch", reason(RuleScopeMismatch))), []),
        )
        |> or_fail_with(
          "Expected the operation to reject another organization returned for the authenticated caller",
        )
      },
    ),
    it("reject a foreign principal returned for the authenticated caller", fn() {
      // Arrange
      let actual_editor = Principal("lee", "blue", ["admin"])
      let store =
        adapter(
          Current(Actor(ForPerson(actual_editor), []), "red", None, policy()),
          [],
        )
      let source = organization_rules(catalog(), stored_in: store)

      // Act
      let actual =
        observe(save_denial(identifier(), source, by: editor()), store)

      // Assert
      actual
      |> should
      |> be_equal(
        #(Error(Failed("Rule scope mismatch", reason(RuleScopeMismatch))), []),
      )
      |> or_fail_with(
        "Expected the operation to reject a foreign principal returned for the authenticated caller",
      )
    }),
    it(
      "ignore a stale role claim on the caller and evaluate the refreshed actor",
      fn() {
        // Arrange
        let refreshed = Principal("lee", "red", ["editor"])
        let store =
          adapter(
            Current(Actor(ForPerson(refreshed), []), "red", None, policy()),
            [],
          )
        let source = organization_rules(catalog(), stored_in: store)

        // Act
        let actual = save_denial(identifier(), source, by: editor())

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(AccessDenied("Add an allow rule for this authority and operation.")),
        )
        |> or_fail_with(
          "Expected the operation to ignore a stale role claim on the caller and evaluate the refreshed actor",
        )
      },
    ),
    it(
      "deny an attempted grant of edit rights before it can authorize itself",
      fn() {
        // Arrange
        let store = adapter(current(rules()), [])
        let entries =
          rules() |> allow(role("admin"), to: permission(ChangeRules))
        let source = organization_rules(catalog(), stored_in: store)

        // Act
        let actual =
          save_rule(Rule(identifier(), entries), source, by: editor())

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(AccessDenied("Add an allow rule for this authority and operation.")),
        )
        |> or_fail_with(
          "Expected the operation to deny an attempted grant of edit rights before it can authorize itself",
        )
      },
    ),
    it("reject an unregistered role on save", fn() {
      // Arrange
      let entries = rules() |> deny(role("other"), to: permission(Operate))
      let store = adapter(current(policy()), [])
      let source = organization_rules(catalog(), stored_in: store)

      // Act
      let actual = save_rule(Rule(identifier(), entries), source, by: editor())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid organization rule",
          reason(InvalidRule(identifier(), UnregisteredValue(MatcherName))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject an unregistered role on save",
      )
    }),
    it("reject an unregistered operation on save", fn() {
      // Arrange
      let entries =
        rules()
        |> allow(role("admin"), to: permission(Start(create_agent_ref(nil))))
      let store = adapter(current(policy()), [])
      let source = organization_rules(catalog(), stored_in: store)

      // Act
      let actual = save_rule(Rule(identifier(), entries), source, by: editor())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid organization rule",
          reason(InvalidRule(identifier(), UnregisteredValue(OperationName))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject an unregistered operation on save",
      )
    }),
    it("reject a condition defined in code on save", fn() {
      // Arrange
      let entries =
        rules()
        |> deny(role("admin"), to: when(permission(Operate), fn(_, _) { True }))
      let store = adapter(current(policy()), [])
      let source = organization_rules(catalog(), stored_in: store)

      // Act
      let actual = save_rule(Rule(identifier(), entries), source, by: editor())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid organization rule",
          reason(InvalidRule(identifier(), CodeOnlyCondition)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject a condition defined in code on save",
      )
    }),
    it("refuse a row outside the current organization", fn() {
      // Arrange
      let row = StoredRule(..denial(), organization: "blue")
      let store = adapter(current(policy()), [row])

      // Act
      let actual = current_rules(current(policy()), store, using: catalog())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed("Rule scope mismatch", reason(RuleScopeMismatch))),
      )
      |> or_fail_with(
        "Expected the operation to refuse a row outside the current organization",
      )
    }),
    it(
      "fail the complete load when an earlier grant is followed by an unknown matcher",
      fn() {
        // Arrange
        let assert Ok(names) =
          create_rule_names(operations: [#("operate", Operate)], matchers: [
            #("admin", role("admin")),
          ])
        let allowed =
          saved(rules() |> allow(role("admin"), to: permission(Operate)))
        let rejected = StoredRule(..denial(), id: RuleId(namespace_url))
        let store = adapter(current(policy()), [allowed, rejected])

        // Act
        let actual =
          current_rules(
            current(policy()),
            store,
            using: RuleCatalog(nil, names),
          )

        // Assert
        actual
        |> should
        |> be_equal(
          Error(Invalid(
            "Invalid organization rule",
            reason(InvalidRule(
              rejected.id,
              UnknownReference(MatcherName, "editor"),
            )),
          )),
        )
        |> or_fail_with(
          "Expected the operation to fail the complete load when an earlier grant is followed by an unknown matcher",
        )
      },
    ),
    it("validate the original catalog independently of current names", fn() {
      // Arrange
      let assert Ok(names) =
        create_rule_names(operations: [], matchers: [
          #("editor", role("editor")),
        ])
      let row =
        StoredRule(..denial(), catalog: RuleCatalog(namespace_url, names))
      let store = adapter(current(policy()), [row])

      // Act
      let actual = current_rules(current(policy()), store, using: catalog())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid organization rule",
          reason(InvalidRule(
            identifier(),
            UnknownReference(OperationName, "operate"),
          )),
        )),
      )
      |> or_fail_with(
        "Expected the operation to validate the original catalog independently of current names",
      )
    }),
    it("reject an operation name rebound to a different managed agent", fn() {
      // Arrange
      let first = Start(create_agent_ref(nil))
      let replacement = Start(create_agent_ref(max))
      let matchers = [#("editor", role("editor"))]
      let assert Ok(before) =
        create_rule_names(operations: [#("start", first)], matchers:)
      let assert Ok(after) =
        create_rule_names(operations: [#("start", replacement)], matchers:)
      let entries = rules() |> allow(role("editor"), to: permission(first))
      let assert Ok(body) = serialize_rules(entries, using: before)
      let row = StoredRule("red", identifier(), RuleCatalog(nil, before), body)
      let store = adapter(current(policy()), [row])

      // Act
      let actual =
        current_rules(current(policy()), store, using: RuleCatalog(max, after))

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Rule registration changed",
          reason(RuleBindingChanged(identifier())),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject an operation name rebound to a different managed agent",
      )
    }),
    it("preserve a base denial with a callback against a saved grant", fn() {
      // Arrange
      let base =
        policy()
        |> deny(
          role("editor"),
          to: when(permission(Operate), fn(_, action) {
            action.organization == "red"
          }),
        )
      let store = adapter(current(base), [grant()])

      // Act
      let actual = decision(store)

      // Assert
      actual
      |> should
      |> be_equal(Deny("An explicit deny rule applies."))
      |> or_fail_with(
        "Expected the operation to preserve a base denial with a callback against a saved grant",
      )
    }),
    it("retain a required base review against a saved grant", fn() {
      // Arrange
      let review = ask(answered_by: role("admin"))
      let base =
        policy()
        |> allow(
          role("editor"),
          to: permission(Operate) |> add_approval(review),
        )
      let store = adapter(current(base), [grant()])

      // Act
      let actual = decision(store)

      // Assert
      actual
      |> should
      |> be_equal(Ask(review))
      |> or_fail_with(
        "Expected the operation to retain a required base review against a saved grant",
      )
    }),
    it("apply a saved denial to an existing grant", fn() {
      // Arrange
      let store = adapter(current(policy()), [denial()])

      // Act
      let actual = decision(store)

      // Assert
      actual
      |> should
      |> be_equal(Deny("An explicit deny rule applies."))
      |> or_fail_with(
        "Expected the operation to apply a saved denial to an existing grant",
      )
    }),
    it("restore the base grant after removal", fn() {
      // Arrange
      let store = adapter(current(policy()), [])

      // Act
      let actual = decision(store)

      // Assert
      actual
      |> should
      |> be_equal(Allow)
      |> or_fail_with(
        "Expected the operation to restore the base grant after removal",
      )
    }),
    it("allow a new registered operation through a saved grant", fn() {
      // Arrange
      let store = adapter(current(rules()), [grant()])

      // Act
      let actual = decision(store)

      // Assert
      actual
      |> should
      |> be_equal(Allow)
      |> or_fail_with(
        "Expected the operation to allow a new registered operation through a saved grant",
      )
    }),
  ])
}

fn reason(cause: Reason) -> AgentError {
  AgentError(None, None, cause)
}

fn saved(entries: Rules(Operation)) -> StoredRule {
  let assert Ok(body) = serialize_rules(entries, using: catalog().names)
  StoredRule("red", identifier(), catalog(), body)
}

fn grant() -> StoredRule {
  saved(rules() |> allow(role("editor"), to: permission(Operate)))
}

fn denial() -> StoredRule {
  saved(rules() |> deny(role("editor"), to: permission(Operate)))
}

fn observe(
  result: Result(ManagedResult(Nil), Error(AgentError)),
  store: RuleStore(Transaction),
) -> #(Result(ManagedResult(Nil), Error(AgentError)), List(Fact)) {
  let events = store.transaction.events
  send(events, Finished)
  #(result, collect(events, []))
}

fn collect(events: Subject(Fact), seen: List(Fact)) -> List(Fact) {
  case receive_forever(events) {
    Finished -> reverse(seen)
    event -> collect(events, [event, ..seen])
  }
}
