import dream_agent/access.{type Operation}
import dream_agent/authorization.{
  type ManagedResult, type ManagedStore, type StandInKey, run_stand_in,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn act_for_owner(
  operation: Operation,
  store: ManagedStore(transaction, caller, value),
  caller: caller,
  lock: fn(transaction, StandInKey) ->
    Result(Option(StandInKey), Error(AgentError)),
) -> Result(ManagedResult(value), Error(AgentError)) {
  run_stand_in(operation, store, by: caller, lock:)
}
