import dream_agent/error.{type AgentError}
import dream_agent/message.{type ToolResult}
import dream_agent/replay.{type Replay}
import dream_agent/workflow.{type StepJournal, type ToolAction, run_tool_step}
import dream_errors.{type Error}

pub fn check_write(
  action: ToolAction,
  journal: StepJournal,
) -> Result(Replay(ToolResult), Error(AgentError)) {
  run_tool_step(action, journal, key: "write")
}
