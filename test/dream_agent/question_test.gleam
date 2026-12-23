//// Check questions, typed answers and the registered tool boundary.

import dream_access.{
  Action, Actor, Ask, ForPerson, Principal, add_approval, allow, anyone, ask,
  authorize_action, permission, role, rules,
}
import dream_agent/agent.{type Agent, add_tool, agent, get_tools}
import dream_agent/error.{AgentError}
import dream_agent/failure.{
  DuplicateChoice, DuplicateField, ExpectedFormObject, Field, Index,
  MissingField, MultipleSelections, PasswordField, RepeatedSelection,
  SchemaFault, UnexpectedField, UnknownChoice, WrongType,
}
import dream_agent/outcome.{
  AnswerInvalid, ConfigInvalid, IncompatibleAnswer, InvalidStepReply,
}
import dream_agent/question.{
  type Question, Choice, ChoiceAnswer, ChoiceQuestion, Declined, FormAnswer,
  OpenUrlQuestion, QuestionRequest, TimedAnswer, UrlOpened,
  build_question_request, create_form_question, create_question_policy,
  set_answer_after, validate_answer,
}
import dream_agent/schema.{
  add_optional_field, build_schema, field, integer_schema, list_schema,
  string_schema,
}
import dream_agent/tool.{
  AwaitingAnswer, Returned, create_question_tool, get_definition, run_tool,
}
import dream_agent/tool_test.{original_call}
import dream_errors.{Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/dynamic/decode.{DecodeError}
import gleam/json.{int, object, string}
import gleam/option.{None, Some}
import gleam/result.{map}
import gleam/time/duration.{hours}
import snippets/check_response.{check_response}
import snippets/choice_input.{choice_input}
import snippets/form_definition.{form_definition}
import snippets/multiple_selection.{multiple_selection}
import snippets/order_form.{order_form}
import snippets/present_question.{present_question}
import snippets/render_form.{render_form}
import snippets/survey.{survey}

pub fn tests() -> TestSuite {
  describe("Questions", [
    it("render the object fields required by the original reader", fn() {
      // Arrange
      let assert Ok(form) = order_form()

      // Act
      let actual = render_form(form)

      // Assert
      actual
      |> should
      |> be_equal(Some(
        "{\"type\":\"object\",\"properties\":{\"order\":{\"description\":\"Order number\",\"type\":\"integer\"}},\"required\":[\"order\"],\"additionalProperties\":false}",
      ))
      |> or_fail_with(
        "Expected the operation to render the object fields required by the original reader",
      )
    }),
    it("accept the original submitted data for a valid form", fn() {
      // Arrange
      let assert Ok(form) = order_form()
      let values = object([#("order", int(42))])

      // Act
      let actual = check_response(form, values)

      // Assert
      actual
      |> should
      |> be_equal(Ok(FormAnswer(values)))
      |> or_fail_with(
        "Expected the operation to accept the original submitted data for a valid form",
      )
    }),
    it("report a missing required answer at its field", fn() {
      // Arrange
      let assert Ok(form) = order_form()

      // Act
      let actual = check_response(form, object([]))

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault([Field("order")], MissingField)),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to report a missing required answer at its field",
      )
    }),
    it("retain the type error and field of a malformed answer", fn() {
      // Arrange
      let assert Ok(form) = order_form()
      let values = object([#("order", string("42"))])

      // Act
      let actual = check_response(form, values)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault(
              [Field("order")],
              WrongType([DecodeError("Int", "String", [])]),
            )),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to retain the type error and field of a malformed answer",
      )
    }),
    it("refuse additional values including a claimed approval", fn() {
      // Arrange
      let assert Ok(form) = order_form()
      let values = object([#("order", int(42)), #("approved", string("yes"))])

      // Act
      let actual = check_response(form, values)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault([Field("approved")], UnexpectedField)),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to refuse additional values including a claimed approval",
      )
    }),
    it("reject a scalar where a named form is needed", fn() {
      // Act
      let actual = form_definition(integer_schema())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema definition",
          AgentError(None, None, ConfigInvalid(ExpectedFormObject)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject a scalar where a named form is needed",
      )
    }),
    it("refuse a password field before displaying the form", fn() {
      // Arrange
      let schema = {
        use secret <- field("password", string_schema(), "Secret")
        build_schema(secret)
      }

      // Act
      let actual = create_form_question(schema, message: "Account")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema definition",
          AgentError(None, None, ConfigInvalid(PasswordField("password"))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to refuse a password field before displaying the form",
      )
    }),
    it("refuse a password inside an optional list of records", fn() {
      // Arrange
      let entry = {
        use secret <- field(" PaSsWoRd ", string_schema(), "Secret")
        build_schema(secret)
      }
      let schema = {
        use rows <- add_optional_field("rows", list_schema(entry), "Entries")
        build_schema(rows)
      }

      // Act
      let actual = form_definition(schema)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema definition",
          AgentError(None, None, ConfigInvalid(PasswordField(" PaSsWoRd "))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to refuse a password inside an optional list of records",
      )
    }),
    it("retain a duplicate field error before showing a question", fn() {
      // Arrange
      let schema = {
        use first <- field("order", integer_schema(), "First")
        use second <- field("order", integer_schema(), "Second")
        build_schema(#(first, second))
      }

      // Act
      let actual = form_definition(schema)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema definition",
          AgentError(None, None, ConfigInvalid(DuplicateField("order"))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to retain a duplicate field error before showing a question",
      )
    }),
    it("read a boolean selection mode", fn() {
      // Act
      let actual = multiple_selection("false")

      // Assert
      actual
      |> should
      |> be_equal(Ok(False))
      |> or_fail_with("Expected the operation to read a boolean selection mode")
    }),
    it("reject a string used as a selection flag", fn() {
      // Act
      let actual = multiple_selection("\"true\"")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault(
              [],
              WrongType([DecodeError("Bool", "String", [])]),
            )),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject a string used as a selection flag",
      )
    }),
    it("retain choice previews and selection mode", fn() {
      // Act
      let actual =
        choice_input(
          "{\"header\":\"Delivery\",\"question\":\"Where?\",\"options\":[{\"label\":\"Email\",\"description\":\"Send a copy\",\"preview\":\"Inbox\"},{\"label\":\"Post\",\"description\":\"Print a copy\"}],\"multi_select\":true}",
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(delivery(True)))
      |> or_fail_with(
        "Expected the operation to retain choice previews and selection mode",
      )
    }),
    it("offer no form for a link", fn() {
      // Arrange
      let question = OpenUrlQuestion("Sign in", "https://example.org/sign-in")

      // Act
      let actual = render_form(question)

      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with("Expected the operation to offer no form for a link")
    }),
    it("record opening a link as an acknowledgement", fn() {
      // Arrange
      let question = OpenUrlQuestion("Sign in", "https://example.org/sign-in")

      // Act
      let actual = validate_answer(question, UrlOpened)

      // Assert
      actual
      |> should
      |> be_equal(Ok(UrlOpened))
      |> or_fail_with(
        "Expected the operation to record opening a link as an acknowledgement",
      )
    }),
    it("refuse a link acknowledgement on a form", fn() {
      // Arrange
      let assert Ok(form) = order_form()

      // Act
      let actual = validate_answer(form, UrlOpened)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Step reply does not match the request",
          AgentError(None, None, InvalidStepReply(IncompatibleAnswer)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to refuse a link acknowledgement on a form",
      )
    }),
    it("let a respondent decline without submitting form data", fn() {
      // Arrange
      let assert Ok(form) = order_form()

      // Act
      let actual = validate_answer(form, Declined)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Declined))
      |> or_fail_with(
        "Expected the operation to let a respondent decline without submitting form data",
      )
    }),
    it("let the harness present a question without a timer", fn() {
      // Arrange
      let person = role("reader")
      let question = OpenUrlQuestion("Sign in", "https://example.org/sign-in")

      // Act
      let actual = present_question(question, person)

      // Assert
      actual
      |> should
      |> be_equal(Ok(QuestionRequest(question, person, None)))
      |> or_fail_with(
        "Expected the operation to let the harness present a question without a timer",
      )
    }),
    it("accept multiple distinct labels in submitted order", fn() {
      // Arrange
      let question = delivery(True)
      let answer = ChoiceAnswer(["Post", "Email"], None)

      // Act
      let actual = validate_answer(question, answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to accept multiple distinct labels in submitted order",
      )
    }),
    it("allow an alternative as a single selection", fn() {
      // Arrange
      let question = delivery(False)
      let answer = ChoiceAnswer([], Some("Pick up"))

      // Act
      let actual = validate_answer(question, answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to allow an alternative as a single selection",
      )
    }),
    it("reject a label outside the original offer", fn() {
      // Arrange
      let question = delivery(True)

      // Act
      let actual =
        validate_answer(question, ChoiceAnswer(["Post", "Cash"], None))

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault(
              [Field("selected"), Index(1)],
              UnknownChoice,
            )),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject a label outside the original offer",
      )
    }),
    it("identify a repeated selection at its second position", fn() {
      // Arrange
      let question = delivery(True)

      // Act
      let actual =
        validate_answer(question, ChoiceAnswer(["Post", "Post"], None))

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault(
              [Field("selected"), Index(1)],
              RepeatedSelection,
            )),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to identify a repeated selection at its second position",
      )
    }),
    it("honor a single selection question", fn() {
      // Arrange
      let question = delivery(False)

      // Act
      let actual =
        validate_answer(question, ChoiceAnswer(["Email", "Post"], None))

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault([Field("selected")], MultipleSelections)),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to honor a single selection question",
      )
    }),
    it("count an alternative alongside a selection", fn() {
      // Arrange
      let question = delivery(False)

      // Act
      let actual =
        validate_answer(question, ChoiceAnswer(["Email"], Some("Pick up")))

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault([Field("selected")], MultipleSelections)),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to count an alternative alongside a selection",
      )
    }),
    it("reject ambiguous labels even with different descriptions", fn() {
      // Arrange
      let person = role("reader")
      let first = Choice("Send", "Letter", None)
      let second = Choice("Send", "Email", None)
      let question = ChoiceQuestion("Delivery", "How?", [first, second], False)

      // Act
      let actual = present_question(question, person)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema definition",
          AgentError(None, None, ConfigInvalid(DuplicateChoice("Send"))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject ambiguous labels even with different descriptions",
      )
    }),
    it("reject an incompatible fallback before opening the question", fn() {
      // Arrange
      let assert Ok(form) = order_form()
      let person = role("reader")
      let policy =
        create_question_policy(answered_by: person)
        |> set_answer_after(after: hours(48), with: UrlOpened)

      // Act
      let actual = build_question_request(form, policy)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Step reply does not match the request",
          AgentError(None, None, InvalidStepReply(IncompatibleAnswer)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject an incompatible fallback before opening the question",
      )
    }),
    it("validate the contents of the proposed fallback", fn() {
      // Arrange
      let question = delivery(True)
      let person = role("reader")
      let policy =
        create_question_policy(answered_by: person)
        |> set_answer_after(
          after: hours(48),
          with: ChoiceAnswer(["Transfer"], None),
        )

      // Act
      let actual = build_question_request(question, policy)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault(
              [Field("selected"), Index(0)],
              UnknownChoice,
            )),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to validate the contents of the proposed fallback",
      )
    }),
    it("advertise the registered question tool", fn() {
      // Arrange
      let person = role("reader")
      let policy = create_question_policy(answered_by: person)
      let helper: Agent(Nil, String, String) =
        agent(name: "helper") |> add_tool(create_question_tool(policy))
      let assert [operation] = get_tools(helper)

      // Act
      let actual =
        map(get_definition(operation), fn(definition) { definition.name })

      // Assert
      actual
      |> should
      |> be_equal(Ok("ask_question"))
      |> or_fail_with(
        "Expected the operation to advertise the registered question tool",
      )
    }),
    it("return a pending question through the registered tool", fn() {
      // Arrange
      let person = role("reader")
      let policy = create_question_policy(answered_by: person)
      let helper: Agent(Nil, String, String) =
        agent(name: "helper") |> add_tool(create_question_tool(policy))
      let assert [operation] = get_tools(helper)

      // Act
      let actual =
        run_tool(
          operation,
          original_call(),
          Nil,
          arguments: "{\"header\":\"Delivery\",\"question\":\"Where?\",\"options\":[{\"label\":\"Email\",\"description\":\"Send a copy\",\"preview\":\"Inbox\"},{\"label\":\"Post\",\"description\":\"Print a copy\"}],\"multi_select\":true}",
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          Returned(
            AwaitingAnswer(QuestionRequest(delivery(True), person, None)),
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to return a pending question through the registered tool",
      )
    }),
    it("keep the explicit fallback in the proposal for the harness", fn() {
      // Arrange
      let person = role("reader")
      let delay = hours(48)
      let operation = survey(person, delay)

      // Act
      let actual =
        run_tool(
          operation,
          original_call(),
          Nil,
          arguments: "{\"header\":\"Delivery\",\"question\":\"Where?\",\"options\":[{\"label\":\"Email\",\"description\":\"Send a copy\",\"preview\":\"Inbox\"},{\"label\":\"Post\",\"description\":\"Print a copy\"}],\"multi_select\":true}",
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          Returned(
            AwaitingAnswer(QuestionRequest(
              delivery(True),
              person,
              Some(TimedAnswer(delay, Declined)),
            )),
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to keep the explicit fallback in the proposal for the harness",
      )
    }),
    it("reject a model attempt to choose the respondent", fn() {
      // Arrange
      let person = role("reader")
      let policy = create_question_policy(answered_by: person)
      let helper: Agent(Nil, String, String) =
        agent(name: "helper") |> add_tool(create_question_tool(policy))
      let assert [operation] = get_tools(helper)

      // Act
      let actual =
        run_tool(
          operation,
          original_call(),
          Nil,
          arguments: "{\"header\":\"Delivery\",\"question\":\"Where?\",\"options\":[{\"label\":\"Email\",\"description\":\"Send a copy\",\"preview\":\"Inbox\"},{\"label\":\"Post\",\"description\":\"Print a copy\"}],\"multi_select\":true,\"answered_by\":\"anyone\"}",
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault([Field("answered_by")], UnexpectedField)),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject a model attempt to choose the respondent",
      )
    }),
    it("reject a model attempt to set a fallback", fn() {
      // Arrange
      let person = role("reader")
      let policy = create_question_policy(answered_by: person)
      let helper: Agent(Nil, String, String) =
        agent(name: "helper") |> add_tool(create_question_tool(policy))
      let assert [operation] = get_tools(helper)

      // Act
      let actual =
        run_tool(
          operation,
          original_call(),
          Nil,
          arguments: "{\"header\":\"Delivery\",\"question\":\"Where?\",\"options\":[{\"label\":\"Email\",\"description\":\"Send a copy\",\"preview\":\"Inbox\"},{\"label\":\"Post\",\"description\":\"Print a copy\"}],\"multi_select\":true,\"fallback\":\"yes\"}",
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault([Field("fallback")], UnexpectedField)),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject a model attempt to set a fallback",
      )
    }),
    it("leave a protected operation pending after a valid data answer", fn() {
      // Arrange
      let assert Ok(form) = order_form()
      let assert Ok(FormAnswer(_)) =
        check_response(form, object([#("order", int(42))]))
      let actor = Actor(ForPerson(Principal("lee", "press", ["reader"])), [])
      let requirement = ask(answered_by: role("editor"))
      let policy =
        rules()
        |> allow(
          anyone(),
          to: permission("publish") |> add_approval(requirement),
        )

      // Act
      let actual =
        authorize_action(policy, actor, Action("publish", "press", None))

      // Assert
      actual
      |> should
      |> be_equal(Ask(requirement))
      |> or_fail_with(
        "Expected the operation to leave a protected operation pending after a valid data answer",
      )
    }),
  ])
}

fn delivery(multiple: Bool) -> Question {
  ChoiceQuestion(
    "Delivery",
    "Where?",
    [
      Choice("Email", "Send a copy", Some("Inbox")),
      Choice("Post", "Print a copy", None),
    ],
    multiple,
  )
}
