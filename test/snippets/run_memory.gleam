import dream_agent/outcome.{type Outcome}
import dream_agent/worker.{
  type MemoryBudget, type RunProcess, type Termination, run_process,
}
import gleam/erlang/process.{type Pid}
import gleam/option.{type Option}

pub fn drive(
  input: input,
  step: fn(input) -> value,
  budget: MemoryBudget,
  evidence: Option(fn(Pid) -> Termination),
  save: fn(Outcome) -> Result(Nil, failure),
) -> RunProcess(value, failure) {
  run_process(input, operation: step, max_run_memory: budget, evidence:, save:)
}
