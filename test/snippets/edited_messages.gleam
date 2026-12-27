import dream_agent/anthropic.{
  type ClearingTrigger, type Continuation, type MinimumSavings, type ToolInputs,
  type ToolRetention, add_protected_tool, create_tool_clearing,
  serialize_edited_request,
}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/provider.{type ModelRequest}

pub fn edited_messages(
  input: ModelRequest,
  trigger: ClearingTrigger,
  keep: ToolRetention,
  savings: MinimumSavings,
  inputs: ToolInputs,
  protected: String,
) -> Result(Continuation, ProviderFailure) {
  let policy =
    create_tool_clearing(trigger, keep, savings, inputs)
    |> add_protected_tool(protected)
  serialize_edited_request(input, policy)
}
