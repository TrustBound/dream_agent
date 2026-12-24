import dream_agent/agent.{type Agent}
import dream_agent/team.{type Team, add_member, team}

pub fn compose_team(
  lead: Agent(services, input, output),
  writer: Agent(services, String, String),
  reviewer: Agent(services, String, Int),
) -> Team(services) {
  team(name: "launch", lead:)
  |> add_member(writer)
  |> add_member(reviewer)
}
