import dream_agent/money.{
  type ConvertedCost, type Microdollars, apply_conversion, conversion,
  microdollars, microdollars_to_int,
}

pub fn credits() -> ConvertedCost {
  let rate =
    conversion(unit: "credits", version: "2026-11", convert: cost_to_credits)
  apply_conversion(microdollars(25_000), rate)
  // -> ConvertedCost(2, "credits", "2026-11")
}

fn cost_to_credits(cost: Microdollars) -> Int {
  microdollars_to_int(cost) / 10_000
}
