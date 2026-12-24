import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RunId}
import dream_agent/team.{type Roster, type TaskStore, type TeamId, save_team}
import dream_errors.{type Error}

pub fn register_team(
  team: TeamId,
  members: List(RunId),
  store: TaskStore,
) -> Result(Roster, Error(AgentError)) {
  save_team(team, store, members:)
}
