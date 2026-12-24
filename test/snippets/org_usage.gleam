import dream_access.{type Actor}
import dream_agent/accounting.{
  type Balance, type Correction, type OrganizationLedger, type Record,
  apply_organization_receipt, get_organization_balances, get_organization_record,
}
import dream_agent/action.{type AttemptId}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RunId}
import dream_agent/provider.{type ModelReceipt}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/option.{type Option}

pub fn settle_usage(
  account: OrganizationLedger,
  receipt: ModelReceipt,
  id: AttemptId,
  policy: Correction,
  actor: Actor,
) -> Result(OrganizationLedger, Error(AgentError)) {
  apply_organization_receipt(
    account,
    receipt,
    attempt: id,
    on_invalid: policy,
    by: actor,
  )
}

pub fn shared_balances(
  account: OrganizationLedger,
  budget: Uuid,
) -> List(Balance) {
  get_organization_balances(account, budget)
}

pub fn original_record(
  account: OrganizationLedger,
  attempt: AttemptId,
) -> Option(#(RunId, Record)) {
  get_organization_record(account, attempt)
}
