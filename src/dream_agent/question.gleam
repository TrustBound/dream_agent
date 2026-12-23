//// Questions collect data without granting permission.
//// Use an external sign-in flow for credentials. No constructor opens a URL.

import dream_access.{type Matcher}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  type InputFault, type PathPart, DuplicateChoice, Field, Index,
  MultipleSelections, RepeatedSelection, SchemaFault, UnknownChoice,
}
import dream_agent/outcome.{
  AnswerInvalid, ConfigInvalid, IncompatibleAnswer, InvalidStepReply,
}
import dream_agent/schema.{
  type Schema, add_optional_field, boolean_schema, build_schema, field,
  form_to_json, list_schema, parse_input, string_schema,
}
import dream_errors.{type Error}
import gleam/json.{type Json, to_string}
import gleam/list.{try_fold}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
import gleam/set.{type Set, contains, insert, new}
import gleam/time/duration.{type Duration}

/// Display data for a model or application question.
pub type Choice {
  /// A selection uses its label. Preview content is untrusted.
  Choice(label: String, description: String, preview: Option(String))
}

/// Use the same schema for presenting a form and interpreting its answer.
pub opaque type FormSchema {
  /// A checked object layout paired with the original typed reader.
  FormSchema(
    definition: Json,
    check: fn(Json) -> Result(Nil, Error(AgentError)),
  )
}

/// A request for information. The harness checks the recipient and content.
pub type Question {
  /// An explicit selection mode accompanies the offered labels.
  ChoiceQuestion(
    header: String,
    question: String,
    options: List(Choice),
    multi_select: Bool,
  )
  /// Only a checked form can be displayed.
  FormQuestion(message: String, form: FormSchema)
  /// An external interaction, with no secret values in the reply.
  OpenUrlQuestion(message: String, url: String)
}

/// An answer is data. Never use a response as evidence of authorization.
pub type Answer {
  /// A selection from the question and any free-text alternative.
  ChoiceAnswer(selected: List(String), other: Option(String))
  /// The values supplied for a checked object layout.
  FormAnswer(values: Json)
  /// Acknowledgement of opening the link, not evidence of success.
  UrlOpened
  /// The respondent chose not to answer.
  Declined
}

/// A fallback explicitly supplied by the application.
pub type TimedAnswer {
  /// Only apply to a still-open question of the same version.
  TimedAnswer(after: Duration, answer: Answer)
}

/// Settings for a question tool or a question supplied by the harness.
pub opaque type QuestionPolicy {
  /// There is no fallback unless the application requests one.
  QuestionPolicy(reviewer: Matcher, fallback: Option(TimedAnswer))
}

/// A proposal for the harness to present to an eligible respondent.
pub type QuestionRequest {
  /// Authenticate the respondent and validate the answer against this question.
  QuestionRequest(
    question: Question,
    answered_by: Matcher,
    fallback: Option(TimedAnswer),
  )
}

/// Specify who may provide data. This has no effect on tool authority.
///
/// ### Register a question tool with an explicit fallback <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/survey.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Matcher}
/// import dream_agent/question.{Declined, create_question_policy, set_answer_after}
/// import dream_agent/tool.{type Tool, create_question_tool}
/// import gleam/time/duration.{type Duration}
///
/// pub fn survey(respondent: Matcher, delay: Duration) -> Tool(services) {
///   create_question_policy(answered_by: respondent)
///   |> set_answer_after(after: delay, with: Declined)
///   |> create_question_tool
/// }
/// ```
pub fn create_question_policy(answered_by reviewer: Matcher) -> QuestionPolicy {
  QuestionPolicy(reviewer, None)
}

