//// Drive an accepted request through public admission. The closing script
//// event exposes whether a request reached the adapter, even on mismatches.

import dream_access.{Principal, create_agent_ref}
import dream_agent/accounting.{
  type Meter, type Record, AwaitingReceipt, Bounds, Meter, Unreported,
  create_ledger, get_record, start_model,
}
import dream_agent/action.{AttemptId}
import dream_agent/agent.{type AgentBinding, agent, create_binding, model}
import dream_agent/anthropic_test.{request}
import dream_agent/config.{
  type Controls, Pin, add_agent, add_provider, create_config, create_controls,
  set_defaults, validate_config,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{
  type Run, type RunStore, type Submission, ReaderId, Run, RunAudience, RunStore,
  SharedOrder, create_request, set_input, start_run,
}
import dream_agent/goal.{Assessment, NotAssessed}
import dream_agent/identity.{
  type RunId, DefinitionVersion, RunId, RunVersion, SessionId,
}
import dream_agent/limit.{
  type Budget, type InheritedBudget, type ResolvedControls, ConvertedCostCap,
  CostCap, HelperBudget, OrganizationBudget, ReportedSpend, RequestCap,
  Reservation, TokenCap, TokenLimit, ToolUseCap, TotalTokens, TreeScope,
  create_budget,
}
import dream_agent/mock_model.{
  type Exchange, type ScriptEvent, Closed, Exchange, Received, create_text_reply,
}
import dream_agent/money.{conversion, dollars, microdollars_to_int}
import dream_agent/outcome.{Automatic, BudgetNotSet, PriceNotSet, Running}
import dream_agent/provider.{
  type AttemptResult, type BudgetEntry, type ModelAttempt, type Provider,
  Admission, BudgetEntry, BudgetRefused, ModelAttempt, ModelReceipt,
  ModelReceived, ModelRequest, Recorded, run_attempt,
}
import dream_agent/usage.{Usage, prices}
import dream_errors.{type Error}
import dream_uuid.{type Uuid, max, nil}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
import script_support.{load_script_events}
import snippets/adapter.{capabilities}
import snippets/finish_fixture.{finish_fixture}
import snippets/registered.{text_definition}
import snippets/scenario.{scenario}
import snippets/scripted_model.{scripted_model}

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}

