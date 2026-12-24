//// Check complete effective text and keep provider fragments on a private subject.

import dream_access.{Principal}
import dream_agent/agent.{
  type Agent, add_guardrail, format_input, input, parse_output,
}
import dream_agent/anthropic.{create_anthropic_model}
import dream_agent/anthropic_stream_test.{structured_chunks}
import dream_agent/error.{AgentError, format_error, handle_tripwire}
import dream_agent/event.{
  Cursor, Entry, EventId, FeedId, RunFinished, RunStarted, create_checked_text,
}
import dream_agent/guardrail.{Pass, Trip, input_guardrail, output_guardrail}
import dream_agent/identity.{RunId}
import dream_agent/outcome.{
  ExecutionTrippedGuardrail, GuardrailCrashed, GuardrailRejected, OwnershipLost,
  TrippedGuardrail, outcome_to_summary,
}
import dream_agent/provider.{TextDelta}
import dream_agent/turn.{
  NeedModel, Produced, apply_reply, create_reply, create_state, get_plan,
}
import dream_errors.{Failed, Invalid, get_cause, get_message}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/erlang/process.{new_subject, receive_forever}
import gleam/option.{None, Some}
import snippets/check_rewrite.{check_rewrite}
import snippets/display_reply.{display_reply}
import snippets/guarded_agent.{guarded_agent}
import snippets/public_updates.{public_updates}
import snippets/read_display.{read_display}
import snippets/route_event.{route_event}
import snippets/streamed_message.{streamed_message}

