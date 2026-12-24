import dream_agent/authorization.{type ModeResult, type ToolDecision, apply_mode}
import dream_agent/permission.{type Mode}

pub fn check_mode(proposal: ToolDecision, mode: Mode) -> ModeResult {
  apply_mode(proposal, mode:)
}