/// Set an explicit delay and answer for a question only. The opening
/// operation checks the supplied answer against the proposed question.
///
/// ### Register a question tool with an explicit fallback <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/survey.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Matcher}
/// import dream_agent/question.{Declined, create_question_policy, set_answer_after}
/// import dream_agent/tool.{type Tool, create_question_tool}
/// import gleam/time/duration.{type Duration}
///
/// pub fn survey(respondent: Matcher, delay: Duration) -> Tool(services) {
///   create_question_policy(answered_by: respondent)
///   |> set_answer_after(after: delay, with: Declined)
///   |> create_question_tool
/// }
/// ```
pub fn set_answer_after(
  policy: QuestionPolicy,
  after delay: Duration,
  with answer: Answer,
) -> QuestionPolicy {
  QuestionPolicy(..policy, fallback: Some(TimedAnswer(delay, answer)))
}

/// Prepare an application-defined form using a single source of field types.
///
/// ### Build a checked form <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/order_form.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/question.{type Question, create_form_question}
/// import dream_agent/schema.{build_schema, field, integer_schema}
/// import dream_errors.{type Error}
///
/// pub fn order_form() -> Result(Question, Error(AgentError)) {
///   let schema = {
///     use number <- field("order", integer_schema(), "Order number")
///     build_schema(number)
///   }
///   create_form_question(schema, message: "Which order?")
/// }
/// ```
pub fn create_form_question(
  schema: Schema(value),
  message message: String,
) -> Result(Question, Error(AgentError)) {
  use definition <- try(form_to_json(schema))
  // The stored callback binds the reader used to produce the displayed form.
  let form =
    FormSchema(definition, fn(values) { validate_values(values, schema) })
  Ok(FormQuestion(message, form))
}

/// Return the checked fields for the renderer.
///
/// ### Render the original fields <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/render_form.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/question.{type Question, FormQuestion, get_form_definition}
/// import gleam/json.{to_string}
/// import gleam/option.{type Option, None, Some}
///
/// pub fn render_form(question: Question) -> Option(String) {
///   case question {
///     FormQuestion(_, form) -> Some(to_string(get_form_definition(form)))
///     _ -> None
///   }
/// }
/// ```
pub fn get_form_definition(form: FormSchema) -> Json {
  form.definition
}

/// Describe the choice question a model may propose. The responding user,
/// any fallback and all authority remain outside the model arguments.
///
/// ### Read a choice proposal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/choice_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/question.{type Question, choice_schema}
/// import dream_agent/schema.{parse_input}
/// import dream_errors.{type Error}
///
/// pub fn choice_input(raw: String) -> Result(Question, Error(AgentError)) {
///   parse_input(raw, using: choice_schema())
/// }
/// ```
pub fn choice_schema() -> Schema(Question) {
  use header <- field("header", string_schema(), "Question heading")
  use question <- field("question", string_schema(), "What to ask")
  use options <- field(
    "options",
    list_schema(option_schema()),
    "Choices to display",
  )
  use multiple <- field(
    "multi_select",
    boolean_schema(),
    "Allow multiple selections",
  )
  build_schema(ChoiceQuestion(header, question, options, multiple))
}

/// Check a proposed question and any fallback before queuing it.
/// This function never starts a timer or contacts a respondent.
///
/// ### Present an application question without a fallback <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/present_question.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Matcher}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/question.{
///   type Question, type QuestionRequest, build_question_request,
///   create_question_policy,
/// }
/// import dream_errors.{type Error}
///
/// pub fn present_question(
///   question: Question,
///   respondent: Matcher,
/// ) -> Result(QuestionRequest, Error(AgentError)) {
///   build_question_request(
///     question,
///     create_question_policy(answered_by: respondent),
///   )
/// }
/// ```
pub fn build_question_request(
  question: Question,
  policy: QuestionPolicy,
) -> Result(QuestionRequest, Error(AgentError)) {
  use labels <- try(get_labels(question))
  use Nil <- try(validate_fallback(policy.fallback, question, labels))
  Ok(QuestionRequest(question, policy.reviewer, policy.fallback))
}

