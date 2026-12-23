//// Check the model guard at the registry, admission and recorder boundaries.

import dream_agent/action.{AttemptId}
import dream_agent/anthropic_test.{request}
import dream_agent/config.{
  add_provider, create_config, find_provider, get_secrets, set_offline,
  validate_config,
}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/failure.{CredentialsRejected, Overloaded}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/mock_model.{Exchange, create_text_reply, stop_script}
import dream_agent/outcome.{
  PlaybackExhausted, PlaybackKeyConflict, PlaybackStopped, ProviderFailed,
  RealModelCallRefused, RecordingMismatch, UnknownProvider,
}
import dream_agent/protection.{create_secrets}
import dream_agent/provider.{
  type Admission, type Model, type ModelRequest, Admission, Model, ModelAttempt,
  ModelOptions, ModelReceipt, ModelRequest, NotAdmitted, ToolDefinition,
  create_settings, provider, run_attempt, run_request,
}
import dream_agent/recorder.{
  Passthrough, Record, run_recorded, start_recorder, stop_recorder,
}
import dream_agent/usage.{Usage}
import dream_test/file.{delete}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil, to_string, v7}
import gleam/erlang/process.{new_subject}
import gleam/json.{object, string}
import gleam/option.{None}
import protection_fixture.{registry}
import snippets/adapter.{adapter, capabilities}
import snippets/offline_registry.{offline_registry}
import snippets/offline_test.{offline_test}
import snippets/playback_mode.{playback_mode}
import snippets/playback_provider.{playback_provider}
import snippets/scenario.{scenario}
import snippets/scripted_model.{scripted_model}

pub fn tests() -> TestSuite {
  describe("Offline model dispatch", [
    it("guard an adapter registered before offline mode", fn() {
      // Arrange
      let config = create_config() |> add_provider(trap("example"))
      let assert Ok(scope) = offline_registry(config)
      let assert Ok(selected) = find_provider(input().model, scope)

      // Act
      let actual = run_request(input(), selected, events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RealModelCallRefused)))
      |> or_fail_with(
        "Expected the operation to guard an adapter registered before offline mode",
      )
    }),
    it("guard an adapter registered after offline mode", fn() {
      // Arrange
      let config =
        create_config() |> set_offline() |> add_provider(trap("example"))

      // Act
      let actual = dispatch(input(), config)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RealModelCallRefused)))
      |> or_fail_with(
        "Expected the operation to guard an adapter registered after offline mode",
      )
    }),
    it("block custom providers using the built in script name", fn() {
      // Arrange
      let forged = ModelRequest(..input(), model: scripted_model())
      let config = offline_test(trap(forged.model.provider))

      // Act
      let actual = dispatch(forged, config)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RealModelCallRefused)))
      |> or_fail_with(
        "Expected the operation to block custom providers using the built in script name",
      )
    }),
    it("stop before acquiring a turn or reserving spend", fn() {
      // Arrange
      let attempt = ModelAttempt(AttemptId(nil), input())
      let assert Ok(scope) = validate_config(offline_test(trap("example")))
      let assert Ok(selected) = find_provider(input().model, scope)

      // Act
      let actual =
        run_attempt(attempt, selected, no_admission(), events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(NotAdmitted(problem(RealModelCallRefused)))
      |> or_fail_with(
        "Expected the operation to stop before acquiring a turn or reserving spend",
      )
    }),
    it("retain the guard when a provider is registered again", fn() {
      // Arrange
      let assert Ok(scope) = validate_config(offline_test(trap("example")))
      let assert Ok(selected) = find_provider(input().model, scope)

      // Act
      let actual = dispatch(input(), create_config() |> add_provider(selected))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RealModelCallRefused)))
      |> or_fail_with(
        "Expected the operation to retain the guard when a provider is registered again",
      )
    }),
    it("keep independent configurations isolated", fn() {
      // Arrange
      let source = adapter()
      let original = create_config()
      let assert Ok(_) = offline_registry(add_provider(original, source))

      // Act
      let actual = dispatch(input(), add_provider(original, source))

      // Assert
      actual
      |> should
      |> be_equal(
        Error(problem(ProviderFailed(input().reference, CredentialsRejected))),
      )
      |> or_fail_with(
        "Expected the operation to keep independent configurations isolated",
      )
    }),
    it("report a missing provider in an offline registry", fn() {
      // Arrange
      let assert Ok(scope) = offline_registry(create_config())

      // Act
      let actual = find_provider(input().model, scope)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(UnknownProvider("example"))))
      |> or_fail_with(
        "Expected the operation to report a missing provider in an offline registry",
      )
    }),
    it("allow built in scripts without a network adapter", fn() {
      // Act
      let actual = scripted()

      // Assert
      actual
      |> should
      |> be_equal(Ok(receipt(scripted_model())))
      |> or_fail_with(
        "Expected the operation to allow built in scripts without a network adapter",
      )
    }),
    it("serve a matching playback without a live transport", fn() {
      // Act
      let actual = play(input(), Ok(response()))

      // Assert
      actual
      |> should
      |> be_equal(Ok(receipt(input().model)))
      |> or_fail_with(
        "Expected the operation to serve a matching playback without a live transport",
      )
    }),
    it("preserve a recorded provider failure", fn() {
      // Act
      let actual = play(input(), Error(Overloaded))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ProviderFailed(input().reference, Overloaded))))
      |> or_fail_with(
        "Expected the operation to preserve a recorded provider failure",
      )
    }),
    it("retain the next exchange when a guarded request misses", fn() {
      // Act
      let actual = mismatch()

      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(
          problem(RecordingMismatch(
            "exchange 1 differs at message 1",
            "exchange 1 differs at message 1",
          )),
        ),
        Ok(receipt(input().model)),
      ))
      |> or_fail_with(
        "Expected the operation to retain the next exchange when a guarded request misses",
      )
    }),
    it("refuse passthrough at a playback provider", fn() {
      // Act
      let actual = live_mode(Passthrough)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RealModelCallRefused)))
      |> or_fail_with(
        "Expected the operation to refuse passthrough at a playback provider",
      )
    }),
    it("refuse recording at a playback provider", fn() {
      // Act
      let actual = live_mode(Record)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RealModelCallRefused)))
      |> or_fail_with(
        "Expected the operation to refuse recording at a playback provider",
      )
    }),
    it("report the end of a recording without a fallback", fn() {
      // Act
      let actual = exhaustion()

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(PlaybackExhausted)))
      |> or_fail_with(
        "Expected the operation to report the end of a recording without a fallback",
      )
    }),
    it("report a stopped recorder without a fallback", fn() {
      // Act
      let actual = closed()

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(PlaybackStopped)))
      |> or_fail_with(
        "Expected the operation to report a stopped recorder without a fallback",
      )
    }),
    it("surface protected key collisions at provider dispatch", fn() {
      // Arrange
      let collision =
        object([#("key-91d", string("one")), #("key-84c", string("two"))])
      let changed =
        ModelRequest(..input(), tools: [
          ToolDefinition("schema", "document", collision),
        ])

      // Act
      let actual = play(changed, Ok(response()))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(PlaybackKeyConflict)))
      |> or_fail_with(
        "Expected the operation to surface protected key collisions at provider dispatch",
      )
    }),
  ])
}

