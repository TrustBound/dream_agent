import dream_agent/config.{
  type Config, type Pin, type Registry, type TeamPlan, add_team, get_teams,
  validate_config,
}
import dream_agent/error.{type AgentError}
import dream_agent/team.{type Team}
import dream_errors.{type Error}

pub fn activate_team(
  config: Config(services),
  team: Team(services),
) -> Result(Registry(services), Error(AgentError)) {
  config |> add_team(team) |> validate_config
}

pub fn for_lead(lead: Pin, registry: Registry(services)) -> List(TeamPlan) {
  get_teams(lead, registry)
}
