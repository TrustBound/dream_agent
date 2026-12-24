import dream_agent/identity.{DefinitionVersion}
import dream_agent/schema.{build_schema, field, string_schema}
import dream_agent/topic.{
  type Topic, set_message_key, set_message_subject, topic,
}
import gleam/json.{type Json, object, string}

pub type Alert {
  Alert(id: String, service: String)
}

pub fn alert_topic() -> Topic(Alert) {
  let schema = {
    use id <- field("id", string_schema(), "Event identifier")
    use service <- field("service", string_schema(), "Affected service")
    build_schema(Alert(id, service))
  }
  topic(
    name: "alert.fired",
    version: DefinitionVersion("v1"),
    schema:,
    to_json: alert_to_json,
  )
  |> set_message_key(get_alert_id)
  |> set_message_subject(get_alert_subject)
}

fn alert_to_json(alert: Alert) -> Json {
  object([#("id", string(alert.id)), #("service", string(alert.service))])
}

fn get_alert_id(alert: Alert) -> String {
  alert.id
}

fn get_alert_subject(alert: Alert) -> String {
  "service/" <> alert.service
}
