//// Pure budget transitions and end-to-end provider admission with scripted evidence.

import dream_access.{type Actor, Actor, ForPerson, Principal}
import dream_agent/accounting.{
  type Bounds, type Ledger, type Meter, type OrganizationControls,
  type OrganizationLedger, AwaitingReceipt, Balance, Bounds, Breach, Covered,
  Meter, OrganizationLimits, OrganizationPolicy, Reconciled, ReturnInvalid,
  ToolStarted, Unreported, VerifyUsage, apply_receipt, create_ledger, get_record,
  start_model, start_tool,
}
import dream_agent/action.{AttemptId}
import dream_agent/anthropic_test.{request}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{type ProviderFailure, ConnectionFailed}
import dream_agent/identity.{RunId}
import dream_agent/limit.{
  type Budget, type ResolvedControls, CacheReadTokens, CacheWriteTokens,
  ConvertedCostCap, ConvertedCostLimit, CostCap, CostLimit, CountDeliveries,
  CountPublications, HelperBudget, HelperScope, InputTokens, MessageCap,
  NoDeliveries, NoPublications, OrganizationBudget, OrganizationScope,
  OutputTokens, ReportedSpend, RequestCap, RequestLimit, Reservation,
  ResolvedControls, TokenCap, TokenLimit, ToolUseCap, ToolUseLimit, TotalTokens,
  TreeScope, add_cap, apply_limits, create_budget, create_limits, get_caps,
  get_message_count,
}
import dream_agent/mock_model.{
  type ScriptEvent, Closed, Exchange, Received, create_text_reply,
}
import dream_agent/money.{conversion, microdollars, microdollars_to_int}
import dream_agent/outcome.{
  type Reason, AttemptConflict, AttemptNotFound, BudgetChanged, BudgetReached,
  BudgetScopeMismatch, ExposureUnbounded, InvalidUsage, ModelStepMismatch,
  OwnershipLost, PriceNotSet, ReceiptConflict,
}
import dream_agent/provider.{
  type AttemptResult, type BudgetEntry, type ModelAttempt, type ModelReceipt,
  type ModelResponse, Admission, BudgetEntry, BudgetRefused, Model, ModelAttempt,
  ModelReceipt, ModelReceived, ModelRequest, Recorded, run_attempt,
}
import dream_agent/usage.{type Usage, Usage, prices, usage_to_cost}
import dream_errors.{type Error}
import dream_uuid.{type Uuid, max, namespace_oid, namespace_url, nil}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/option.{None, Some}
import script_support.{load_script_events}
import snippets/adapter.{capabilities}
import snippets/check_usage.{check_usage}
import snippets/finish_fixture.{finish_fixture}
import snippets/message_budget.{checked_count, message_budget}
import snippets/org_open.{check_scope, new_account}
import snippets/org_start.{admit_request, admit_tool}
import snippets/org_usage.{original_record, settle_usage, shared_balances}
import snippets/rates.{rates}
import snippets/reconcile_usage.{reconcile_usage}
import snippets/scenario.{scenario}
import snippets/scripted_model.{scripted_model}
import snippets/stored_messages.{stored_messages}
import snippets/token_budget.{token_budget}
import snippets/tool_dispatch.{tool_dispatch}
import snippets/tree_budget.{tree_budget}

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}

