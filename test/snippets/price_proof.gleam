import dream_agent/usage.{type Price, has_nonnegative_rates}

pub fn price_proof(price: Price) -> Bool {
  has_nonnegative_rates(price)
}
