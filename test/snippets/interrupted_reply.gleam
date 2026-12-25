import dream_agent/error.{type AgentError}
import dream_agent/turn.{
  type Interruption, type Reply, type StepRequest, type ToolBatch,
  type ToolBatchResult, create_interrupted_reply,
}
import dream_errors.{type Error}

pub fn interrupted_reply(
  request: StepRequest(ToolBatch, ToolBatchResult),
  evidence: List(Interruption),
) -> Result(Reply, Error(AgentError)) {
  create_interrupted_reply(request, evidence: evidence)
}