pub fn tests() -> TestSuite {
  describe("Run tree accounting", [
    it("serialize exactly the message policies for the root run", fn() {
      // Arrange
      let assert Ok(budget) = message_budget(2, 3)
      let terms =
        budget
        |> add_cap(RequestCap(1))
        |> add_cap(MessageCap(NoDeliveries))
        |> add_cap(MessageCap(NoPublications))
      // Act
      let actual = stored_messages(terms)
      // Assert
      actual
      |> should
      |> be_equal(
        "[{\"unit\":\"publications\",\"count\":2},{\"unit\":\"deliveries\",\"count\":3},{\"unit\":\"no_deliveries\"},{\"unit\":\"no_publications\"}]",
      )
      |> or_fail_with("Expected the durable counter units in declaration order")
    }),
    it("preserve both units and the declared publication order", fn() {
      // Arrange
      let assert Ok(budget) = message_budget(2, 5)
      // Act
      let assert [
        MessageCap(CountPublications(first)),
        MessageCap(CountDeliveries(second)),
      ] = get_caps(budget)
      // Assert
      #(get_message_count(first), get_message_count(second))
      |> should
      |> be_equal(#(2, 5))
      |> or_fail_with("Expected independently checked message counts")
    }),
    it("require a positive number for either counted policy", fn() {
      // Act
      let assert Error(_) = message_budget(0, 2)
      let assert Error(_) = message_budget(2, -1)
      let actual = checked_count(1)
      // Assert
      actual
      |> should
      |> be_equal(Ok(1))
      |> or_fail_with("Expected a checked positive count")
    }),
    it("keep message prohibitions separate from model and tool dispatch", fn() {
      // Arrange
      let terms =
        create_budget(MessageCap(NoPublications))
        |> add_cap(MessageCap(NoDeliveries))
      let settings = controls(terms)
      // Act
      let assert Ok(#(next, entries)) =
        start_model(
          create_ledger(RunId(nil)),
          job(max),
          settings,
          prices("empty"),
          allowances(15),
        )
      let assert Ok(_) = start_tool(next, AttemptId(nil), settings)
      // Assert
      entries
      |> should
      |> be_equal([])
      |> or_fail_with("Expected no model charge for message caps")
    }),
    it("refuse work on an unavailable policy", fn() {
      // Arrange
      let loader =
        OrganizationPolicy(problem(OwnershipLost), fn(_, cause) { Error(cause) })
      // Act
      let actual = check_scope(RunId(nil), loader, view(), actor("red"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with(
        "Expected accounting to refuse work on an unavailable policy",
      )
    }),
    it("refuse a policy returned for another organization", fn() {
      // Arrange
      let loader =
        OrganizationPolicy("blue", fn(_, other) {
          Ok(OrganizationLimits(other, []))
        })
      // Act
      let actual = check_scope(RunId(nil), loader, view(), actor("red"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(BudgetScopeMismatch)))
      |> or_fail_with(
        "Expected accounting to refuse a policy returned for another organization",
      )
    }),
    it("reject an inherited budget missing from the current policy", fn() {
      // Arrange
      let loader =
        OrganizationPolicy(Nil, fn(org, _) { Ok(OrganizationLimits(org, [])) })
      // Act
      let actual = check_scope(RunId(nil), loader, view(), actor("red"))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(BudgetScopeMismatch)))
      |> or_fail_with(
        "Expected accounting to reject an inherited budget missing from the current policy",
      )
    }),
    it("preserve the organization of a verified admission", fn() {
      // Arrange
      let red = new_account(actor("red"))
      let blue = scope("blue", nil, create_budget(ToolUseCap(1)))
      // Act
      let actual = admit_tool(red, AttemptId(nil), blue)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(BudgetScopeMismatch)))
      |> or_fail_with(
        "Expected accounting to preserve the organization of a verified admission",
      )
    }),
    it("reject a foreign attempt before looking up its receipt", fn() {
      // Arrange
      let red = reserved()
      // Act
      let actual =
        settle_usage(
          red,
          receipt(job(nil), "one", sample()),
          AttemptId(nil),
          ReturnInvalid,
          actor("blue"),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(unscoped_problem(BudgetScopeMismatch)))
      |> or_fail_with(
        "Expected accounting to reject a foreign attempt before looking up its receipt",
      )
    }),
    it("require a matching attempt in this organization", fn() {
      // Arrange
      let red = reserved()
      // Act
      let actual =
        settle_usage(
          red,
          receipt(job(nil), "one", sample()),
          AttemptId(max),
          ReturnInvalid,
          actor("red"),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(unscoped_problem(AttemptNotFound)))
      |> or_fail_with(
        "Expected accounting to require a matching attempt in this organization",
      )
    }),
    it("preserve exposure across independent roots", fn() {
      // Arrange
      let red = reserved()
      let next = scope("red", max, token_terms())
      // Act
      let actual =
        admit_request(red, job(max), next, prices("empty"), allowances(10))
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            Some(RunId(max)),
            None,
            BudgetReached(
              OrganizationScope(nil),
              TokenLimit(TotalTokens, 20, Reservation),
            ),
          )),
        ),
      )
      |> or_fail_with(
        "Expected accounting to preserve exposure across independent roots",
      )
    }),
    it("preserve a second root reservation on late settlement", fn() {
      // Arrange
      let red = reserved()
      let assert Ok(#(both, _)) =
        admit_request(
          red,
          job(max),
          scope("red", max, token_terms()),
          prices("empty"),
          allowances(5),
        )
      let paid = settled_account(both)
      // Act
      let actual = shared_balances(paid, nil)
      // Assert
      actual
      |> should
      |> be_equal([Balance(shared(), 10, 5, 0)])
      |> or_fail_with(
        "Expected accounting to preserve a second root reservation on late settlement",
      )
    }),
    it(
      "admit a second root after the original receipt releases unused coverage",
      fn() {
        // Arrange
        let paid = settled_account(reserved())
        let assert Ok(#(both, _)) =
          admit_request(
            paid,
            job(max),
            scope("red", max, token_terms()),
            prices("empty"),
            allowances(10),
          )
        // Act
        let actual = shared_balances(both, nil)
        // Assert
        actual
        |> should
        |> be_equal([Balance(shared(), 10, 10, 0)])
        |> or_fail_with(
          "Expected accounting to admit a second root after the original receipt releases unused coverage",
        )
      },
    ),
    it("avoid a second charge when the same usage returns", fn() {
      // Arrange
      let paid = settled_account(reserved())
      // Act
      let actual = settled_account(paid)
      // Assert
      actual
      |> should
      |> be_equal(paid)
      |> or_fail_with(
        "Expected accounting to avoid a second charge when the same usage returns",
      )
    }),
    it("retain the original root and covered amount", fn() {
      // Arrange
      let red = reserved()
      // Act
      let actual = original_record(red, AttemptId(nil))
      // Assert
      actual
      |> should
      |> be_equal(Some(#(RunId(nil), AwaitingReceipt([Covered(shared(), 15)]))))
      |> or_fail_with(
        "Expected accounting to retain the original root and covered amount",
      )
    }),
    it("keep unknown attempts out of the organization history", fn() {
      // Arrange
      let red = reserved()
      // Act
      let actual = original_record(red, AttemptId(max))
      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with(
        "Expected accounting to keep unknown attempts out of the organization history",
      )
    }),
    it("preserve the original organization budget terms", fn() {
      // Arrange
      let red = reserved()
      let changed = scope("red", nil, create_budget(RequestCap(2)))
      // Act
      let actual = admit_tool(red, AttemptId(max), changed)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(BudgetChanged(OrganizationScope(nil)))))
      |> or_fail_with(
        "Expected accounting to preserve the original organization budget terms",
      )
    }),
    it("prevent attempt reuse across roots of one organization", fn() {
      // Arrange
      let red = reserved()
      let target = scope("red", max, token_terms())
      // Act
      let actual = admit_tool(red, AttemptId(nil), target)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            Some(RunId(max)),
            None,
            AttemptConflict,
          )),
        ),
      )
      |> or_fail_with(
        "Expected accounting to prevent attempt reuse across roots of one organization",
      )
    }),
    it("charge a tool slot to the shared organization", fn() {
      // Arrange
      let budget = create_budget(ToolUseCap(1))
      let first = scope("red", max, budget)
      let assert Ok(red) =
        admit_tool(new_account(actor("red")), AttemptId(max), first)
      let next = scope("red", nil, budget)
      // Act
      let actual = admit_tool(red, AttemptId(nil), next)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(BudgetReached(OrganizationScope(nil), ToolUseLimit(1)))),
      )
      |> or_fail_with(
        "Expected accounting to charge a tool slot to the shared organization",
      )
    }),
    it("isolate identical attempt and budget IDs in another organization", fn() {
      // Arrange
      let red = reserved()
      let target = scope("blue", nil, token_terms())
      let assert Ok(#(blue, _)) =
        admit_request(
          new_account(actor("blue")),
          job(nil),
          target,
          prices("empty"),
          allowances(5),
        )
      // Act
      let actual = #(shared_balances(red, nil), shared_balances(blue, nil))
      // Assert
      actual
      |> should
      |> be_equal(
        #([Balance(shared(), 0, 15, 0)], [Balance(shared(), 0, 5, 0)]),
      )
      |> or_fail_with(
        "Expected accounting to isolate identical attempt and budget IDs in another organization",
      )
    }),
    it("count a repeated inherited organization declaration once", fn() {
      // Arrange
      let loader =
        OrganizationPolicy(token_terms(), fn(org, terms) {
          Ok(OrganizationLimits(org, [#(nil, terms)]))
        })
      let assert Ok(target) =
        check_scope(RunId(nil), loader, view(), actor("red"))
      let assert Ok(#(red, _)) =
        admit_request(
          new_account(actor("red")),
          job(nil),
          target,
          prices("empty"),
          allowances(15),
        )
      // Act
      let actual = shared_balances(red, nil)
      // Assert
      actual
      |> should
      |> be_equal([Balance(shared(), 0, 15, 0)])
      |> or_fail_with(
        "Expected accounting to count a repeated inherited organization declaration once",
      )
    }),
    it(
      "account for overlapping reported usage after a second root starts",
      fn() {
        // Arrange
        let limit = create_budget(TokenCap(ReportedSpend, OutputTokens, 5))
        let assert Ok(#(red, _)) =
          admit_request(
            new_account(actor("red")),
            job(nil),
            scope("red", nil, limit),
            prices("empty"),
            uncertain(),
          )
        let assert Ok(#(both, _)) =
          admit_request(
            red,
            job(max),
            scope("red", max, limit),
            prices("empty"),
            uncertain(),
          )
        let first = settled_account(both)
        let assert Ok(updated) =
          settle_usage(
            first,
            receipt(job(max), "two", sample()),
            AttemptId(max),
            ReturnInvalid,
            actor("red"),
          )
        // Act
        let actual = shared_balances(updated, nil)
        // Assert
        actual
        |> should
        |> be_equal([
          Balance(
            Meter(
              OrganizationScope(nil),
              0,
              TokenLimit(OutputTokens, 5, ReportedSpend),
            ),
            6,
            0,
            0,
          ),
        ])
        |> or_fail_with(
          "Expected accounting to account for overlapping reported usage after a second root starts",
        )
      },
    ),
    it(
      "reject conflicting terms for a single organization budget before starting a run",
      fn() {
        // Arrange
        let loader =
          OrganizationPolicy(token_terms(), fn(org, terms) {
            Ok(
              OrganizationLimits(org, [
                #(nil, terms),
                #(nil, create_budget(RequestCap(2))),
              ]),
            )
          })
        // Act
        let actual = check_scope(RunId(nil), loader, view(), actor("red"))
        // Assert
        actual
        |> should
        |> be_equal(Error(problem(BudgetChanged(OrganizationScope(nil)))))
        |> or_fail_with(
          "Expected accounting to reject conflicting terms for a single organization budget before starting a run",
        )
      },
    ),
    it("settle the original period after a different budget starts", fn() {
      // Arrange
      let current =
        OrganizationPolicy(token_terms(), fn(org, terms) {
          Ok(OrganizationLimits(org, [#(max, terms)]))
        })
      let assert Ok(updated) =
        check_scope(
          RunId(nil),
          current,
          controls(create_budget(RequestCap(2))),
          actor("red"),
        )
      let assert Ok(#(combined, _)) =
        admit_request(
          reserved(),
          job(max),
          updated,
          prices("empty"),
          allowances(15),
        )
      let paid = settled_account(combined)
      // Act
      let actual = #(shared_balances(paid, nil), shared_balances(paid, max))
      // Assert
      actual
      |> should
      |> be_equal(
        #([Balance(shared(), 10, 0, 0)], [
          Balance(
            Meter(
              OrganizationScope(max),
              0,
              TokenLimit(TotalTokens, 20, Reservation),
            ),
            0,
            15,
            0,
          ),
        ]),
      )
      |> or_fail_with(
        "Expected accounting to settle the original period after a different budget starts",
      )
    }),

    it("leave unused scopes empty", fn() {
      // Act
      let actual = check_usage(create_ledger(RunId(nil)), HelperScope(max))

      // Assert
      actual
      |> should
      |> be_equal([])
      |> or_fail_with("Expected the operation to leave unused scopes empty")
    }),
    it("distinguish an unknown attempt from an interrupted one", fn() {
      // Act
      let actual = get_record(create_ledger(RunId(nil)), AttemptId(nil))

      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with(
        "Expected the operation to distinguish an unknown attempt from an interrupted one",
      )
    }),
    it("retain an outstanding entry for every applicable token cap", fn() {
      // Act
      let actual = get_record(pending(), AttemptId(nil))

      // Assert
      actual
      |> should
      |> be_equal(
        Some(
          AwaitingReceipt([
            Covered(top(), 15),
            Unreported(child()),
            Covered(shared(), 15),
          ]),
        ),
      )
      |> or_fail_with(
        "Expected the operation to retain an outstanding entry for every applicable token cap",
      )
    }),
    it("record dispatches and exposure under every applicable owner", fn() {
      // Act
      let actual = balances(pending())

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          [
            Balance(dispatches(), 1, 0, 0),
            Balance(top(), 0, 15, 0),
            Balance(tools(), 0, 0, 0),
          ],
          [
            Balance(child(), 0, 0, 1),
            Balance(Meter(HelperScope(max), 1, RequestLimit(1)), 1, 0, 0),
            Balance(Meter(HelperScope(max), 2, ToolUseLimit(1)), 0, 0, 0),
          ],
          [Balance(shared(), 0, 15, 0)],
        ),
      )
      |> or_fail_with(
        "Expected the operation to record dispatches and exposure under every applicable owner",
      )
    }),
    it("settle the tree and child without spending proposed tool uses", fn() {
      // Act
      let actual = balances(paid(pending(), nil, "a", sample()))

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          [
            Balance(dispatches(), 1, 0, 0),
            Balance(top(), 10, 0, 0),
            Balance(tools(), 0, 0, 0),
          ],
          [
            Balance(child(), 3, 0, 0),
            Balance(Meter(HelperScope(max), 1, RequestLimit(1)), 1, 0, 0),
            Balance(Meter(HelperScope(max), 2, ToolUseLimit(1)), 0, 0, 0),
          ],
          [Balance(shared(), 10, 0, 0)],
        ),
      )
      |> or_fail_with(
        "Expected the operation to settle the tree and child without spending proposed tool uses",
      )
    }),
    it("correlate each admitted cap with the provider attempt", fn() {
      // Act
      let actual =
        start_model(
          create_ledger(RunId(nil)),
          job(nil),
          view(),
          prices("empty"),
          allowances(15),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          #(pending(), [
            BudgetEntry(top(), Reservation),
            BudgetEntry(child(), ReportedSpend),
            BudgetEntry(shared(), Reservation),
          ]),
        ),
      )
      |> or_fail_with(
        "Expected the operation to correlate each admitted cap with the provider attempt",
      )
    }),
    it("reserve room against other work in flight", fn() {
      // Act
      let actual =
        start_model(pending(), job(max), view(), prices("empty"), allowances(6))

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          problem(BudgetReached(
            TreeScope(RunId(nil)),
            TokenLimit(TotalTokens, 20, Reservation),
          )),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reserve room against other work in flight",
      )
    }),
    it("admit the exact remaining reservation after settlement", fn() {
      // Arrange
      let first = paid(pending(), nil, "a", sample())
      let assert Ok(#(next, _)) =
        start_model(
          first,
          job(max),
          controls(view().tree),
          prices("empty"),
          allowances(10),
        )

      // Act
      let actual = check_usage(next, TreeScope(RunId(nil)))

      // Assert
      actual
      |> should
      |> be_equal([
        Balance(dispatches(), 2, 0, 0),
        Balance(top(), 10, 10, 0),
        Balance(tools(), 0, 0, 0),
      ])
      |> or_fail_with(
        "Expected the operation to admit the exact remaining reservation after settlement",
      )
    }),
    it("reject a second attempt with an already committed identity", fn() {
      // Act
      let actual =
        start_model(
          pending(),
          job(nil),
          view(),
          prices("empty"),
          allowances(15),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(AttemptConflict)))
      |> or_fail_with(
        "Expected the operation to reject a second attempt with an already committed identity",
      )
    }),
    it("keep a tool attempt and a model attempt distinct", fn() {
      // Act
      let actual = start_tool(pending(), AttemptId(nil), view())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(AttemptConflict)))
      |> or_fail_with(
        "Expected the operation to keep a tool attempt and a model attempt distinct",
      )
    }),
    it("reject incompatible terms for a known budget scope", fn() {
      // Act
      let actual =
        start_model(
          pending(),
          job(max),
          controls(create_budget(RequestCap(5))),
          prices("empty"),
          allowances(15),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(BudgetChanged(TreeScope(RunId(nil))))))
      |> or_fail_with(
        "Expected the operation to reject incompatible terms for a known budget scope",
      )
    }),
    it("refuse an unproven token reservation", fn() {
      // Act
      let actual =
        start_model(
          create_ledger(RunId(nil)),
          job(nil),
          view(),
          prices("empty"),
          uncertain(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ExposureUnbounded)))
      |> or_fail_with(
        "Expected the operation to refuse an unproven token reservation",
      )
    }),
    it("refuse an untrustworthy negative upper bound", fn() {
      // Act
      let actual =
        start_model(
          create_ledger(RunId(nil)),
          job(nil),
          view(),
          prices("empty"),
          allowances(-1),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ExposureUnbounded)))
      |> or_fail_with(
        "Expected the operation to refuse an untrustworthy negative upper bound",
      )
    }),
    it("refuse unpriced monetary work before dispatch", fn() {
      // Act
      let actual =
        start_model(
          create_ledger(RunId(nil)),
          job(nil),
          controls(create_budget(CostCap(ReportedSpend, microdollars(1)))),
          prices("empty"),
          uncertain(),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          problem(PriceNotSet(scripted_model().provider, scripted_model().id)),
        ),
      )
      |> or_fail_with(
        "Expected the operation to refuse unpriced monetary work before dispatch",
      )
    }),
    it("refuse an unproven money reservation", fn() {
      // Act
      let actual =
        tree_budget(
          RunId(nil),
          priced_job(),
          controls(create_budget(CostCap(Reservation, microdollars(1)))),
          rates(),
          uncertain(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ExposureUnbounded)))
      |> or_fail_with(
        "Expected the operation to refuse an unproven money reservation",
      )
    }),
    it("record the tool attempt even when its result is lost", fn() {
      // Arrange
      let assert Ok(tool) = tool_dispatch(pending(), AttemptId(max), view())

      // Act
      let actual = get_record(tool, AttemptId(max))

      // Assert
      actual
      |> should
      |> be_equal(Some(ToolStarted))
      |> or_fail_with(
        "Expected the operation to record the tool attempt even when its result is lost",
      )
    }),
    it("charge the child tool start without consuming a model request", fn() {
      // Arrange
      let assert Ok(tool) = tool_dispatch(pending(), AttemptId(max), view())

      // Act
      let actual = balances(tool)

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          [
            Balance(dispatches(), 1, 0, 0),
            Balance(top(), 0, 15, 0),
            Balance(tools(), 1, 0, 0),
          ],
          [
            Balance(child(), 0, 0, 1),
            Balance(Meter(HelperScope(max), 1, RequestLimit(1)), 1, 0, 0),
            Balance(Meter(HelperScope(max), 2, ToolUseLimit(1)), 1, 0, 0),
          ],
          [Balance(shared(), 0, 15, 0)],
        ),
      )
      |> or_fail_with(
        "Expected the operation to charge the child tool start without consuming a model request",
      )
    }),
    it("refuse another tool after the last committed slot", fn() {
      // Arrange
      let assert Ok(tool) = tool_dispatch(pending(), AttemptId(max), view())

      // Act
      let actual = start_tool(tool, AttemptId(namespace_oid), view())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(BudgetReached(TreeScope(RunId(nil)), ToolUseLimit(1)))),
      )
      |> or_fail_with(
        "Expected the operation to refuse another tool after the last committed slot",
      )
    }),
    it(
      "inherit tree reservations and reported organization charges on a child attempt",
      fn() {
        // Arrange
        let rate =
          conversion(unit: "units", version: "v", convert: microdollars_to_int)
        let parent =
          controls(create_budget(CostCap(Reservation, microdollars(100))))
        let organization =
          OrganizationBudget(
            nil,
            create_budget(ConvertedCostCap(ReportedSpend, 200, rate)),
          )
        let lead = ResolvedControls(..parent, inherited: [organization])
        let assert Ok(#(book, _)) =
          tree_budget(RunId(nil), priced_job(), lead, rates(), allowances(15))
        let child =
          ResolvedControls(..lead, inherited: [
            HelperBudget(
              max,
              create_budget(ConvertedCostCap(Reservation, 200, rate)),
            ),
            ..lead.inherited
          ])
        let attempt = ModelAttempt(..priced_job(), id: AttemptId(max))
        let assert Ok(#(updated, _)) =
          start_model(book, attempt, child, rates(), allowances(15))

        // Act
        let actual = get_record(updated, attempt.id)

        // Assert
        actual
        |> should
        |> be_equal(
          Some(
            AwaitingReceipt([
              Covered(
                Meter(
                  TreeScope(RunId(nil)),
                  0,
                  CostLimit(microdollars(100), Reservation),
                ),
                15,
              ),
              Covered(
                Meter(
                  HelperScope(max),
                  0,
                  ConvertedCostLimit(200, "units", Reservation),
                ),
                15,
              ),
              Unreported(Meter(
                OrganizationScope(nil),
                0,
                ConvertedCostLimit(200, "units", ReportedSpend),
              )),
            ]),
          ),
        )
        |> or_fail_with(
          "Expected each inherited cap to keep its own mode after adding a helper budget",
        )
      },
    ),
    it(
      "inherit reported tree charges and organization reservations on a child attempt",
      fn() {
        // Arrange
        let rate =
          conversion(unit: "units", version: "v", convert: microdollars_to_int)
        let parent =
          controls(create_budget(CostCap(ReportedSpend, microdollars(100))))
        let organization =
          OrganizationBudget(
            nil,
            create_budget(ConvertedCostCap(Reservation, 200, rate)),
          )
        let lead = ResolvedControls(..parent, inherited: [organization])
        let assert Ok(#(book, _)) =
          tree_budget(RunId(nil), priced_job(), lead, rates(), allowances(15))
        let child =
          ResolvedControls(..lead, inherited: [
            HelperBudget(
              max,
              create_budget(ConvertedCostCap(ReportedSpend, 200, rate)),
            ),
            ..lead.inherited
          ])
        let attempt = ModelAttempt(..priced_job(), id: AttemptId(max))
        let assert Ok(#(updated, _)) =
          start_model(book, attempt, child, rates(), allowances(15))

        // Act
        let actual = get_record(updated, attempt.id)

        // Assert
        actual
        |> should
        |> be_equal(
          Some(
            AwaitingReceipt([
              Unreported(Meter(
                TreeScope(RunId(nil)),
                0,
                CostLimit(microdollars(100), ReportedSpend),
              )),
              Unreported(Meter(
                HelperScope(max),
                0,
                ConvertedCostLimit(200, "units", ReportedSpend),
              )),
              Covered(
                Meter(
                  OrganizationScope(nil),
                  0,
                  ConvertedCostLimit(200, "units", Reservation),
                ),
                15,
              ),
            ]),
          ),
        )
        |> or_fail_with(
          "Expected each inherited cap to keep its own mode after adding a helper budget",
        )
      },
    ),
    it("reject a different tree spending mode at the same amount", fn() {
      // Arrange
      let parent =
        controls(create_budget(CostCap(Reservation, microdollars(100))))
      let assert Ok(#(book, _)) =
        tree_budget(RunId(nil), priced_job(), parent, rates(), allowances(15))
      let changed =
        controls(create_budget(CostCap(ReportedSpend, microdollars(100))))
      let attempt = ModelAttempt(..priced_job(), id: AttemptId(max))

      // Act
      let actual = start_model(book, attempt, changed, rates(), allowances(15))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(BudgetChanged(TreeScope(RunId(nil))))))
      |> or_fail_with(
        "Changing just the mode cannot reinterpret an existing reservation",
      )
    }),
    it(
      "reject a replacement mode for the same converted organization amount",
      fn() {
        // Arrange
        let rate =
          conversion(unit: "units", version: "v", convert: microdollars_to_int)
        let parent = controls(create_budget(RequestCap(2)))
        let previous =
          OrganizationBudget(
            nil,
            create_budget(ConvertedCostCap(ReportedSpend, 200, rate)),
          )
        let original = ResolvedControls(..parent, inherited: [previous])
        let assert Ok(#(book, _)) =
          tree_budget(
            RunId(nil),
            priced_job(),
            original,
            rates(),
            allowances(15),
          )
        let changed =
          ResolvedControls(..parent, inherited: [
            OrganizationBudget(
              nil,
              create_budget(ConvertedCostCap(Reservation, 200, rate)),
            ),
          ])
        let attempt = ModelAttempt(..priced_job(), id: AttemptId(max))

        // Act
        let actual =
          start_model(book, attempt, changed, rates(), allowances(15))

        // Assert
        actual
        |> should
        |> be_equal(Error(problem(BudgetChanged(OrganizationScope(nil)))))
        |> or_fail_with(
          "A recovered run must retain the organization's original spending mode",
        )
      },
    ),
    it("avoid debiting an inherited scope twice when repeated", fn() {
      // Arrange
      let data = controls(create_budget(RequestCap(2)))
      let helper = HelperBudget(max, create_budget(RequestCap(1)))
      let settings = ResolvedControls(..data, inherited: [helper, helper])
      let assert Ok(#(book, _)) =
        tree_budget(
          RunId(nil),
          job(nil),
          settings,
          prices("empty"),
          uncertain(),
        )

      // Act
      let actual = check_usage(book, HelperScope(max))

      // Assert
      actual
      |> should
      |> be_equal([
        Balance(Meter(HelperScope(max), 0, RequestLimit(1)), 1, 0, 0),
      ])
      |> or_fail_with(
        "Expected the operation to avoid debiting an inherited scope twice when repeated",
      )
    }),
    it("reject conflicting inherited definitions in one proposed start", fn() {
      // Arrange
      let data = controls(create_budget(RequestCap(2)))
      let settings =
        ResolvedControls(..data, inherited: [
          HelperBudget(max, create_budget(RequestCap(1))),
          HelperBudget(max, create_budget(RequestCap(2))),
        ])

      // Act
      let actual =
        start_model(
          create_ledger(RunId(nil)),
          job(nil),
          settings,
          prices("empty"),
          uncertain(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(BudgetChanged(HelperScope(max)))))
      |> or_fail_with(
        "Expected the operation to reject conflicting inherited definitions in one proposed start",
      )
    }),
    it(
      "price disjoint categories and converted units on the pinned catalog",
      fn() {
        // Arrange
        let scope = TreeScope(RunId(nil))
        let conversion =
          conversion(unit: "units", version: "v", convert: fn(amount) {
            microdollars_to_int(amount) * 2
          })
        let terms =
          create_budget(CostCap(Reservation, microdollars(100)))
          |> add_cap(ConvertedCostCap(Reservation, 200, conversion))
          |> add_cap(CostCap(ReportedSpend, microdollars(50)))
          |> add_cap(ConvertedCostCap(ReportedSpend, 50, conversion))

        // Act
        let actual = check_usage(measured(terms), TreeScope(RunId(nil)))

        // Assert
        actual
        |> should
        |> be_equal([
          Balance(
            Meter(scope, 0, CostLimit(microdollars(100), Reservation)),
            66,
            0,
            0,
          ),
          Balance(
            Meter(scope, 1, ConvertedCostLimit(200, "units", Reservation)),
            132,
            0,
            0,
          ),
          Balance(
            Meter(scope, 2, CostLimit(microdollars(50), ReportedSpend)),
            66,
            0,
            0,
          ),
          Balance(
            Meter(scope, 3, ConvertedCostLimit(50, "units", ReportedSpend)),
            132,
            0,
            0,
          ),
        ])
        |> or_fail_with(
          "Expected the operation to price disjoint categories and converted units on the pinned catalog",
        )
      },
    ),
    it("surface every breached reservation and preserve actual usage", fn() {
      // Arrange
      let assert Ok(#(book, _)) =
        tree_budget(
          RunId(nil),
          job(nil),
          view(),
          prices("empty"),
          allowances(5),
        )
      let ledger = paid(book, nil, "a", sample())
      let model = scripted_model()
      let cost =
        usage_to_cost(
          sample(),
          prices("empty"),
          provider: model.provider,
          model: model.id,
        )

      // Act
      let actual = get_record(ledger, AttemptId(nil))

      // Assert
      actual
      |> should
      |> be_equal(
        Some(
          Reconciled(
            "a",
            sample(),
            cost,
            [Covered(top(), 5), Unreported(child()), Covered(shared(), 5)],
            [Breach(top(), 5, 10), Breach(shared(), 5, 10)],
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to surface every breached reservation and preserve actual usage",
      )
    }),
    it("retain category charges separately from total tokens", fn() {
      // Arrange
      let scope = TreeScope(RunId(nil))
      let terms =
        token_budget(100, mode: Reservation)
        |> add_cap(TokenCap(ReportedSpend, InputTokens, 100))
        |> add_cap(TokenCap(Reservation, OutputTokens, 100))
        |> add_cap(TokenCap(ReportedSpend, CacheReadTokens, 100))
        |> add_cap(TokenCap(Reservation, CacheWriteTokens, 100))

      // Act
      let actual = check_usage(measured(terms), TreeScope(RunId(nil)))

      // Assert
      actual
      |> should
      |> be_equal([
        Balance(
          Meter(scope, 0, TokenLimit(TotalTokens, 100, Reservation)),
          10,
          0,
          0,
        ),
        Balance(
          Meter(scope, 1, TokenLimit(InputTokens, 100, ReportedSpend)),
          4,
          0,
          0,
        ),
        Balance(
          Meter(scope, 2, TokenLimit(OutputTokens, 100, Reservation)),
          3,
          0,
          0,
        ),
        Balance(
          Meter(scope, 3, TokenLimit(CacheReadTokens, 100, ReportedSpend)),
          1,
          0,
          0,
        ),
        Balance(
          Meter(scope, 4, TokenLimit(CacheWriteTokens, 100, Reservation)),
          2,
          0,
          0,
        ),
      ])
      |> or_fail_with(
        "Expected the operation to retain category charges separately from total tokens",
      )
    }),
    it("expose overlapping reported usage above the cap", fn() {
      // Arrange
      let data = controls(token_budget(12, mode: ReportedSpend))
      let assert Ok(#(one, _)) =
        tree_budget(RunId(nil), job(nil), data, prices("empty"), uncertain())
      let assert Ok(#(both, _)) =
        start_model(one, job(max), data, prices("empty"), uncertain())
      let paid = both |> paid(max, "b", sample()) |> paid(nil, "a", sample())

      // Act
      let actual = check_usage(paid, TreeScope(RunId(nil)))

      // Assert
      actual
      |> should
      |> be_equal([
        Balance(
          Meter(
            TreeScope(RunId(nil)),
            0,
            TokenLimit(TotalTokens, 12, ReportedSpend),
          ),
          20,
          0,
          0,
        ),
      ])
      |> or_fail_with(
        "Expected the operation to expose overlapping reported usage above the cap",
      )
    }),
    it("refuse further reported work once the budget has been reached", fn() {
      // Arrange
      let data = controls(token_budget(12, mode: ReportedSpend))
      let assert Ok(#(one, _)) =
        tree_budget(RunId(nil), job(nil), data, prices("empty"), uncertain())
      let assert Ok(#(both, _)) =
        start_model(one, job(max), data, prices("empty"), uncertain())
      let paid = both |> paid(max, "b", sample()) |> paid(nil, "a", sample())

      // Act
      let actual =
        start_model(
          paid,
          job(namespace_url),
          data,
          prices("empty"),
          uncertain(),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          problem(BudgetReached(
            TreeScope(RunId(nil)),
            TokenLimit(TotalTokens, 12, ReportedSpend),
          )),
        ),
      )
      |> or_fail_with(
        "Expected the operation to refuse further reported work once the budget has been reached",
      )
    }),
    it("refuse to reuse one provider receipt across attempts", fn() {
      // Arrange
      let first = paid(pending(), nil, "a", sample())
      let assert Ok(#(second, _)) =
        start_model(
          first,
          job(max),
          controls(view().tree),
          prices("empty"),
          allowances(10),
        )

      // Act
      let actual =
        apply_receipt(
          second,
          receipt(job(max), "a", sample()),
          attempt: AttemptId(max),
          on_invalid: ReturnInvalid,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ReceiptConflict)))
      |> or_fail_with(
        "Expected the operation to refuse to reuse one provider receipt across attempts",
      )
    }),
    it("keep independent receipts without provider message identities", fn() {
      // Arrange
      let first = paid(pending(), nil, "", sample())
      let assert Ok(#(second, _)) =
        start_model(
          first,
          job(max),
          controls(view().tree),
          prices("empty"),
          allowances(10),
        )

      // Act
      let actual =
        check_usage(paid(second, max, "", sample()), TreeScope(RunId(nil)))

      // Assert
      actual
      |> should
      |> be_equal([
        Balance(dispatches(), 2, 0, 0),
        Balance(top(), 20, 0, 0),
        Balance(tools(), 0, 0, 0),
      ])
      |> or_fail_with(
        "Expected the operation to keep independent receipts without provider message identities",
      )
    }),
    it("accept an identical late report exactly once", fn() {
      // Arrange
      let book = paid(pending(), nil, "a", sample())

      // Act
      let actual =
        apply_receipt(
          book,
          receipt(job(nil), "a", sample()),
          attempt: AttemptId(nil),
          on_invalid: ReturnInvalid,
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(book))
      |> or_fail_with(
        "Expected the operation to accept an identical late report exactly once",
      )
    }),
    it("reject a second report with different usage", fn() {
      // Arrange
      let book = paid(pending(), nil, "a", sample())

      // Act
      let actual =
        apply_receipt(
          book,
          receipt(job(nil), "a", Usage(..sample(), requests: 2)),
          attempt: AttemptId(nil),
          on_invalid: ReturnInvalid,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ReceiptConflict)))
      |> or_fail_with(
        "Expected the operation to reject a second report with different usage",
      )
    }),
    it("reject a second report with a different message", fn() {
      // Arrange
      let book = paid(pending(), nil, "a", sample())

      // Act
      let actual =
        apply_receipt(
          book,
          receipt(job(nil), "b", sample()),
          attempt: AttemptId(nil),
          on_invalid: ReturnInvalid,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ReceiptConflict)))
      |> or_fail_with(
        "Expected the operation to reject a second report with a different message",
      )
    }),
    it("reject a model receipt for an unknown attempt", fn() {
      // Act
      let actual =
        apply_receipt(
          pending(),
          receipt(job(nil), "a", sample()),
          attempt: AttemptId(max),
          on_invalid: ReturnInvalid,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(AttemptNotFound)))
      |> or_fail_with(
        "Expected the operation to reject a model receipt for an unknown attempt",
      )
    }),
    it("reject a receipt for a tool start", fn() {
      // Arrange
      let assert Ok(book) = tool_dispatch(pending(), AttemptId(max), view())

      // Act
      let actual =
        apply_receipt(
          book,
          receipt(job(nil), "a", sample()),
          attempt: AttemptId(max),
          on_invalid: ReturnInvalid,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(AttemptNotFound)))
      |> or_fail_with(
        "Expected the operation to reject a receipt for a tool start",
      )
    }),
    it("reject a mismatched reference", fn() {
      // Arrange
      let report =
        ModelReceipt(..receipt(job(nil), "a", sample()), reference: "different")

      // Act
      let actual =
        apply_receipt(
          pending(),
          report,
          attempt: AttemptId(nil),
          on_invalid: ReturnInvalid,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with("Expected the operation to reject a mismatched reference")
    }),
    it("reject a mismatched provider", fn() {
      // Arrange
      let report =
        ModelReceipt(..receipt(job(nil), "a", sample()), provider: "different")

      // Act
      let actual =
        apply_receipt(
          pending(),
          report,
          attempt: AttemptId(nil),
          on_invalid: ReturnInvalid,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with("Expected the operation to reject a mismatched provider")
    }),
    it("reject a mismatched model id", fn() {
      // Arrange
      let report =
        ModelReceipt(..receipt(job(nil), "a", sample()), model_id: "different")

      // Act
      let actual =
        apply_receipt(
          pending(),
          report,
          attempt: AttemptId(nil),
          on_invalid: ReturnInvalid,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with("Expected the operation to reject a mismatched model id")
    }),
    it("reject negative input tokens without a correction", fn() {
      // Arrange
      let report = receipt(job(nil), "a", Usage(..sample(), input_tokens: -1))

      // Act
      let actual =
        apply_receipt(
          pending(),
          report,
          attempt: AttemptId(nil),
          on_invalid: ReturnInvalid,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(InvalidUsage)))
      |> or_fail_with(
        "Expected the operation to reject negative input tokens without a correction",
      )
    }),
    it("reject negative output tokens without a correction", fn() {
      // Arrange
      let report = receipt(job(nil), "a", Usage(..sample(), output_tokens: -1))

      // Act
      let actual =
        apply_receipt(
          pending(),
          report,
          attempt: AttemptId(nil),
          on_invalid: ReturnInvalid,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(InvalidUsage)))
      |> or_fail_with(
        "Expected the operation to reject negative output tokens without a correction",
      )
    }),
    it("reject negative cache read tokens without a correction", fn() {
      // Arrange
      let report =
        receipt(job(nil), "a", Usage(..sample(), cache_read_tokens: -1))

      // Act
      let actual =
        apply_receipt(
          pending(),
          report,
          attempt: AttemptId(nil),
          on_invalid: ReturnInvalid,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(InvalidUsage)))
      |> or_fail_with(
        "Expected the operation to reject negative cache read tokens without a correction",
      )
    }),
    it("reject negative cache write tokens without a correction", fn() {
      // Arrange
      let report =
        receipt(job(nil), "a", Usage(..sample(), cache_write_tokens: -1))

      // Act
      let actual =
        apply_receipt(
          pending(),
          report,
          attempt: AttemptId(nil),
          on_invalid: ReturnInvalid,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(InvalidUsage)))
      |> or_fail_with(
        "Expected the operation to reject negative cache write tokens without a correction",
      )
    }),
    it("reject negative requests without a correction", fn() {
      // Arrange
      let report = receipt(job(nil), "a", Usage(..sample(), requests: -1))

      // Act
      let actual =
        apply_receipt(
          pending(),
          report,
          attempt: AttemptId(nil),
          on_invalid: ReturnInvalid,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(InvalidUsage)))
      |> or_fail_with(
        "Expected the operation to reject negative requests without a correction",
      )
    }),
    it("reject negative tool uses without a correction", fn() {
      // Arrange
      let report = receipt(job(nil), "a", Usage(..sample(), tool_uses: -1))

      // Act
      let actual =
        apply_receipt(
          pending(),
          report,
          attempt: AttemptId(nil),
          on_invalid: ReturnInvalid,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(InvalidUsage)))
      |> or_fail_with(
        "Expected the operation to reject negative tool uses without a correction",
      )
    }),
    it("preserve the invalid report alongside verified usage", fn() {
      // Arrange
      let raw = Usage(..sample(), input_tokens: -1)
      let report = receipt(job(nil), "a", raw)
      let model = scripted_model()
      let cost =
        usage_to_cost(
          sample(),
          prices("empty"),
          provider: model.provider,
          model: model.id,
        )
      let policy =
        VerifyUsage(fn(id, original) {
          case #(id, original) == #(AttemptId(nil), report) {
            True -> Ok(sample())
            False -> Error(problem(OwnershipLost))
          }
        })
      let assert Ok(#(verified, _)) =
        reconcile_usage(
          pending(),
          report,
          attempt: AttemptId(nil),
          on_invalid: policy,
        )

      // Act
      let actual = get_record(verified, AttemptId(nil))

      // Assert
      actual
      |> should
      |> be_equal(
        Some(
          Reconciled(
            "a",
            raw,
            cost,
            [Covered(top(), 15), Unreported(child()), Covered(shared(), 15)],
            [],
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to preserve the invalid report alongside verified usage",
      )
    }),
    it("retain a failed verification cause", fn() {
      // Arrange
      let raw = Usage(..sample(), input_tokens: -1)
      let report = receipt(job(nil), "a", raw)

      // Act
      let actual =
        apply_receipt(
          pending(),
          report,
          attempt: AttemptId(nil),
          on_invalid: VerifyUsage(fn(_, _) { Error(problem(OwnershipLost)) }),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with(
        "Expected the operation to retain a failed verification cause",
      )
    }),
    it("refuse invalid replacement counts", fn() {
      // Arrange
      let raw = Usage(..sample(), input_tokens: -1)
      let report = receipt(job(nil), "a", raw)

      // Act
      let actual =
        apply_receipt(
          pending(),
          report,
          attempt: AttemptId(nil),
          on_invalid: VerifyUsage(fn(_, _) { Ok(raw) }),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(InvalidUsage)))
      |> or_fail_with(
        "Expected the operation to refuse invalid replacement counts",
      )
    }),
    it(
      "accept verified evidence later without running verification twice",
      fn() {
        // Arrange
        let raw = Usage(..sample(), input_tokens: -1)
        let report = receipt(job(nil), "a", raw)
        let assert Ok(verified) =
          apply_receipt(
            pending(),
            report,
            attempt: AttemptId(nil),
            on_invalid: VerifyUsage(fn(_, _) { Ok(sample()) }),
          )

        // Act
        let actual =
          apply_receipt(
            verified,
            receipt(job(nil), "a", sample()),
            attempt: AttemptId(nil),
            on_invalid: ReturnInvalid,
          )

        // Assert
        actual
        |> should
        |> be_equal(Ok(verified))
        |> or_fail_with(
          "Expected the operation to accept verified evidence later without running verification twice",
        )
      },
    ),
    it("retain a reservation when the original report cannot settle", fn() {
      // Arrange
      let raw = Usage(..sample(), input_tokens: -1)
      let report = receipt(job(nil), "a", raw)
      let book = pending()
      let assert Error(_) =
        apply_receipt(
          book,
          report,
          attempt: AttemptId(nil),
          on_invalid: ReturnInvalid,
        )

      // Act
      let actual = get_record(book, AttemptId(nil))

      // Assert
      actual
      |> should
      |> be_equal(
        Some(
          AwaitingReceipt([
            Covered(top(), 15),
            Unreported(child()),
            Covered(shared(), 15),
          ]),
        ),
      )
      |> or_fail_with(
        "Expected the operation to retain a reservation when the original report cannot settle",
      )
    }),
    it("commit a scripted response once in every applicable scope", fn() {
      // Arrange
      let report = receipt(job(nil), "a", sample())
      let entries = [
        BudgetEntry(top(), Reservation),
        BudgetEntry(child(), ReportedSpend),
        BudgetEntry(shared(), Reservation),
      ]

      // Act
      let actual =
        exchange(create_ledger(RunId(nil)), nil, view(), Ok(report.response))

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Recorded(ModelReceived(entries, report)),
          paid(pending(), nil, "a", sample()),
          [Received(job(nil).request), Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected the operation to commit a scripted response once in every applicable scope",
      )
    }),
    it(
      "keep all dispatched exposure after the provider connection breaks",
      fn() {
        // Act
        let actual =
          exchange(
            create_ledger(RunId(nil)),
            nil,
            view(),
            Error(ConnectionFailed("lost")),
          ).1

        // Assert
        actual
        |> should
        |> be_equal(pending())
        |> or_fail_with(
          "Expected the operation to keep all dispatched exposure after the provider connection breaks",
        )
      },
    ),
    it("leave a script untouched when the child refuses the request", fn() {
      // Arrange
      let reply = Ok(receipt(job(max), "b", sample()).response)
      let book = paid(pending(), nil, "a", Usage(1, 1, 0, 0, 1, 0))

      // Act
      let actual = exchange(book, max, view(), reply)

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Recorded(
            BudgetRefused(
              problem(BudgetReached(HelperScope(max), RequestLimit(1))),
            ),
          ),
          book,
          [Closed([Exchange(job(max).request, reply)])],
        ),
      )
      |> or_fail_with(
        "Expected the operation to leave a script untouched when the child refuses the request",
      )
    }),
    it(
      "refuse a second dispatch after a lost receipt without sending anything",
      fn() {
        // Arrange
        let data = controls(create_budget(RequestCap(1)))
        let #(_, book, _) =
          exchange(
            create_ledger(RunId(nil)),
            nil,
            data,
            Error(ConnectionFailed("lost")),
          )
        let reply = Ok(receipt(job(max), "b", sample()).response)

        // Act
        let actual = exchange(book, max, data, reply)

        // Assert
        actual
        |> should
        |> be_equal(
          #(
            Recorded(
              BudgetRefused(
                problem(BudgetReached(TreeScope(RunId(nil)), RequestLimit(1))),
              ),
            ),
            book,
            [Closed([Exchange(job(max).request, reply)])],
          ),
        )
        |> or_fail_with(
          "Expected the operation to refuse a second dispatch after a lost receipt without sending anything",
        )
      },
    ),
    it(
      "preserve the hold until valid evidence can replace an invalid report",
      fn() {
        // Arrange
        let raw = Usage(..sample(), input_tokens: -1)
        let report = receipt(job(nil), "a", raw)
        let book = pending()
        let assert Error(_) =
          apply_receipt(
            book,
            report,
            attempt: AttemptId(nil),
            on_invalid: ReturnInvalid,
          )

        // Act
        let actual = paid(book, nil, "a", sample())

        // Assert
        actual
        |> should
        |> be_equal(paid(pending(), nil, "a", sample()))
        |> or_fail_with(
          "Expected the operation to preserve the hold until valid evidence can replace an invalid report",
        )
      },
    ),
    it("keep valid usage independent of the correction callback", fn() {
      // Arrange
      let report = receipt(job(nil), "a", sample())

      // Act
      let actual =
        apply_receipt(
          pending(),
          report,
          attempt: AttemptId(nil),
          on_invalid: VerifyUsage(fn(_, _) { Error(problem(OwnershipLost)) }),
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(paid(pending(), nil, "a", sample())))
      |> or_fail_with(
        "Expected the operation to keep valid usage independent of the correction callback",
      )
    }),
    it(
      "recover the original record when a corrected report is redelivered",
      fn() {
        // Arrange
        let raw = Usage(..sample(), input_tokens: -1)
        let report = receipt(job(nil), "a", raw)
        let assert Ok(verified) =
          apply_receipt(
            pending(),
            report,
            attempt: AttemptId(nil),
            on_invalid: VerifyUsage(fn(_, _) { Ok(sample()) }),
          )

        // Act
        let actual =
          apply_receipt(
            verified,
            report,
            attempt: AttemptId(nil),
            on_invalid: VerifyUsage(fn(_, _) { Error(problem(OwnershipLost)) }),
          )

        // Assert
        actual
        |> should
        |> be_equal(Ok(verified))
        |> or_fail_with(
          "Expected the operation to recover the original record when a corrected report is redelivered",
        )
      },
    ),
    it("refuse a child tool before debiting an available tree slot", fn() {
      // Arrange
      let data =
        ResolvedControls(..controls(create_budget(ToolUseCap(2))), inherited: [
          HelperBudget(max, create_budget(ToolUseCap(1))),
        ])
      let assert Ok(book) =
        tool_dispatch(create_ledger(RunId(nil)), AttemptId(nil), data)

      // Act
      let actual = start_tool(book, AttemptId(max), data)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(BudgetReached(HelperScope(max), ToolUseLimit(1)))),
      )
      |> or_fail_with(
        "Expected the operation to refuse a child tool before debiting an available tree slot",
      )
    }),
    it(
      "expose a failed converted bound with the original price in the record",
      fn() {
        // Arrange
        let conversion =
          conversion(unit: "units", version: "v", convert: fn(amount) {
            microdollars_to_int(amount) * 2
          })
        let terms =
          create_budget(ConvertedCostCap(Reservation, 200, conversion))
        let meter =
          Meter(
            TreeScope(RunId(nil)),
            0,
            ConvertedCostLimit(200, "units", Reservation),
          )
        let cost =
          usage_to_cost(sample(), rates(), provider: "example", model: "demo")

        // Act
        let actual = get_record(measured(terms), AttemptId(nil))

        // Assert
        actual
        |> should
        |> be_equal(
          Some(
            Reconciled("priced", sample(), cost, [Covered(meter, 100)], [
              Breach(meter, 100, 132),
            ]),
          ),
        )
        |> or_fail_with(
          "Expected the operation to expose a failed converted bound with the original price in the record",
        )
      },
    ),
  ])
}

