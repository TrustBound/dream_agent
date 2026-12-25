import dream_access.{type Principal}
import dream_agent/decision.{
  type ApprovalReceipt, type ApprovalWriter, type Decision, ThisRun, approval,
  save_approval, set_standing_rule_scope,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn approve_run(
  reviewed: Decision(details),
  runtime: ApprovalWriter(connection),
  lead: Principal,
) -> Result(ApprovalReceipt, Error(AgentError)) {
  approval(reviewed)
  |> set_standing_rule_scope(ThisRun)
  |> save_approval(runtime, by: lead)
}

pub fn approve_once(
  reviewed: Decision(details),
  runtime: ApprovalWriter(connection),
  lead: Principal,
) -> Result(ApprovalReceipt, Error(AgentError)) {
  approval(reviewed) |> save_approval(runtime, by: lead)
}
