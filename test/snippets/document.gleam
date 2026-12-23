import dream_agent/error.{type AgentError}
import dream_agent/schema.{integer_schema, schema_to_json}
import dream_errors.{type Error}
import gleam/json.{type Json}

pub fn document() -> Result(Json, Error(AgentError)) {
  schema_to_json(integer_schema())
}
