import dream_agent/question.{type Question, FormQuestion, get_form_definition}
import gleam/json.{to_string}
import gleam/option.{type Option, None, Some}

pub fn render_form(question: Question) -> Option(String) {
  case question {
    FormQuestion(_, form) -> Some(to_string(get_form_definition(form)))
    _ -> None
  }
}