fn controls(tree: Budget) -> ResolvedControls(Uuid) {
  ResolvedControls(apply_limits(create_limits(), create_limits()), tree, [])
}

fn view() -> ResolvedControls(Uuid) {
  let tree =
    create_budget(RequestCap(2))
    |> add_cap(TokenCap(Reservation, TotalTokens, 20))
    |> add_cap(ToolUseCap(1))
  let helper =
    create_budget(TokenCap(ReportedSpend, OutputTokens, 5))
    |> add_cap(RequestCap(1))
    |> add_cap(ToolUseCap(1))
  let group = create_budget(TokenCap(Reservation, TotalTokens, 20))
  ResolvedControls(..controls(tree), inherited: [
    HelperBudget(max, helper),
    OrganizationBudget(nil, group),
  ])
}

fn job(id: Uuid) -> ModelAttempt {
  let model = scripted_model()
  ModelAttempt(AttemptId(id), ModelRequest(..request([]), model:))
}

fn priced_job() -> ModelAttempt {
  let model = Model(..scripted_model(), provider: "example", id: "demo")
  ModelAttempt(AttemptId(nil), ModelRequest(..request([]), model:))
}

fn allowances(amount: Int) -> Bounds {
  Bounds(
    fn(_, _) { Some(microdollars(amount)) },
    fn(_, _, _) { Some(amount) },
    fn(_, _) { Some(amount) },
  )
}

