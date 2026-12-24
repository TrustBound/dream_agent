import dream_agent/accounting.{type Ledger, start_tool}
import dream_agent/action.{type AttemptId}
import dream_agent/error.{type AgentError}
import dream_agent/limit.{type ResolvedControls}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}

pub fn tool_dispatch(
  ledger: Ledger,
  attempt: AttemptId,
  controls: ResolvedControls(Uuid),
) -> Result(Ledger, Error(AgentError)) {
  start_tool(ledger, attempt, controls)
}
