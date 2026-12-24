import dream_agent/accounting.{
  type Bounds, type Ledger, type Meter, create_ledger, start_model,
}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RunId}
import dream_agent/limit.{type ResolvedControls}
import dream_agent/provider.{type BudgetEntry, type ModelAttempt}
import dream_agent/usage.{type Prices}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}

pub fn tree_budget(
  root: RunId,
  attempt: ModelAttempt,
  controls: ResolvedControls(Uuid),
  prices: Prices,
  bounds: Bounds,
) -> Result(#(Ledger, List(BudgetEntry(Meter))), Error(AgentError)) {
  create_ledger(root)
  |> start_model(attempt, controls, prices, bounds)
}
