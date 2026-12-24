import dream_agent/batch.{type Controls, type Record, run_batch}
import dream_agent/error.{type AgentError}
import dream_agent/turn.{type StepRequest, type ToolBatch, type ToolBatchResult}
import dream_errors.{type Error}

pub fn tool_batch(
  request: StepRequest(ToolBatch, ToolBatchResult),
  controls: Controls(services),
  services: services,
  read_capacity capacity: Int,
) -> Result(List(Record), Error(AgentError)) {
  run_batch(request, controls, services, read_capacity: capacity)
}
