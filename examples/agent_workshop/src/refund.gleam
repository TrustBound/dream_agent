//// Replay a review and reconcile an earlier write without sending another refund.

import connection.{type Backend}
import dream_access.{Actor, ForPerson, Principal}
import dream_agent/action.{
  ActionRef, ActionRevision, Inconclusive, LookupContext, Observed,
}
import dream_agent/agent.{output}
import dream_agent/decision.{
  type ApprovalRequest, ApprovalReceipt, ApprovalWriter, Decision,
  DecisionVersion, ReviewedAction, approval, save_approval, to_person,
}
import dream_agent/goal.{
  Achieved, Assessment, EvidenceRef, NotAssessed, PartiallyAchieved,
  RequirementRef, RequirementResult, Unknown, Unmet,
}
import dream_agent/history.{create_denial}
import dream_agent/identity.{DecisionId}
import dream_agent/schema.{build_schema, field, integer_schema, string_schema}
import dream_agent/tool.{Returned, ToolFailure, run_lookup, set_action_status}
import dream_agent/turn.{create_state}
import dream_uuid.{v4}
import gleam/list.{contains, find}
import gleam/option.{None, Some}
import gleam/result.{map_error, try}
import workshop.{
  type Problem, Rejected, Unexpected, assistant, finish, get_arguments,
  print_result, run_command, text,
}

/// Select the records available during recovery.
pub type Scenario {
  /// A different amount now awaits review.
  Revised
  /// The payment status cannot be verified.
  MissingReceipt
  /// The payment succeeded and notification failed.
  EmailFailed
  /// Both requirements have receipts.
  Confirmed
}

type Refund {
  Refund(order_id: String, amount_cents: Int)
}

type Receipt {
  Receipt(
    action: action.ActionRef,
    revision: action.ActionRevision,
    evidence: goal.EvidenceRef,
  )
}

/// Run the refund example with command-line input.
///
/// ```gleam
/// import refund
///
/// pub fn example() {
///   refund.main()
/// }
/// ```
pub fn main() -> Nil {
  run_command(run_scenario)
}

/// Check approval and collect evidence for both requirements.
///
/// ```gleam
/// import refund
///
/// pub fn example(backend) {
///   refund.reconcile(backend, refund.EmailFailed)
/// }
/// ```
pub fn reconcile(
  backend: Backend,
  scenario: Scenario,
) -> Result(goal.Assessment, Problem) {
  let state =
    assistant(
      backend,
      "intake",
      "Extract the requested order ID and amount in integer cents. Do not approve or issue a payment.",
    )
    |> output(refund_schema())
    |> create_state(
      input: "Please refund five dollars for order B7.",
      reference: "intake",
    )
  use details <- try(
    finish(state, backend, fn(_) {
      Ok(text("{\"order_id\":\"B7\",\"amount_cents\":500}"))
    }),
  )
  use Nil <- try(require_match(details))
  let action = ReviewedAction(ActionRef(v4()), ActionRevision(v4()))
  let view =
    Decision(
      DecisionId(v4()),
      DecisionVersion(v4()),
      "shop",
      Some(to_person("sam")),
      Some(action),
      details,
    )
  let current = get_current(scenario, view, action)
  let reviewer = Principal("sam", "shop", ["refund reviewer"])
  let writer = ApprovalWriter(current, save_review)
  use _receipt <- try(
    approval(view)
    |> save_approval(writer, by: reviewer)
    |> map_error(Rejected("The refund changed. Request a fresh review.", _)),
  )
  // Reconstruct the destination after the original worker lost its acknowledgement.
  let ledger = get_ledger(scenario, action)
  let context =
    LookupContext(
      Actor(ForPerson(reviewer), []),
      action.revision,
      "reconciliation",
    )
  let payment =
    tool.tool(
      name: "refund",
      description: "Refund an order",
      input: refund_schema(),
      run: refuse_write,
    )
    |> set_action_status(read: find_receipt)
  let observed = run_lookup(payment, action.reference, context, ledger)
  assess_lookup(observed, scenario)
}

