import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type ReturnWhen, type Run, type RunRequest, type RunStore, run_agent_until,
}
import dream_errors.{type Error}

pub fn observe_run(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  by person: Principal,
  return_when choice: ReturnWhen,
) -> Result(Run, Error(AgentError)) {
  run_agent_until(request, commands, by: person, return_when: choice)
}
