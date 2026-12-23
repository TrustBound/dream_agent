import dream_agent/schema.{string_schema}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolFailure, type ToolOutput, set_read_only,
  text_output, tool,
}

pub fn echo_tool() -> Tool(String) {
  tool(
    name: "greet",
    description: "Greet a person",
    input: string_schema(),
    run: greet,
  )
  |> set_read_only
}

fn greet(
  name: String,
  _call: ToolCall,
  greeting: String,
) -> Result(ToolOutput, ToolFailure) {
  Ok(text_output(greeting <> " " <> name))
}
