import dream_access.{type AudienceAccess}
import dream_agent/identity.{type RunId}
import dream_agent/memory.{type Store}
import dream_agent/store/in_memory.{type Collection, RunMemory, create_run_store}
import dream_agent/tool.{type Tool}
import dream_agent/workflow.{type StepKey}

pub fn stage_store(
  collection: Collection(item),
  key: StepKey,
  writer: AudienceAccess,
  tools: fn(RunId) -> List(Tool(services)),
) -> Store(services, item) {
  create_run_store(RunMemory(collection, key.run), writer:, tools:)
}
