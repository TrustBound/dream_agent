import dream_agent/error.{type AgentError}
import dream_agent/schema.{type Schema, form_to_json}
import dream_errors.{type Error}
import gleam/json.{type Json}

pub fn form_definition(
  schema: Schema(value),
) -> Result(Json, Error(AgentError)) {
  form_to_json(schema)
}
