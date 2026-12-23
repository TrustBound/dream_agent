import dream_agent/schema.{
  type Schema, add_optional_field, build_schema, field, integer_schema,
  string_schema,
}
import gleam/option.{type Option}

pub type RefundInput {
  RefundInput(order_id: String, amount_cents: Int, note: Option(String))
}

pub fn refund_input() -> Schema(RefundInput) {
  use order_id <- field("order_id", string_schema(), "The order to refund")
  use amount_cents <- field("amount_cents", integer_schema(), "Amount in cents")
  use note <- add_optional_field(
    "note",
    string_schema(),
    "Shown to the approver",
  )
  build_schema(RefundInput(order_id:, amount_cents:, note:))
}
