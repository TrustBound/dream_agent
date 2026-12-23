import dream_agent/error.{type AgentError}
import dream_agent/gate.{type Gate, handle_headers}
import dream_agent/provider.{type RateReport, type RateSource, type StatedRates}
import dream_errors.{type Error}
import gleam/time/timestamp.{type Timestamp}

pub fn observe_headers(
  headers: List(#(String, String)),
  gate: Gate,
  source: RateSource,
  stated: StatedRates,
  at: Timestamp,
) -> Result(RateReport, Error(AgentError)) {
  handle_headers(headers, gate, source: source, stated: stated, observed_at: at)
}
