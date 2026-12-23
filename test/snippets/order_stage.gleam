import dream_agent/identity.{DefinitionVersion}
import dream_agent/schema.{string_schema}
import dream_agent/turn.{type State, StageWork, create_stage_state}
import gleam/json.{int}

pub fn order_stage(
  order: Int,
  reference reference: String,
) -> State(Nil, String) {
  let work =
    StageWork(
      DefinitionVersion("orders-v1"),
      "lookup",
      "order_status",
      int(order),
    )
  create_stage_state(work, output: string_schema(), reference:)
}