fn uncertain() -> Bounds {
  Bounds(fn(_, _) { None }, fn(_, _, _) { None }, fn(_, _) { None })
}

fn problem(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(Some(RunId(nil)), None, reason))
}

fn top() -> Meter {
  Meter(TreeScope(RunId(nil)), 1, TokenLimit(TotalTokens, 20, Reservation))
}

fn child() -> Meter {
  Meter(HelperScope(max), 0, TokenLimit(OutputTokens, 5, ReportedSpend))
}

fn shared() -> Meter {
  Meter(OrganizationScope(nil), 0, TokenLimit(TotalTokens, 20, Reservation))
}

fn dispatches() -> Meter {
  Meter(TreeScope(RunId(nil)), 0, RequestLimit(2))
}

fn tools() -> Meter {
  Meter(TreeScope(RunId(nil)), 2, ToolUseLimit(1))
}

fn sample() -> Usage {
  Usage(4, 3, 2, 1, 1, 2)
}

fn receipt(
  attempt: ModelAttempt,
  message: String,
  usage: Usage,
) -> ModelReceipt {
  let model = attempt.request.model
  ModelReceipt(
    attempt.request.reference,
    model.provider,
    model.id,
    create_text_reply("private", message_id: message, usage:),
  )
}

fn pending() -> Ledger {
  let assert Ok(#(book, _)) =
    tree_budget(RunId(nil), job(nil), view(), prices("empty"), allowances(15))
  book
}

fn paid(book: Ledger, id: Uuid, message: String, usage: Usage) -> Ledger {
  let assert Ok(next) =
    apply_receipt(
      book,
      receipt(job(id), message, usage),
      attempt: AttemptId(id),
      on_invalid: ReturnInvalid,
    )
  next
}

fn balances(book: Ledger) {
  #(
    check_usage(book, TreeScope(RunId(nil))),
    check_usage(book, HelperScope(max)),
    check_usage(book, OrganizationScope(nil)),
  )
}

