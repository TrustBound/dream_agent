import dream_agent/error.{type AgentError}
import dream_agent/schema.{build_schema, field, integer_schema, parse_input}
import dream_errors.{type Error}

pub fn answers() -> Result(Int, Error(AgentError)) {
  let schema = {
    use amount <- field("amount_cents", integer_schema(), "Amount in cents")
    build_schema(amount)
  }
  parse_input("{\"amount_cents\":250}", using: schema)
}
