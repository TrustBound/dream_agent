import dream_agent/money.{microdollars, microdollars_to_int}

pub fn exact() -> Int {
  microdollars(1250) |> microdollars_to_int()
  // -> 1250
}