fn measured(terms: Budget) -> Ledger {
  let assert Ok(#(ledger, _)) =
    tree_budget(
      RunId(nil),
      priced_job(),
      controls(terms),
      rates(),
      allowances(100),
    )
  let assert Ok(done) =
    apply_receipt(
      ledger,
      receipt(priced_job(), "priced", sample()),
      attempt: AttemptId(nil),
      on_invalid: ReturnInvalid,
    )
  done
}

fn exchange(
  book: Ledger,
  id: Uuid,
  settings: ResolvedControls(Uuid),
  reply: Result(ModelResponse, ProviderFailure),
) -> #(AttemptResult(Meter), Ledger, List(ScriptEvent)) {
  let attempt = job(id)
  let events = new_subject()
  let stored = new_subject()
  send(stored, book)
  let #(script, provider) =
    scenario([Exchange(attempt.request, reply)], events, fn(_) {
      capabilities()
    })
  let gate =
    Admission(
      fn(_) { Ok(Nil) },
      fn(proposed, _) { apply_admission(stored, proposed, settings) },
      fn(start, _, outcome) {
        case outcome {
          ModelReceived(_, report) -> {
            let current = receive_forever(stored)
            let assert Ok(next) =
              apply_receipt(
                current,
                report,
                attempt: start.id,
                on_invalid: ReturnInvalid,
              )
            send(stored, next)
            Ok(Nil)
          }
          _ -> Ok(Nil)
        }
      },
    )
  let result = run_attempt(attempt, provider, gate, events: new_subject())
  finish_fixture(script)
  #(result, receive_forever(stored), load_script_events(events))
}