pub fn tests() -> TestSuite {
  describe("Budget and price preflight", [
    it("keep the provider untouched when there is no tree budget", fn() {
      // Act
      let actual = run_preflight(create_controls(), None, [])

      // Assert
      actual
      |> should
      |> be_equal(missing())
      |> or_fail_with(
        "Expected the operation to keep the provider untouched when there is no tree budget",
      )
    }),
    it("refuse a missing tree even with an organization allowance", fn() {
      // Act
      let actual =
        run_preflight(create_controls(), None, [OrganizationBudget(max, cost())])

      // Assert
      actual
      |> should
      |> be_equal(missing())
      |> or_fail_with(
        "Expected the operation to refuse a missing tree even with an organization allowance",
      )
    }),
    it("refuse a missing tree even with a helper budget", fn() {
      // Act
      let actual =
        run_preflight(create_controls(), None, [
          HelperBudget(nil, create_budget(RequestCap(2))),
        ])

      // Assert
      actual
      |> should
      |> be_equal(missing())
      |> or_fail_with(
        "Expected the operation to refuse a missing tree even with a helper budget",
      )
    }),
    it("refuse an unpriced model for an inherited application cost cap", fn() {
      // Act
      let actual =
        run_preflight(config.set_budget(create_controls(), cost()), None, [])

      // Assert
      actual
      |> should
      |> be_equal(unpriced())
      |> or_fail_with(
        "Expected the operation to refuse an unpriced model for an inherited application cost cap",
      )
    }),
    it("refuse a run cost cap with no price", fn() {
      // Act
      let actual = run_preflight(create_controls(), Some(cost()), [])

      // Assert
      actual
      |> should
      |> be_equal(unpriced())
      |> or_fail_with(
        "Expected the operation to refuse a run cost cap with no price",
      )
    }),
    it("refuse an unpriced converted amount before computing a bound", fn() {
      // Act
      let actual = run_preflight(create_controls(), Some(converted()), [])

      // Assert
      actual
      |> should
      |> be_equal(unpriced())
      |> or_fail_with(
        "Expected the operation to refuse an unpriced converted amount before computing a bound",
      )
    }),
    it("check the helper cost cap independently of a request allowance", fn() {
      // Act
      let actual =
        run_preflight(create_controls(), Some(create_budget(RequestCap(2))), [
          HelperBudget(max, cost()),
        ])

      // Assert
      actual
      |> should
      |> be_equal(unpriced())
      |> or_fail_with(
        "Expected the operation to check the helper cost cap independently of a request allowance",
      )
    }),
    it(
      "check the organization conversion independently of a run allowance",
      fn() {
        // Act
        let actual =
          run_preflight(create_controls(), Some(create_budget(ToolUseCap(2))), [
            OrganizationBudget(max, converted()),
          ])

        // Assert
        actual
        |> should
        |> be_equal(unpriced())
        |> or_fail_with(
          "Expected the operation to check the organization conversion independently of a run allowance",
        )
      },
    ),
    it(
      "refuse a request whose monetary override replaces a nonmonetary default",
      fn() {
        // Act
        let actual =
          run_preflight(
            config.set_budget(create_controls(), create_budget(RequestCap(3))),
            Some(cost()),
            [],
          )

        // Assert
        actual
        |> should
        |> be_equal(unpriced())
        |> or_fail_with(
          "Expected the operation to refuse a request whose monetary override replaces a nonmonetary default",
        )
      },
    ),
    it("dispatch without a price for a request budget", fn() {
      // Arrange
      let request = expected().expected
      let assert Ok(reply) = expected().reply
      let report =
        ModelReceipt(
          request.reference,
          request.model.provider,
          request.model.id,
          reply,
        )

      // Act
      let actual =
        run_preflight(create_controls(), Some(create_budget(RequestCap(2))), [])

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(Recorded(ModelReceived([], report))), Some(AwaitingReceipt([])), [
          Received(request),
          Closed([]),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to dispatch without a price for a request budget",
      )
    }),
    it("dispatch without a price for a tool budget", fn() {
      // Arrange
      let request = expected().expected
      let assert Ok(reply) = expected().reply
      let report =
        ModelReceipt(
          request.reference,
          request.model.provider,
          request.model.id,
          reply,
        )

      // Act
      let actual =
        run_preflight(create_controls(), Some(create_budget(ToolUseCap(2))), [])

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(Recorded(ModelReceived([], report))), Some(AwaitingReceipt([])), [
          Received(request),
          Closed([]),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to dispatch without a price for a tool budget",
      )
    }),
    it(
      "honor a token-only override of a priced budget without requiring a price",
      fn() {
        // Arrange
        let request = expected().expected
        let assert Ok(reply) = expected().reply
        let report =
          ModelReceipt(
            request.reference,
            request.model.provider,
            request.model.id,
            reply,
          )
        let meter =
          Meter(
            TreeScope(RunId(nil)),
            0,
            TokenLimit(TotalTokens, 4, ReportedSpend),
          )

        // Act
        let actual =
          run_preflight(
            config.set_budget(create_controls(), cost()),
            Some(create_budget(TokenCap(ReportedSpend, TotalTokens, 4))),
            [],
          )

        // Assert
        actual
        |> should
        |> be_equal(
          #(
            Ok(
              Recorded(ModelReceived(
                [BudgetEntry(meter, ReportedSpend)],
                report,
              )),
            ),
            Some(AwaitingReceipt([Unreported(meter)])),
            [Received(request), Closed([])],
          ),
        )
        |> or_fail_with(
          "Expected the operation to honor a token-only override of a priced budget without requiring a price",
        )
      },
    ),
  ])
}

fn binding() -> AgentBinding(Nil, String, String) {
  agent(name: "worker")
  |> model(scripted_model())
  |> create_binding(reference: create_agent_ref(nil))
}

fn expected() -> Exchange {
  let request = ModelRequest(..request([]), model: scripted_model())
  Exchange(
    request,
    Ok(create_text_reply(
      "done",
      message_id: "reply",
      usage: Usage(2, 1, 0, 0, 1, 0),
    )),
  )
}

fn cost() -> Budget {
  create_budget(CostCap(ReportedSpend, dollars(5)))
}

fn converted() -> Budget {
  let rate =
    conversion(unit: "credits", version: "v", convert: microdollars_to_int)
  create_budget(ConvertedCostCap(Reservation, 500, rate))
}

