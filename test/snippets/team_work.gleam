import dream_agent/error.{type AgentError}
import dream_agent/team.{type Task, type TaskStore, type TeamId, load_tasks}
import dream_errors.{type Error}

pub fn team_work(
  team: TeamId,
  store: TaskStore,
) -> Result(List(Task), Error(AgentError)) {
  load_tasks(team, store)
}
