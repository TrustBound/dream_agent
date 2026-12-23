import dream_agent/schema.{integer_schema}
import dream_agent/turn.{type State, create_input_state}

pub fn order_question(reference reference: String) -> State(Nil, Int) {
  create_input_state(
    question: "Which order?",
    answer: integer_schema(),
    reference:,
  )
}
