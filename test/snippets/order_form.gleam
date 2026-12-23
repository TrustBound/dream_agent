import dream_agent/error.{type AgentError}
import dream_agent/question.{type Question, create_form_question}
import dream_agent/schema.{build_schema, field, integer_schema}
import dream_errors.{type Error}

pub fn order_form() -> Result(Question, Error(AgentError)) {
  let schema = {
    use number <- field("order", integer_schema(), "Order number")
    build_schema(number)
  }
  create_form_question(schema, message: "Which order?")
}