fn apply_admission(
  stored: Subject(Ledger),
  proposed: ModelAttempt,
  settings: ResolvedControls(Uuid),
) -> Result(List(BudgetEntry(Meter)), Error(AgentError)) {
  let current = receive_forever(stored)
  case
    start_model(current, proposed, settings, prices("empty"), allowances(15))
  {
    Ok(#(updated, entries)) -> {
      send(stored, updated)
      Ok(entries)
    }
    Error(reason) -> {
      send(stored, current)
      Error(reason)
    }
  }
}

fn actor(organization: String) -> Actor {
  Actor(ForPerson(Principal("lee", organization, [])), [])
}

fn scope(
  organization: String,
  root: Uuid,
  terms: Budget,
) -> OrganizationControls {
  let policy =
    OrganizationPolicy(terms, fn(org, current) {
      Ok(OrganizationLimits(org, [#(nil, current)]))
    })
  let assert Ok(target) =
    check_scope(
      RunId(root),
      policy,
      controls(create_budget(RequestCap(2))),
      actor(organization),
    )
  target
}

fn token_terms() -> Budget {
  create_budget(TokenCap(Reservation, TotalTokens, 20))
}

fn reserved() -> OrganizationLedger {
  let red = new_account(actor("red"))
  let assert Ok(#(updated, _)) =
    admit_request(
      red,
      job(nil),
      scope("red", nil, token_terms()),
      prices("empty"),
      allowances(15),
    )
  updated
}

fn settled_account(account: OrganizationLedger) -> OrganizationLedger {
  let assert Ok(paid) =
    settle_usage(
      account,
      receipt(job(nil), "one", sample()),
      AttemptId(nil),
      ReturnInvalid,
      actor("red"),
    )
  paid
}

fn unscoped_problem(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, reason))
}
