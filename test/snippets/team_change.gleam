import dream_agent/error.{type AgentError}
import dream_agent/team.{
  type Task, type TaskChange, type TaskStore, type TeamId, save_task,
}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn team_change(
  change: TaskChange,
  team: TeamId,
  store: TaskStore,
) -> Result(Option(Task), Error(AgentError)) {
  save_task(change, store, team:)
}
