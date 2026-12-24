import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type Run, type RunRequest, type RunStore, create_run, run_next_step,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn manual_run(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  by person: Principal,
) -> Result(Run, Error(AgentError)) {
  use ready <- try(create_run(request, commands, by: person))
  run_next_step(ready, commands, by: person)
}
