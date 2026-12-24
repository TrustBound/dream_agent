import dream_agent/accounting.{type Balance, type Ledger, get_balances}
import dream_agent/limit.{type BudgetScope}

pub fn check_usage(ledger: Ledger, scope: BudgetScope) -> List(Balance) {
  get_balances(ledger, scope)
}
