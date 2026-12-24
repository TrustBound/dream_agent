import dream_agent/accounting.{type Bounds, type TokenBounds, build_bounds}
import dream_agent/money.{type Conversion, type Microdollars}
import dream_agent/provider.{type ModelAttempt}
import dream_agent/usage.{type Prices}
import gleam/option.{type Option}

pub fn bound_attempt(
  measure: fn(ModelAttempt) -> TokenBounds,
  fees: fn(ModelAttempt, Prices) -> Option(List(Microdollars)),
  verified: fn(Conversion) -> Bool,
) -> Bounds {
  build_bounds(tokens: measure, charges: fees, is_nondecreasing: verified)
}
