import dream_agent/tool.{type Tool, set_memory}
import dream_agent/worker.{
  type MemoryBudget, type WorkerPolicy, type WorkerStop, Bytes,
  create_memory_budget, run_application,
}
import gleam/option.{type Option, None}

pub fn budget(bytes: Int) -> Option(MemoryBudget) {
  create_memory_budget(Bytes(bytes))
}

pub fn read_report(
  report: Tool(services),
  allowance: MemoryBudget,
) -> Tool(services) {
  set_memory(report, allowance)
}

pub fn apply_total(
  value: Int,
  policy: WorkerPolicy,
) -> Result(Int, WorkerStop) {
  run_application(value, operation: double, policy:, override: None)
}

fn double(value: Int) -> Int {
  value * 2
}
