//// Compute one delta within a locked, authorized projection.

import dream_agent/internal/memory/file.{
  type Fault, type FileCap, type FilePath, AlreadyExists, AmbiguousText,
  InvalidLine, MissingText, NotFound, OutsideMemory, TooLarge, apply_change,
  get_path, parse_file_path,
}
import dream_agent/internal/memory/input.{type Request, Inspect, Write}
import dream_agent/internal/memory/listing.{Folder, Root, get_listing}
import dream_agent/store/file_types.{
  type Change, type File, type Listing, type Operation, type Snapshot, Create,
  Delete, Deleted, DirectoryEntry, ExpiresAt, File, FileEntry, FromLine, Insert,
  Lines, Moved, NoExpiry, Observed, Rename, Replace, Saved, View, WholeFile,
}
import dream_agent/tool.{type ToolFailure, ToolFailure}
import gleam/int.{to_string}
import gleam/list.{
  any, drop, filter, filter_map, find, index_map, map as map_entries, sort, take,
}
import gleam/option.{None, Some}
import gleam/order.{Lt}
import gleam/result.{map_error, try}
import gleam/string.{compare, drop_start, join, length, split, starts_with}
import gleam/time/timestamp.{type Timestamp}

pub fn get_operation(request: Request) -> Operation {
  case request {
    Inspect(None, _) -> View("/memories", WholeFile)
    Inspect(Some(path), selection) -> View(get_path(path), selection)
    Write(path, file.Create(_)) -> Create(get_path(path))
    Write(path, file.Replace(_, _)) -> Replace(get_path(path))
    Write(path, file.Insert(_, _)) -> Insert(get_path(path))
    input.Delete(path) -> Delete(get_path(path))
    input.Rename(path, destination) ->
      Rename(get_path(path), get_path(destination))
  }
}

pub fn apply_request(
  request: Request,
  cap: FileCap,
  listing: Listing,
  snapshot: Snapshot,
) -> Result(Change, ToolFailure) {
  let visible = filter(snapshot.files, is_current(_, snapshot.now))
  handle_request(request, visible, cap, listing, snapshot.write_expiry)
  |> map_error(create_failure)
}

pub fn is_current(file: File, now: Timestamp) -> Bool {
  case file.expiry {
    NoExpiry -> True
    ExpiresAt(end) -> timestamp.compare(now, end) == Lt
  }
}

fn handle_request(request, files, cap, listing, expiry) {
  case request {
    Inspect(None, _) -> Ok(format_directory(get_entries(files, Root, listing)))
    Inspect(Some(path), selection) -> load_view(files, path, selection, listing)
    Write(path, change) -> save_file(files, path, change, cap, expiry)
    input.Delete(path) -> delete_file(files, path)
    input.Rename(path, destination) -> apply_move(files, path, destination)
  }
}

fn find_file(files: List(File), path: FilePath) {
  find(files, fn(row) { is_match(row, path) })
}

fn is_match(row: File, path) -> Bool {
  row.path == get_path(path)
}

fn save_file(files, path, change, cap, expiry) {
  use Nil <- try(validate_location(files, path))
  let current = case find_file(files, path) {
    Ok(row) -> Some(row.text)
    Error(Nil) -> None
  }
  use text <- try(apply_change(current, change, cap))
  Ok(Saved(File(get_path(path), text, expiry)))
}

fn validate_location(files, path) {
  case has_conflict(files, path) {
    True -> Error(AlreadyExists)
    False -> Ok(Nil)
  }
}

fn get_keys(files, path) {
  files
  |> filter(is_affected(_, get_path(path)))
  |> map_entries(get_key)
  |> sort(compare)
}

fn get_key(row: File) {
  row.path
}

fn is_affected(row: File, key: String) -> Bool {
  row.path == key || starts_with(row.path, key <> "/")
}

fn has_conflict(files, path) -> Bool {
  any(files, is_conflict(_, get_path(path)))
}

fn is_conflict(row: File, key) -> Bool {
  starts_with(row.path, key <> "/") || starts_with(key, row.path <> "/")
}

fn delete_file(files, path) {
  case get_keys(files, path) {
    [] -> Error(NotFound)
    keys -> Ok(Deleted(get_path(path), keys))
  }
}

fn apply_move(files, path, destination) {
  case get_keys(files, path) {
    [] -> Error(NotFound)
    keys -> build_move(files, get_path(path), destination, keys)
  }
}

fn build_move(files, source, destination, keys) {
  let target = get_path(destination)
  case is_invalid_move(files, source, destination) {
    True -> Error(AlreadyExists)
    False ->
      Ok(Moved(source, target, map_entries(keys, get_pair(_, source, target))))
  }
}

fn is_invalid_move(files, source, destination) -> Bool {
  is_occupied(files, destination)
  || starts_with(get_path(destination), source <> "/")
}

fn is_occupied(files, destination) -> Bool {
  has_conflict(files, destination) || get_keys(files, destination) != []
}

fn get_pair(key, source, target) {
  #(key, target <> drop_start(key, length(source)))
}

fn load_view(files, path, selection, listing) {
  case find_file(files, path) {
    Ok(row) -> format_file(row, selection)
    Error(Nil) -> load_directory(files, path, selection, listing)
  }
}

fn load_directory(files, path, selection, listing) {
  case selection, get_entries(files, Folder(path), listing) {
    _, [] -> Error(NotFound)
    WholeFile, entries -> Ok(format_directory(entries))
    _, _ -> Error(InvalidLine)
  }
}

fn get_entries(files, directory, listing) {
  files |> filter_map(parse_key) |> get_listing(directory, listing)
}

fn parse_key(row: File) {
  parse_file_path(row.path)
}

fn format_directory(entries) {
  entries
  |> map_entries(format_entry)
  |> sort(compare)
  |> join("\n")
  |> Observed
}

fn format_entry(entry) {
  case entry {
    FileEntry(name) -> name
    DirectoryEntry(name) -> name <> "/"
  }
}

fn format_file(row: File, selection) {
  let lines = split(row.text, "\n")
  use body <- try(format_selection(lines, selection))
  Ok(Observed(
    "Here's the content of " <> row.path <> " with line numbers:\n" <> body,
  ))
}

fn format_selection(lines, selection) {
  case selection {
    WholeFile -> Ok(format_lines(lines, 1))
    FromLine(first) -> format_range(drop(lines, first - 1), first)
    Lines(first, last) ->
      format_range(take(drop(lines, first - 1), last - first + 1), first)
  }
}

fn format_range(lines, first) {
  case lines {
    [] -> Error(InvalidLine)
    _ -> Ok(format_lines(lines, first))
  }
}

fn format_lines(lines, first) {
  index_map(lines, fn(line, offset) { format_line(line, offset, first) })
  |> join("\n")
}

fn format_line(line, offset, first) {
  to_string(first + offset) <> "\t" <> line
}

fn create_failure(reason: Fault) {
  case reason {
    AlreadyExists -> ToolFailure("Memory name unavailable")
    NotFound | OutsideMemory -> ToolFailure("Memory file unavailable")
    TooLarge -> ToolFailure("File exceeds the configured byte budget")
    MissingText -> ToolFailure("Expected nonempty matching text")
    AmbiguousText -> ToolFailure("Expected exactly one match")
    InvalidLine -> ToolFailure("Invalid memory line")
  }
}
