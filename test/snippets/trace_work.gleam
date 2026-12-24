import dream_agent/event.{type ReleasedText}
import dream_agent/protection.{type Secrets}
import dream_agent/trace.{
  type Capture, type Exporter, type Operation, type Trace, create_trace,
  run_span,
}
import gleam/option.{type Option}

pub fn root_context(
  adapter: Exporter(handle),
  secrets: Secrets,
  capture: Capture,
) -> Trace(handle) {
  create_trace(adapter, secrets:, capture:)
}

pub fn trace_work(
  context: Trace(handle),
  operation: Operation,
  text: Option(ReleasedText),
  work: fn(Trace(handle)) -> Result(value, failure),
) -> Result(value, failure) {
  run_span(context, operation, content: text, work: work)
}
