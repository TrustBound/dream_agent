import dream_agent/accounting.{
  type Correction, type Ledger, type Record, apply_receipt, get_record,
}
import dream_agent/action.{type AttemptId}
import dream_agent/error.{type AgentError}
import dream_agent/provider.{type ModelReceipt}
import dream_errors.{type Error}
import gleam/option.{type Option}
import gleam/result.{try}

pub fn reconcile_usage(
  ledger: Ledger,
  receipt: ModelReceipt,
  attempt id: AttemptId,
  on_invalid policy: Correction,
) -> Result(#(Ledger, Option(Record)), Error(AgentError)) {
  use updated <- try(apply_receipt(
    ledger,
    receipt,
    attempt: id,
    on_invalid: policy,
  ))
  Ok(#(updated, get_record(updated, id)))
}
