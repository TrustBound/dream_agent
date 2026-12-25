import dream_agent/error.{type AgentError}
import dream_agent/oauth.{
  type Binding, type BrowserSessionId, type BrowserState, type StoredState,
  validate_browser_state,
}
import dream_errors.{type Error}

pub fn check_browser(
  stored: StoredState,
  current: Binding,
  session: BrowserSessionId,
  returned: BrowserState,
) -> Result(Nil, Error(AgentError)) {
  validate_browser_state(stored, current:, session:, returned:)
}
