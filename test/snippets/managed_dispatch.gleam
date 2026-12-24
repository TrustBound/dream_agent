import dream_agent/access.{Dispatch}
import dream_agent/action.{type ActionRef, type ActionRevision}
import dream_agent/authorization.{
  type ManagedResult, type ManagedStore, run_authorized,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn save_dispatch(
  action: ActionRef,
  store: ManagedStore(transaction, caller, receipt),
  revision revision: ActionRevision,
  by caller: caller,
) -> Result(ManagedResult(receipt), Error(AgentError)) {
  run_authorized(Dispatch(action, revision), store, by: caller)
}