fn run_scenario(backend) {
  case get_arguments() {
    ["revised"] -> report(backend, Revised)
    ["unknown"] -> report(backend, MissingReceipt)
    ["failed-email"] -> report(backend, EmailFailed)
    ["confirmed"] -> report(backend, Confirmed)
    _ ->
      print_result(
        Error(Unexpected("Supply revised, unknown, failed-email or confirmed.")),
      )
  }
}

fn report(backend, scenario) {
  case reconcile(backend, scenario) {
    Error(reason) -> print_result(Error(reason))
    Ok(Assessment(Achieved, ..)) ->
      print_result(Ok("Achieved — refund and email confirmed."))
    Ok(Assessment(PartiallyAchieved, ..)) ->
      print_result(Ok("Partially achieved — refund confirmed, email failed."))
    Ok(_) ->
      print_result(Ok("Unknown — check the payment record before acting."))
  }
}

fn refund_schema() {
  use order <- field("order_id", string_schema(), "Order reference")
  use cents <- field("amount_cents", integer_schema(), "Amount in cents")
  build_schema(Refund(order, cents))
}

fn assess_lookup(observed, scenario) {
  case observed {
    Returned(Observed(evidence)) -> Ok(assess(evidence, scenario))
    Returned(Inconclusive(_)) ->
      Ok(
        Assessment(
          Unknown,
          [
            RequirementResult(RequirementRef(v4()), Unknown, []),
            RequirementResult(RequirementRef(v4()), NotAssessed, []),
          ],
          [],
        ),
      )
    _ -> Error(Unexpected("Payment status unavailable."))
  }
}

// A local snapshot stands in for a locked decision and live membership.
fn save_review(
  current: decision.Decision(Refund),
  reviewer: dream_access.Principal,
  request: ApprovalRequest,
) {
  let shown = request.snapshot
  let valid =
    #(
      shown,
      current.assigned_to,
      current.organization,
      contains(reviewer.roles, "refund reviewer"),
    )
    == #(
      Decision(..current, details: Nil),
      Some(to_person(reviewer.id)),
      reviewer.organization,
      True,
    )
  case valid {
    True -> Ok(ApprovalReceipt(request, v4(), None))
    False -> Error(create_denial("Stale or unauthorized review"))
  }
}

fn refuse_write(_, _, _) {
  Error(ToolFailure("This recovery worker cannot issue refunds."))
}

fn find_receipt(
  reference,
  context: action.LookupContext,
  ledger: List(Receipt),
) {
  let matches =
    find(ledger, fn(row) {
      #(row.action, row.revision) == #(reference, context.revision)
    })
  case matches {
    Ok(row) -> Ok(Observed([row.evidence]))
    Error(Nil) -> Ok(Inconclusive([]))
  }
}

fn assess(payment, scenario) {
  let #(overall, email) = case scenario {
    Confirmed -> #(Achieved, Achieved)
    _ -> #(PartiallyAchieved, Unmet)
  }
  let delivery = EvidenceRef(v4())
  Assessment(
    overall,
    [
      RequirementResult(RequirementRef(v4()), Achieved, payment),
      RequirementResult(RequirementRef(v4()), email, [delivery]),
    ],
    [delivery, ..payment],
  )
}

fn get_current(scenario, view, action: decision.ReviewedAction) {
  case scenario {
    Revised ->
      Decision(
        ..view,
        version: DecisionVersion(v4()),
        action: Some(ReviewedAction(action.reference, ActionRevision(v4()))),
        details: Refund("B7", 700),
      )
    _ -> view
  }
}

fn get_ledger(scenario, action: decision.ReviewedAction) {
  case scenario {
    MissingReceipt -> []
    _ -> [Receipt(action.reference, action.revision, EvidenceRef(v4()))]
  }
}

fn require_match(proposed) {
  case proposed == Refund("B7", 500) {
    True -> Ok(Nil)
    False ->
      Error(Unexpected(
        "The proposal does not match the reviewed order and amount.",
      ))
  }
}
