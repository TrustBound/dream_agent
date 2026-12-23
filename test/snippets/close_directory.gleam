import dream_agent/gate.{type Gates, stop_gates}

pub fn close_directory(gates: Gates) -> Nil {
  stop_gates(gates)
}
