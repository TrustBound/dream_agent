import dream_agent/error.{type AgentError}
import dream_agent/workflow.{type ScriptBudget, create_script_budget}
import dream_errors.{type Error}
import gleam/time/duration.{type Duration}

pub fn prepare_script(
  active: Duration,
  work: Int,
  sample: Duration,
  heap: Int,
  bytes: Int,
) -> Result(ScriptBudget, Error(AgentError)) {
  create_script_budget(
    duration: active,
    reductions: work,
    interval: sample,
    heap_words: heap,
    string_bytes: bytes,
  )
}