pub fn tests() -> TestSuite {
  describe("Agent guardrails", [
    it("refuse an initial input before the model can receive it", fn() {
      // Arrange
      let state =
        create_state(assistant(), input: "api_key=private", reference: "first")

      // Act
      let actual = get_plan(state)

      // Assert
      actual
      |> should
      |> be_equal(Error(rejected_input()))
      |> or_fail_with("A refused input cannot create a model request")
    }),
    it("check the next input even after a safe first input", fn() {
      // Arrange
      let agent = assistant()
      let first = create_state(agent, input: "hello", reference: "first")
      let assert Ok(NeedModel(_)) = get_plan(first)
      let second =
        create_state(agent, input: "api_key=private", reference: "second")

      // Act
      let actual = get_plan(second)

      // Assert
      actual
      |> should
      |> be_equal(Error(rejected_input()))
      |> or_fail_with("A previous pass must not authorize a later turn")
    }),
    it("check the formatted representation of a typed input", fn() {
      // Arrange
      let agent = assistant() |> input(fn(value) { "api_key=" <> value })

      // Act
      let actual = format_input(agent, "private")

      // Assert
      actual
      |> should
      |> be_equal(Error(rejected_input()))
      |> or_fail_with("Check the exact value sent to the model")
    }),
    it("reject a rewrite that introduces private credentials", fn() {
      // Arrange
      let agent = assistant()
      let assert Ok("question") = format_input(agent, "question")

      // Act
      let actual = check_rewrite(agent, "question api_key=secret")

      // Assert
      actual
      |> should
      |> be_equal(Error(rejected_input()))
      |> or_fail_with("The effective input must pass again after a rewrite")
    }),
    it("keep the first rejection in declaration order", fn() {
      // Arrange
      let agent =
        assistant()
        |> add_guardrail(
          input_guardrail(name: "policy", check: fn(_) { Trip("declined") }),
        )
        |> add_guardrail(input_guardrail(name: "later", check: fn(_) { panic }))

      // Act
      let actual = format_input(agent, "api_key=private")

      // Assert
      actual
      |> should
      |> be_equal(Error(rejected_input()))
      |> or_fail_with("A subsequent rule cannot replace the original cause")
    }),
    it("trip on a crashing input check without exposing the exception", fn() {
      // Arrange
      let agent =
        assistant()
        |> add_guardrail(
          input_guardrail(name: "broken", check: fn(_) {
            panic as "private stack"
          }),
        )
      let assert Error(problem) = format_input(agent, "question")
      let cause = get_cause(problem)
      let assert GuardrailCrashed("broken", _) = cause.reason

      // Act
      let actual = #(
        handle_tripwire(problem),
        format_error(cause),
        get_message(problem),
      )

      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(TrippedGuardrail("broken", "Guardrail check failed")),
        "Guardrail check failed",
        "Guardrail check failed",
      ))
      |> or_fail_with("An exception must trip without leaking its stack")
    }),
    it("refuse checked output on a broken output guardrail", fn() {
      // Arrange
      let agent =
        assistant()
        |> add_guardrail(
          output_guardrail(name: "broken", check: fn(_) { panic as "hidden" }),
        )

      // Act
      let actual = display_reply(agent, "safe-looking")

      // Assert
      actual
      |> should
      |> be_equal(Ok(RunFinished(ExecutionTrippedGuardrail)))
      |> or_fail_with("A failed check must never release a draft")
    }),
    it(
      "keep split drafts private and deliver only safe progress and a disposition",
      fn() {
        // Arrange
        let agent = assistant()
        let events = new_subject()
        let chunks = structured_chunks("internal.", "example", "end_turn")
        let assert Ok(response) = streamed_message(chunks, events)
        let state = create_state(agent, input: "question", reference: "turn")
        let assert Ok(NeedModel(request)) = get_plan(state)
        let reply = create_reply(request, result: Ok(response))
        let assert Error(problem) = apply_reply(state, reply)
        let assert Ok(outcome) = handle_tripwire(problem)
        let finished = RunFinished(outcome_to_summary(outcome))

        // Act
        let actual = #(
          receive_forever(events),
          receive_forever(events),
          outcome,
          public_events(finished),
        )

        // Assert
        actual
        |> should
        |> be_equal(#(
          TextDelta("internal."),
          TextDelta("example"),
          TrippedGuardrail("links", "Private link"),
          #(RunStarted("help"), RunFinished(ExecutionTrippedGuardrail)),
        ))
        |> or_fail_with(
          "A split private address must never enter the public stream",
        )
      },
    ),
    it("deliver the checked final reply on the public channel", fn() {
      // Arrange
      let agent = assistant()
      let chunks = structured_chunks("public.", "example", "end_turn")
      let assert Ok(response) = streamed_message(chunks, new_subject())
      let state = create_state(agent, input: "question", reference: "turn")
      let assert Ok(NeedModel(request)) = get_plan(state)
      let reply = create_reply(request, result: Ok(response))
      let assert Ok(done) = apply_reply(state, reply)
      let assert Ok(Produced(text)) = get_plan(done)
      let assert Ok(update) = display_reply(agent, text)

      // Act
      let #(progress, delivered) = public_events(update)
      let actual = #(progress, read_display(delivered))

      // Assert
      actual
      |> should
      |> be_equal(#(RunStarted("help"), Some("public.example")))
      |> or_fail_with("Checked text should still reach the authorized reader")
    }),
    it("apply current output checks again to a stored reply", fn() {
      // Arrange
      let agent = assistant()
      let assert Ok(stored) = parse_output(agent, "earlier")
      let updated =
        agent
        |> add_guardrail(
          output_guardrail(name: "release", check: fn(_) { Trip("new policy") }),
        )

      // Act
      let actual = create_checked_text(updated, stored)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Guardrail rejected content",
          AgentError(
            None,
            Some("help"),
            GuardrailRejected("release", "new policy"),
          ),
        )),
      )
      |> or_fail_with("Historical output needs the current release check")
    }),
    it("keep output checks independent of input checks", fn() {
      // Arrange
      let agent =
        assistant()
        |> add_guardrail(
          output_guardrail(name: "always", check: fn(_) { Pass }),
        )

      // Act
      let actual = format_input(agent, "internal.example")

      // Assert
      actual
      |> should
      |> be_equal(Ok("internal.example"))
      |> or_fail_with("An output-only link rule does not govern requests")
    }),
    it("preserve a terminal failure unrelated to guardrails", fn() {
      // Arrange
      let problem = Failed("Lost lease", AgentError(None, None, OwnershipLost))

      // Act
      let actual = handle_tripwire(problem)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem))
      |> or_fail_with("A lost lease cannot be classified as rejected content")
    }),
  ])
}

fn assistant() -> Agent(Nil, String, String) {
  guarded_agent(create_anthropic_model("scripted"))
}

fn rejected_input() {
  Invalid(
    "Guardrail rejected content",
    AgentError(
      None,
      Some("help"),
      GuardrailRejected("credentials", "Remove credentials"),
    ),
  )
}

fn public_events(update) {
  let feed = FeedId(nil)
  let reader = Principal("lee", "lab", [])
  let inbox = new_subject()
  let assert Ok(subscription) =
    public_updates(feed, fn(_, _) { Ok(Nil) }, by: reader, to: inbox)
  let first =
    Entry(Cursor(feed, 1), EventId(nil), RunId(nil), RunStarted("help"))
  let second = Entry(Cursor(feed, 2), EventId(max), RunId(nil), update)
  let assert Ok(Nil) = route_event(subscription, first)
  let assert Ok(Nil) = route_event(subscription, second)
  #(receive_forever(inbox).payload, receive_forever(inbox).payload)
}
