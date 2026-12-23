import dream_agent/money.{add_cost, cents, dollars, format_dollars}

pub fn total() -> String {
  dollars(1) |> add_cost(cents(25)) |> format_dollars()
  // -> "$1.25"
}
