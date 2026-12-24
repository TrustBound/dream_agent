//// Shared typed inputs for the scripted and PostgreSQL model step checks.

import dream_access.{create_agent_ref}
import dream_agent/action.{type AttemptId, AttemptId}
import dream_agent/driver.{
  type ModelKey, type RequestSettings, ModelKey, ModelScope, RequestSettings,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/identity.{DefinitionVersion, RunId}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/mock_model.{create_text_reply}
import dream_agent/outcome.{type Reason}
import dream_agent/provider.{
  type ModelAttempt, type ModelReceipt, MediumEffort, ModelAttempt, ModelReceipt,
  ModelRequest, NoCache, ServerContext,
}
import dream_agent/replay.{AgentDefinition}
import dream_agent/schema.{integer_schema, schema_to_json}
import dream_agent/turn.{type State, StepPosition, create_state}
import dream_agent/usage.{Usage}
import dream_errors.{type Error}
import dream_uuid.{type Uuid, from_string}
import gleam/option.{None, Some}
import snippets/calculator.{calculator}
import snippets/scripted_model.{scripted_model}

pub fn key() -> ModelKey {
  ModelKey(
    ModelScope(
      "red",
      RunId(identifier("000000000011")),
      AgentDefinition(
        create_agent_ref(identifier("000000000070")),
        DefinitionVersion("v1"),
      ),
      "double",
    ),
    StepPosition("calculate", 0),
  )
}

pub fn settings() -> RequestSettings {
  RequestSettings(
    MediumEffort,
    50,
    NoCache,
    ServerContext(False, False),
    None,
    "test",
  )
}

pub fn initial() -> State(Nil, Int) {
  create_state(calculator(scripted_model()), input: 21, reference: "calculate")
}

pub fn attempt_id() -> AttemptId {
  AttemptId(identifier("000000007501"))
}

pub fn attempt() -> ModelAttempt {
  let assert Ok(schema) = schema_to_json(integer_schema())
  ModelAttempt(
    attempt_id(),
    ModelRequest(
      "double",
      scripted_model(),
      [],
      [],
      [UserMessage([UserText("Double 21")])],
      Some(schema),
      MediumEffort,
      50,
      NoCache,
      ServerContext(False, False),
      None,
      "test",
    ),
  )
}

pub fn receipt() -> ModelReceipt {
  ModelReceipt(
    "double",
    "dream_mock",
    "orders",
    create_text_reply(
      "42",
      message_id: "answer",
      usage: Usage(10, 2, 0, 0, 1, 0),
    ),
  )
}

pub fn problem(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(Some(key().scope.run), None, reason))
}

fn identifier(suffix: String) -> Uuid {
  let assert Ok(id) = from_string("01940000-0000-7000-8000-" <> suffix)
  id
}
