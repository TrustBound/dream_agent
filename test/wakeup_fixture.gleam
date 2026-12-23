//// Feed the actual public listener contract into the multi-session SQL test.

import dream_agent/wakeup.{start_listener}
import gleam/io.{println}

pub fn main() -> Nil {
  let assert Ok(_) = start_listener(listen: write_line, discover: write_line)
  Nil
}

fn write_line(value: String) -> Result(Nil, Nil) {
  println(value)
  Ok(Nil)
}
