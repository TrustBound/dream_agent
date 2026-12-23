//// Rotate ready organizations and preserve arrival order within each one.
//// A two-list FIFO avoids copying a burst on every arrival.

import gleam/dict.{type Dict, delete, get, insert, new, size}
import gleam/list.{filter, reverse}
import gleam/option.{type Option, None, Some}
import gleam/result.{try, unwrap}

pub opaque type Rotation(a) {
  Rotation(
    order: Queue(String),
    lines: Dict(String, Queue(a)),
    previous: Option(String),
  )
}

type Queue(a) {
  Queue(front: List(a), back: List(a))
}

pub fn create_rotation() -> Rotation(a) {
  Rotation(Queue([], []), new(), None)
}

pub fn add_waiter(
  rotation: Rotation(a),
  organization: String,
  waiter: a,
) -> Rotation(a) {
  let #(order, line) = case get(rotation.lines, organization) {
    Ok(line) -> #(rotation.order, line)
    Error(Nil) -> #(add_item(rotation.order, organization), Queue([], []))
  }
  Rotation(
    ..rotation,
    order: order,
    lines: insert(rotation.lines, organization, add_item(line, waiter)),
  )
}

pub fn get_next(rotation: Rotation(a)) -> Result(#(a, Rotation(a)), Nil) {
  use #(organization, remaining) <- try(get_head(rotation.order))
  use #(selected, rest) <- try(apply_rotation(rotation, organization, remaining))
  use line <- try(get(rotation.lines, selected))
  use #(waiter, next) <- try(get_head(line))
  let updated = Rotation(rest, delete(rotation.lines, selected), Some(selected))
  Ok(#(waiter, set_line(updated, selected, next)))
}

pub fn remove_waiter(
  rotation: Rotation(a),
  organization: String,
  keep: fn(a) -> Bool,
) -> Rotation(a) {
  let line = get(rotation.lines, organization) |> unwrap(Queue([], []))
  let remaining = Queue(filter(line.front, keep), filter(line.back, keep))
  case remaining {
    Queue([], []) ->
      Rotation(
        ..rotation,
        order: remove_name(rotation.order, organization),
        lines: delete(rotation.lines, organization),
      )
    _ ->
      Rotation(
        ..rotation,
        lines: insert(rotation.lines, organization, remaining),
      )
  }
}

fn apply_rotation(
  rotation: Rotation(a),
  organization: String,
  remaining: Queue(String),
) -> Result(#(String, Queue(String)), Nil) {
  case rotation.previous, size(rotation.lines) {
    Some(previous), count if previous == organization && count > 1 ->
      get_head(add_item(remaining, organization))
    _, _ -> Ok(#(organization, remaining))
  }
}

fn set_line(
  rotation: Rotation(a),
  organization: String,
  line: Queue(a),
) -> Rotation(a) {
  case line {
    Queue([], []) -> rotation
    _ ->
      Rotation(
        ..rotation,
        order: add_item(rotation.order, organization),
        lines: insert(rotation.lines, organization, line),
      )
  }
}

fn remove_name(order: Queue(String), organization: String) -> Queue(String) {
  // The list predicate closes over the organization whose last waiter exited.
  Queue(
    filter(order.front, is_other(_, organization)),
    filter(order.back, is_other(_, organization)),
  )
}

fn is_other(name: String, organization: String) -> Bool {
  name != organization
}

fn add_item(queue: Queue(a), item: a) -> Queue(a) {
  Queue(queue.front, [item, ..queue.back])
}

fn get_head(queue: Queue(a)) -> Result(#(a, Queue(a)), Nil) {
  case queue {
    Queue([], []) -> Error(Nil)
    Queue([], back) -> get_head(Queue(reverse(back), []))
    Queue([item, ..front], back) -> Ok(#(item, Queue(front, back)))
  }
}
