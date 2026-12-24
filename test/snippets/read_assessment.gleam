import dream_agent/execution.{type Run}
import dream_agent/goal.{type Assessment, type GoalRef}
import dream_agent/outcome.{type RunStatus}
import gleam/option.{type Option}

pub fn read_assessment(run: Run) -> #(RunStatus, Option(GoalRef), Assessment) {
  #(run.status, run.goal, run.assessment)
}
