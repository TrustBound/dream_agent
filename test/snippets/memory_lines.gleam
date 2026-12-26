import dream_access.{type AgentRef, type AudienceAccess}
import dream_agent/agent.{type Agent, type AgentBinding, agent}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Origin}
import dream_agent/memory.{type Memory}
import dream_agent/memory_stage.{
  type Journal, type Line, add_memory_stage, create_bulk_line,
  create_memory_binding, find, remember, run_step,
}
import dream_agent/workflow.{type StepKey}
import dream_errors.{type Error}

pub fn copy_notes(
  source: Memory(services, item),
  target: Memory(services, item),
  lookup: AgentRef,
  save: AgentRef,
  read: Definition(String, List(item)),
  write: Definition(List(item), List(item)),
) -> Agent(services, String, List(item)) {
  let search = find(source, reference: lookup, definition: read)
  let copy = create_bulk_line(target, reference: save, definition: write)
  agent(name: "copy")
  |> add_memory_stage(search)
  |> add_memory_stage(copy)
}

pub fn save_note(
  memory: Memory(services, item),
  reference: AgentRef,
  definition: Definition(item, item),
) -> Line(services, item, item) {
  remember(memory, reference:, definition:)
}

pub fn binding(
  line: Line(services, input, output),
) -> AgentBinding(services, input, output) {
  create_memory_binding(line)
}

pub fn execute(
  line: Line(services, input, output),
  key: StepKey,
  value: input,
  sources: List(Origin),
  readers: AudienceAccess,
  journal: Journal,
) -> Result(#(output, List(Origin)), Error(AgentError)) {
  run_step(line, key:, input: value, sources:, for: readers, journal:)
}
