//// Provide the memory tool over a harness-owned virtual namespace.
//// The row store binds the writer, filters expired rows during find and
//// forget, and verifies every reader and source in its storage query.
//// Use the same namespace and access rules in the transaction callback.

import dream_agent/history.{create_denial}
import dream_agent/internal/memory/file.{
  Create, apply_change, create_file_cap, parse_file_path,
}
import dream_agent/internal/memory/input.{create_schema}
import dream_agent/internal/memory/transaction.{apply_request, get_operation}
import dream_agent/memory.{type Store, Store}
import dream_agent/store/file_types.{
  type Change, type File, type Listing, type Operation, type Snapshot, Deleted,
  Moved, Observed, Saved,
}
import dream_agent/tool.{
  type ToolCall, type ToolFailure, create_memory_tool, text_output,
}
import gleam/option.{type Option, None, Some}
import gleam/result.{map, try}

/// Authorize the exact operation for the current call. Lock the names,
/// including absent destinations, reject conflicts with inaccessible rows,
/// and pass only authorized rows to the supplied function. Commit its delta
/// atomically and return it only on success. Never return private errors.
pub type Transaction(services) =
  fn(ToolCall, services, Operation, fn(Snapshot) -> Result(Change, ToolFailure)) ->
    Result(Change, ToolFailure)

/// Use the row store's find, save and forget operations and replace its tools
/// with the file tool. Supply a positive per-file UTF-8 byte cap and an explicit
/// listing policy. Expiry is a visibility condition and does not erase records.
///
/// ### Bind a scoped memory tool <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/file_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/memory.{type Store}
/// import dream_agent/store/file_types.{type File, AnthropicListing}
/// import dream_agent/store/files.{type Transaction, create_file_store}
/// import gleam/option.{type Option}
///
/// pub fn files(
///   rows: Store(services, File),
///   transact: Transaction(services),
///   bytes: Int,
/// ) -> Option(Store(services, File)) {
///   create_file_store(rows, transact, bytes, AnthropicListing)
/// }
/// ```
pub fn create_file_store(
  rows: Store(services, File),
  transact: Transaction(services),
  bytes: Int,
  listing: Listing,
) -> Option(Store(services, File)) {
  case create_file_cap(bytes) {
    None -> None
    Some(cap) -> Some(build_store(rows, transact, cap, listing))
  }
}

fn build_store(rows: Store(services, File), transact, cap, listing) {
  let operation =
    create_memory_tool(create_schema(), fn(decoded, call, services) {
      run_command(decoded, call, services, transact, cap, listing)
    })
  Store(
    ..rows,
    save: fn(row, audience, origin) {
      save_file(rows, row, audience, origin, cap)
    },
    tools: fn() { get_tools(operation) },
  )
}

fn get_tools(operation) {
  [operation]
}

fn save_file(rows: Store(services, File), row: File, audience, origin, cap) {
  case parse_file_path(row.path), apply_change(None, Create(row.text), cap) {
    Ok(_), Ok(_) -> rows.save(row, audience, origin)
    _, _ -> Error(create_denial("Invalid memory file"))
  }
}

fn run_command(decoded, call, services, transact, cap, listing) {
  use request <- try(decoded)
  transact(call, services, get_operation(request), apply_request(
    request,
    cap,
    listing,
    _,
  ))
  |> map(format_change)
}

fn format_change(change) {
  case change {
    Observed(text) -> text_output(text)
    Saved(file) -> text_output("Saved " <> file.path)
    Deleted(path, _) -> text_output("Deleted " <> path)
    Moved(_, destination, _) -> text_output("Moved to " <> destination)
  }
}
