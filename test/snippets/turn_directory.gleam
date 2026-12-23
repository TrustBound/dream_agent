import dream_agent/error.{type AgentError}
import dream_agent/gate.{
  type Gate, type Gates, type ProviderKey, type Signal, find_gate, start_gates,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn turn_directory(
  keys: List(ProviderKey),
  key: ProviderKey,
  signals: Subject(Signal),
) -> #(Gates, Result(Gate, Error(AgentError))) {
  let gates = start_gates(keys, signals: signals)
  #(gates, find_gate(key, gates))
}
