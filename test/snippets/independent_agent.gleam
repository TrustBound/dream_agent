import dream_access.{type Principal}
import dream_agent/agent.{type Agent, set_self_authority}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn independent_agent(
  definition: Agent(services, input, output),
  load_members: fn(String, services) ->
    Result(List(Principal), Error(AgentError)),
) -> Agent(services, input, output) {
  definition |> set_self_authority(sponsors: load_members)
}
