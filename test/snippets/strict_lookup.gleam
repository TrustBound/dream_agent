import dream_agent/schema.{build_schema, field, integer_schema}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolFailure, type ToolOutput, set_read_only,
  set_strict_input, tool,
}

pub fn strict_lookup(
  read: fn(Int, ToolCall, services) -> Result(ToolOutput, ToolFailure),
) -> Tool(services) {
  let input = {
    use number <- field("number", integer_schema(), "Order number")
    build_schema(number)
  }
  tool(name: "lookup", description: "Look up an order", input:, run: read)
  |> set_read_only
  |> set_strict_input
}
