import dream_agent/limit.{type Budget, message_caps_to_json}
import gleam/json.{to_string}

pub fn stored_messages(budget: Budget) -> String {
  to_string(message_caps_to_json(budget))
}
