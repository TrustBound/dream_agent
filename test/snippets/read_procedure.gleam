import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Sourced}
import dream_agent/procedure.{type Library, type Version, load_procedure}
import dream_agent/provider.{type InstructionBlock, CurrentInstructions}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn read_procedure(
  target: Version,
  readers: AudienceAccess,
  library: Library,
) -> Result(Option(Sourced(InstructionBlock)), Error(AgentError)) {
  load_procedure(
    target,
    for: readers,
    using: library,
    as_block: CurrentInstructions,
  )
}