fn unpriced() {
  let model = scripted_model()
  let error =
    agent_error_to_dream_error(AgentError(
      Some(RunId(nil)),
      None,
      PriceNotSet(model.provider, model.id),
    ))
  #(Ok(Recorded(BudgetRefused(error))), None, [Closed([expected()])])
}

fn missing() {
  let error = agent_error_to_dream_error(AgentError(None, None, BudgetNotSet))
  #(Error(error), None, [Closed([expected()])])
}

fn run_preflight(
  defaults: Controls,
  selected: Option(Budget),
  inherited: List(InheritedBudget(Uuid)),
) -> #(
  Result(AttemptResult(Meter), Error(AgentError)),
  Option(Record),
  List(ScriptEvent),
) {
  let observations = new_subject()
  let #(script, adapter) =
    scenario([expected()], observations, fn(_) { capabilities() })
  let journal = new_subject()
  let result = run_dispatch(adapter, defaults, selected, inherited, journal)
  send(journal, None)
  let record = receive_forever(journal)
  finish_fixture(script)
  #(result, record, load_script_events(observations))
}

fn run_dispatch(
  adapter: Provider,
  defaults: Controls,
  selected: Option(Budget),
  inherited: List(InheritedBudget(Uuid)),
  journal: Subject(Option(Record)),
) -> Result(AttemptResult(Meter), Error(AgentError)) {
  let starts = new_subject()
  let store = commands(adapter, defaults, starts, inherited)
  let ready = create_request(agent: binding()) |> set_input("hello")
  let request = case selected {
    None -> ready
    Some(budget) -> execution.set_budget(ready, budget)
  }
  use id <- try(start_run(request, store, by: Principal("lee", "studio", [])))
  let controls = receive_forever(starts)
  let attempt = ModelAttempt(AttemptId(max), expected().expected)
  let gate =
    Admission(
      fn(_) { Ok(Nil) },
      fn(proposed, _) { apply_admission(proposed, id, controls, journal) },
      fn(_, _, _) { Ok(Nil) },
    )
  let result = run_attempt(attempt, adapter, gate, events: new_subject())
  Ok(result)
}

fn commands(
  adapter: Provider,
  defaults: Controls,
  starts: Subject(ResolvedControls(Uuid)),
  inherited: List(InheritedBudget(Uuid)),
) -> RunStore(Subject(ResolvedControls(Uuid)), Nil, String, String) {
  let assert Ok(registry) =
    create_config()
    |> add_provider(adapter)
    |> add_agent(binding(), definition: text_definition(DefinitionVersion("v")))
    |> set_defaults(defaults)
    |> validate_config
  RunStore(
    starts,
    registry,
    None,
    None,
    fn(_, _, _) { panic as "Lookup during fresh input" },
    fn(_, _, _) { panic as "Lookup during unkeyed input" },
    fn(_, _, _) { Ok(inherited) },
    store_start,
    fn(_, _, _) { panic as "Read during acceptance" },
    fn(_, _, _) { panic as "Manual step during acceptance" },
    fn(_, _, _, _) { panic as "Wait during acceptance" },
  )
}

fn store_start(
  starts: Subject(ResolvedControls(Uuid)),
  submission: Submission(Nil, String, String),
) -> Result(Run, Error(AgentError)) {
  send(starts, submission.controls)
  Ok(Run(
    RunId(nil),
    RunVersion(max),
    Automatic,
    SessionId(nil),
    SharedOrder,
    Pin(create_agent_ref(nil), submission.version),
    submission.command.by.organization,
    Running,
    None,
    Assessment(NotAssessed, [], []),
    [],
    RunAudience(ReaderId("studio", "lee"), []),
  ))
}

fn apply_admission(
  attempt: ModelAttempt,
  run: RunId,
  controls: ResolvedControls(Uuid),
  journal: Subject(Option(Record)),
) -> Result(List(BudgetEntry(Meter)), Error(AgentError)) {
  let bounds =
    Bounds(fn(_, _) { None }, fn(_, _, _) { None }, fn(_, _) { None })
  use started <- try(start_model(
    create_ledger(run),
    attempt,
    controls,
    prices("unpriced"),
    bounds,
  ))
  send(journal, get_record(started.0, attempt.id))
  Ok(started.1)
}
