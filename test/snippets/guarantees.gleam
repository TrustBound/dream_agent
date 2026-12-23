import dream_agent/action.{type DestinationCapabilities}
import dream_agent/tool.{
  type Tool, type ToolContract, IdempotentByKey, get_contract,
  set_destination_capabilities, set_idempotency,
}

pub fn guarantees(
  operation: Tool(services),
  destination: DestinationCapabilities,
) -> ToolContract {
  operation
  |> set_idempotency(IdempotentByKey)
  |> set_destination_capabilities(destination)
  |> get_contract
}