/// Validate data against its original question. No permissions change.
///
/// ### Validate the supplied data <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_response.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/question.{
///   type Answer, type Question, FormAnswer, validate_answer,
/// }
/// import dream_errors.{type Error}
/// import gleam/json.{type Json}
///
/// pub fn check_response(
///   question: Question,
///   values: Json,
/// ) -> Result(Answer, Error(AgentError)) {
///   validate_answer(question, FormAnswer(values))
/// }
/// ```
pub fn validate_answer(
  question: Question,
  answer: Answer,
) -> Result(Answer, Error(AgentError)) {
  use labels <- try(get_labels(question))
  use Nil <- try(validate_response(question, answer, labels))
  Ok(answer)
}

fn option_schema() -> Schema(Choice) {
  use label <- field("label", string_schema(), "Selection label")
  use description <- field(
    "description",
    string_schema(),
    "Meaning of this choice",
  )
  use preview <- add_optional_field("preview", string_schema(), "Preview text")
  build_schema(Choice(label, description, preview))
}

fn validate_values(
  values: Json,
  schema: Schema(value),
) -> Result(Nil, Error(AgentError)) {
  use _value <- try(parse_input(to_string(values), using: schema))
  Ok(Nil)
}

fn get_labels(question: Question) -> Result(Set(String), Error(AgentError)) {
  case question {
    ChoiceQuestion(_, _, choices, _) -> try_fold(choices, new(), add_label)
    _ -> Ok(new())
  }
}

fn add_label(
  labels: Set(String),
  choice: Choice,
) -> Result(Set(String), Error(AgentError)) {
  case contains(labels, choice.label) {
    True ->
      Error(
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ConfigInvalid(DuplicateChoice(choice.label)),
        )),
      )
    False -> Ok(insert(labels, choice.label))
  }
}

fn validate_fallback(
  fallback: Option(TimedAnswer),
  question: Question,
  labels: Set(String),
) -> Result(Nil, Error(AgentError)) {
  case fallback {
    None -> Ok(Nil)
    Some(timed) -> validate_response(question, timed.answer, labels)
  }
}

fn validate_response(
  question: Question,
  answer: Answer,
  labels: Set(String),
) -> Result(Nil, Error(AgentError)) {
  case question, answer {
    _, Declined -> Ok(Nil)
    OpenUrlQuestion(_, _), UrlOpened -> Ok(Nil)
    FormQuestion(_, form), FormAnswer(values) -> form.check(values)
    ChoiceQuestion(_, _, _, multiple), ChoiceAnswer(selected, other) ->
      validate_selection(selected, other, multiple, labels)
    _, _ ->
      Error(
        agent_error_to_dream_error(AgentError(
          None,
          None,
          InvalidStepReply(IncompatibleAnswer),
        )),
      )
  }
}

fn validate_selection(
  selected: List(String),
  other: Option(String),
  multiple: Bool,
  labels: Set(String),
) -> Result(Nil, Error(AgentError)) {
  case multiple, selected, other {
    False, [_, _, ..], _ | False, [_], Some(_) ->
      create_rejection([Field("selected")], MultipleSelections)
    _, _, _ -> validate_labels(selected, labels, new(), 0)
  }
}

fn validate_labels(
  selected: List(String),
  labels: Set(String),
  seen: Set(String),
  index: Int,
) -> Result(Nil, Error(AgentError)) {
  case selected {
    [] -> Ok(Nil)
    [label, ..rest] -> {
      use Nil <- try(validate_label(label, labels, seen, index))
      validate_labels(rest, labels, insert(seen, label), index + 1)
    }
  }
}

fn validate_label(
  label: String,
  labels: Set(String),
  seen: Set(String),
  index: Int,
) -> Result(Nil, Error(AgentError)) {
  case contains(labels, label), contains(seen, label) {
    False, _ ->
      create_rejection([Field("selected"), Index(index)], UnknownChoice)
    True, True ->
      create_rejection([Field("selected"), Index(index)], RepeatedSelection)
    True, False -> Ok(Nil)
  }
}

fn create_rejection(
  path: List(PathPart),
  fault: InputFault,
) -> Result(Nil, Error(AgentError)) {
  Error(
    agent_error_to_dream_error(AgentError(
      None,
      None,
      AnswerInvalid(SchemaFault(path, fault)),
    )),
  )
}
