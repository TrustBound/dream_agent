//// OpenTelemetry GenAI conventions, pinned to the dedicated repository.
//// https://github.com/open-telemetry/semantic-conventions-genai/tree/v0.1.0/docs/gen-ai
//// See gen-ai-agent-spans.md, client-inference.md and execute-tool.md.
//// The dream_agent namespace contains local extensions only.

pub const revision = "v0.1.0"

pub const invoke_agent = "invoke_agent"

pub const chat = "chat"

pub const execute_tool = "execute_tool"

pub const operation_name = "gen_ai.operation.name"

pub const agent_name = "gen_ai.agent.name"

pub const provider_name = "gen_ai.provider.name"

pub const request_model = "gen_ai.request.model"

pub const tool_name = "gen_ai.tool.name"

pub const input_tokens = "gen_ai.usage.input_tokens"

pub const output_tokens = "gen_ai.usage.output_tokens"

pub const cache_read_tokens = "gen_ai.usage.cache_read.input_tokens"

pub const cache_write_tokens = "gen_ai.usage.cache_write.input_tokens"

pub const run_id = "dream_agent.run.id"

pub const agent_path = "dream_agent.agent.path"

pub const cost_microdollars = "dream_agent.cost.microdollars"

pub fn format_name(operation: String, label: String) -> String {
  case label {
    "" -> operation
    _ -> operation <> " " <> label
  }
}
