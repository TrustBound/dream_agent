import dream_agent/config.{type Registry, get_secrets}
import dream_agent/trace.{type SpanDescription, remove_span_secrets}

pub fn protected_span(
  span: SpanDescription,
  registry: Registry(services),
) -> SpanDescription {
  remove_span_secrets(span, get_secrets(registry))
}
