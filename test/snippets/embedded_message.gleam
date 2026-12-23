import dream_agent/message.{type Message, build_decoder, build_json}
import gleam/dynamic/decode.{at}
import gleam/json.{type DecodeError, object, parse, to_string}

pub fn embedded_message(message: Message) -> Result(Message, DecodeError) {
  object([#("message", build_json(message))])
  |> to_string
  |> parse(at(["message"], build_decoder()))
}