fn problem(reason) {
  agent_error_to_dream_error(AgentError(None, None, reason))
}

fn input() {
  ModelRequest(
    ..request([UserMessage([UserText("original")])]),
    model: Model("example", "orders", ModelOptions([])),
  )
}

fn response() {
  create_text_reply("done", message_id: "one", usage: Usage(1, 2, 0, 0, 0, 0))
}

fn receipt(model: Model) {
  ModelReceipt(input().reference, model.provider, model.id, response())
}

fn trap(name) {
  provider(
    name:,
    settings: create_settings(),
    send: fn(_, _, _) { panic as "Reached live transport" },
    describe: fn(_) { capabilities() },
  )
}

fn no_admission() -> Admission(Nil, Nil) {
  Admission(
    enter: fn(_) { panic as "Entered a turn" },
    admit: fn(_, _) { panic as "Reserved budget" },
    finish: fn(_, _, _) { panic as "Finished a refused turn" },
  )
}

fn dispatch(call: ModelRequest, config) {
  let assert Ok(scope) = validate_config(config)
  let assert Ok(selected) = find_provider(call.model, scope)
  run_request(call, selected, events: new_subject())
}

fn scripted() {
  let call = ModelRequest(..input(), model: scripted_model())
  let #(script, fixture) =
    scenario([Exchange(call, Ok(response()))], new_subject(), fn(_) {
      capabilities()
    })
  let result = dispatch(call, offline_test(fixture))
  stop_script(script)
  result
}

fn fixture(answer) {
  let file = "build/" <> to_string(v7()) <> ".json"
  let secrets = get_secrets(registry())
  let assert Ok(record) = start_recorder(file:, mode: Record, secrets:)
  let assert Ok(_) = run_recorded(input(), record, live: fn(_) { answer })
  let assert Ok(Nil) = stop_recorder(record)
  let assert Ok(active) = start_recorder(file:, mode: playback_mode(), secrets:)
  let assert Ok(Nil) = delete(file)
  active
}

fn playback(active) {
  offline_test(playback_provider(active, fn(_) { capabilities() }))
}

fn play(received, answer) {
  let active = fixture(answer)
  let result = dispatch(received, playback(active))
  let assert Ok(Nil) = stop_recorder(active)
  result
}

fn mismatch() {
  let active = fixture(Ok(response()))
  let config = playback(active)
  let wrong = dispatch(ModelRequest(..input(), messages: []), config)
  let next = dispatch(input(), config)
  let assert Ok(Nil) = stop_recorder(active)
  #(wrong, next)
}

fn exhaustion() {
  let active = fixture(Ok(response()))
  let config = playback(active)
  let assert Ok(_) = dispatch(input(), config)
  let result = dispatch(input(), config)
  let assert Ok(Nil) = stop_recorder(active)
  result
}

fn closed() {
  let active = fixture(Ok(response()))
  let config = playback(active)
  let assert Ok(Nil) = stop_recorder(active)
  dispatch(input(), config)
}

fn live_mode(mode) {
  let file = "build/" <> to_string(v7()) <> ".json"
  let assert Ok(active) =
    start_recorder(file:, mode:, secrets: create_secrets())
  let result = dispatch(input(), playback(active))
  let assert Ok(Nil) = stop_recorder(active)
  let assert Ok(Nil) = case mode {
    Record -> delete(file)
    _ -> Ok(Nil)
  }
  result
}
