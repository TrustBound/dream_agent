import dream_agent/accounting.{
  type Bounds, type Meter, type OrganizationControls, type OrganizationLedger,
  start_organization_model, start_organization_tool,
}
import dream_agent/action.{type AttemptId}
import dream_agent/error.{type AgentError}
import dream_agent/provider.{type BudgetEntry, type ModelAttempt}
import dream_agent/usage.{type Prices}
import dream_errors.{type Error}

pub fn admit_request(
  account: OrganizationLedger,
  attempt: ModelAttempt,
  controls: OrganizationControls,
  prices: Prices,
  bounds: Bounds,
) -> Result(#(OrganizationLedger, List(BudgetEntry(Meter))), Error(AgentError)) {
  start_organization_model(account, attempt, controls, prices, bounds)
}

pub fn admit_tool(
  account: OrganizationLedger,
  attempt: AttemptId,
  controls: OrganizationControls,
) -> Result(OrganizationLedger, Error(AgentError)) {
  start_organization_tool(account, attempt, controls)
}
