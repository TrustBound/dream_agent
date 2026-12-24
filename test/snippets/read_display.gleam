import dream_agent/event.{type Update, CheckedText, get_text}
import gleam/option.{type Option, None, Some}

pub fn read_display(update: Update) -> Option(String) {
  case update {
    CheckedText(value) -> Some(get_text(value))
    _ -> None
  }
}
