//// Work with keys in an already-authorized virtual namespace only.

import dream_agent/internal/memory/file.{type FilePath, get_path}
import dream_agent/store/file_types.{
  type Entry, type Listing, AnthropicListing, CustomListing, DirectoryEntry,
  FileEntry,
}
import gleam/list.{all, filter, flat_map, length, reverse, unique}
import gleam/string.{split, split_once, starts_with}

pub type Directory {
  Root
  Folder(FilePath)
}

pub fn get_listing(
  visible: List(FilePath),
  directory: Directory,
  policy: Listing,
) -> List(Entry) {
  let prefix = get_prefix(directory)
  visible
  |> flat_map(get_entries(_, prefix))
  |> unique
  |> filter(is_included(_, policy))
}

fn get_prefix(directory) {
  case directory {
    Root -> "/memories/"
    Folder(path) -> get_path(path) <> "/"
  }
}

fn get_entries(path, prefix) {
  case split_once(get_path(path), prefix) {
    Ok(#("", relative)) -> build_entries(relative, "", [])
    Error(Nil) | Ok(_) -> []
  }
}

fn build_entries(parts, prefix, entries) {
  case split_once(parts, "/") {
    Error(Nil) -> reverse([FileEntry(prefix <> parts), ..entries])
    Ok(#(name, rest)) -> {
      let folder = prefix <> name
      build_entries(rest, folder <> "/", [DirectoryEntry(folder), ..entries])
    }
  }
}

fn is_included(entry: Entry, policy) -> Bool {
  case policy {
    AnthropicListing -> is_listed(split(entry.relative, "/"))
    CustomListing(include) -> include(entry)
  }
}

fn is_listed(parts) -> Bool {
  length(parts) <= 2 && all(parts, is_visible)
}

fn is_visible(segment) -> Bool {
  segment != "node_modules" && !starts_with(segment, ".")
}
